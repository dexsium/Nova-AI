import json,os,stat,subprocess,tempfile,time,shutil
from pathlib import Path

MAX_FILE=256*1024
BLOCKED={".git",".nova",".env","node_modules","__pycache__","venv",".venv","secrets","credentials"}
SENSITIVE={".pem",".key",".p8",".p12",".db",".sqlite",".sqlite3",".mobileprovision"}
def safe_path(root,rel="",allow_missing=False):
    root=Path(root).resolve(strict=True)
    rel=str(rel)
    if rel in ("","."): return root
    rel=rel.replace("\\","/")
    p=Path(rel)
    parts=rel.split("/")
    if p.is_absolute() or any(x in ("","..",".") or ":" in x or x.rstrip(" .")!=x or x.lower() in BLOCKED or x.lower().startswith((".env.","id_rsa","id_ed25519")) or x.split(".")[0].upper() in {"CON","PRN","AUX","NUL",*[f"COM{i}" for i in range(1,10)],*[f"LPT{i}" for i in range(1,10)]} for x in parts):
        raise PermissionError("Unsafe path")
    cur=root
    for part in parts:
        cur=cur/part
        if cur.suffix.lower() in SENSITIVE: raise PermissionError("Protected file")
        try:
            s=cur.lstat()
        except FileNotFoundError:
            if allow_missing: continue
            raise
        if stat.S_ISLNK(s.st_mode) or getattr(s,"st_file_attributes",0)&0x400:
            raise PermissionError("Symlink or reparse point denied")
        if stat.S_ISREG(s.st_mode) and s.st_nlink>1:
            raise PermissionError("Hard link denied")
    if not cur.resolve().is_relative_to(root): raise PermissionError("Path escapes project")
    return cur

def list_paths(root,rel=""):
    start=safe_path(root,rel)
    result=[]
    for directory,dirs,files in os.walk(start,followlinks=False):
        allowed=[]
        for d in dirs:
            p=Path(directory)/d
            try:
                safe_path(root,p.relative_to(root).as_posix())
                allowed.append(d)
            except (OSError,PermissionError): pass
        dirs[:]=allowed
        for f in files:
            p=Path(directory)/f
            try: safe_path(root,p.relative_to(root).as_posix())
            except (OSError,PermissionError): continue
            result.append(p.relative_to(root).as_posix())
            if len(result)>=1000: return result
    return sorted(result)

def read_text(path):
    if not path.is_file() or path.stat().st_size>MAX_FILE: raise ValueError("Not a text file or file exceeds limit")
    return path.read_text(encoding="utf-8")

def write_text(root,rel,content):
    p=safe_path(root,rel,True)
    raw=content.encode("utf-8")
    if len(raw)>MAX_FILE: raise ValueError("File too large")
    if not p.parent.is_dir(): raise ValueError("Create parent directory first")
    fd,name=tempfile.mkstemp(prefix=".nova-tmp-",dir=p.parent)
    try:
        with os.fdopen(fd,"wb") as f: f.write(raw)
        safe_path(root,rel,True)
        os.replace(name,p)
    finally:
        if os.path.exists(name): os.unlink(name)

def run_profile(argv,root,cancel,timeout=120):
    if not isinstance(argv,list) or not argv or not all(isinstance(x,str) and x for x in argv): raise ValueError("Invalid local profile")
    if not os.path.isabs(argv[0]): raise ValueError("Profile executable must be an absolute path")
    if Path(argv[0]).suffix.lower() in (".cmd",".bat",".ps1"): raise ValueError("Shell scripts not supported as profile executables")
    env={k:v for k,v in os.environ.items() if k.upper() in {"SYSTEMROOT","WINDIR","PATH","TEMP","TMP","USERPROFILE","HOME","LOCALAPPDATA","APPDATA","PROGRAMFILES","PROGRAMFILES(X86)","SYSTEMDRIVE","PATHEXT"}}
    env.update(GIT_TERMINAL_PROMPT="0",GIT_CONFIG_NOSYSTEM="1",GIT_CONFIG_GLOBAL=os.devnull)
    with tempfile.TemporaryFile() as f:
        p=subprocess.Popen(argv,cwd=root,stdout=f,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,env=env,shell=False,creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if os.name=="nt" else 0,start_new_session=os.name!="nt")
        start=time.monotonic()
        while p.poll() is None:
            if cancel.is_set() or time.monotonic()-start>timeout or f.tell()>2_000_000:
                if os.name=="nt":
                    subprocess.run([os.path.join(os.environ["SystemRoot"],"System32","taskkill.exe"),"/PID",str(p.pid),"/T","/F"],capture_output=True,timeout=10)
                else:
                    import signal
                    try: os.killpg(p.pid,signal.SIGKILL)
                    except ProcessLookupError: pass
                p.wait(timeout=10)
                if cancel.is_set(): raise InterruptedError()
                return {"exit_code":-1,"output":"Command exceeded timeout/output limit"}
            cancel.wait(.1)
        f.seek(0)
        return {"exit_code":p.returncode,"output":f.read(64000).decode("utf-8",errors="replace")}

FIELDS={
 "list_files":{"path":"string"},"read_file":{"path":"string"},"write_file":{"path":"string","content":"string"},
 "edit_file":{"path":"string","old":"string","new":"string"},"search_code":{"query":"string"},
 "create_directory":{"path":"string"},"run_command":{"profile":"string"},"run_tests":{},"build_project":{},
 "git_status":{},"git_diff":{},"list_skills":{},"load_skill":{"name":"string"},
 "update_task_plan":{"plan":"string"},"request_approval":{"reason":"string"}}
OPTIONAL={"list_files":{"path"}}
DESCRIPTIONS={"run_command":"Run an exact locally configured command profile by name. No arbitrary shell commands.","run_tests":"Run the configured test profile.","build_project":"Run the configured build profile.","edit_file":"Replace exactly one occurrence in UTF-8 file.","request_approval":"Request permission for a specific proposed action.","list_files":"Return up to 1000 relative paths."}
def schemas():
    return [{"type":"function","function":{"name":name,"description":DESCRIPTIONS.get(name,name.replace("_"," ")),"parameters":{"type":"object","properties":{k:{"type":v} for k,v in fields.items()},"required":[k for k in fields if k not in OPTIONAL.get(name,set())],"additionalProperties":False}}} for name,fields in FIELDS.items()]

class Tools:
    def __init__(self,project,skills,mode,approval,cancel,emit):
        self.project=project; self.root=Path(project["path"]).resolve(strict=True)
        self.skills=skills; self.mode=mode; self.approval=approval; self.cancel=cancel; self.emit=emit
        self.changes=set(); self.checks={}; self.plan=""
    def authorize(self,action,always=False,write=False):
        if self.cancel.is_set(): raise InterruptedError()
        if self.mode=="read_only" and (write or always): raise PermissionError("Read-only mode")
        if always or (write and self.mode=="confirm"):
            if not self.approval(action): raise PermissionError("Action denied")
    def call(self,name,args):
        if name not in FIELDS: raise ValueError("Unknown tool")
        if not isinstance(args,dict) or set(args)-set(FIELDS[name]) or any(k not in args for k in set(FIELDS[name])-OPTIONAL.get(name,set())) or any(not isinstance(v,str) for v in args.values()): raise ValueError("Invalid arguments")
        if self.cancel.is_set(): raise InterruptedError()
        root=self.root
        if name=="list_files": return list_paths(root,args.get("path",""))
        if name=="read_file": return read_text(safe_path(root,args["path"]))
        if name=="search_code":
            q=args["query"]
            if not q or len(q)>500: raise ValueError("Invalid search")
            result=[]
            for rel in list_paths(root):
                try:
                    for i,line in enumerate(read_text(safe_path(root,rel)).splitlines(),1):
                        if q in line:
                            result.append({"path":rel,"line":i,"text":line[:400]})
                            if len(result)>=100: return result
                except (ValueError,OSError,UnicodeError): pass
            return result
        if name in ("write_file","edit_file","create_directory"):
            rel=args["path"]; safe_path(root,rel,True)
            self.authorize({"tool":name,"path":rel},write=True)
            if name=="create_directory": safe_path(root,rel,True).mkdir(parents=True,exist_ok=True)
            else:
                if name=="edit_file":
                    old=read_text(safe_path(root,rel))
                    if not args["old"] or old.count(args["old"])!=1: raise ValueError("Replacement must occur exactly once")
                    content=old.replace(args["old"],args["new"],1)
                else: content=args["content"]
                write_text(root,rel,content); self.changes.add(rel)
                self.checks.clear()
            return {"ok":True,"path":rel}
        if name in ("run_command","run_tests","build_project"):
            profile=args.get("profile") or {"run_tests":"test","build_project":"build"}.get(name)
            argv=self.project.get("commands",{}).get(profile)
            if not argv: raise ValueError("Profile not configured by PC owner")
            self.authorize({"tool":name,"profile":profile,"argv":argv},always=True)
            r=run_profile(argv,root,self.cancel,self.project.get("command_timeout",120))
            if name!="run_command": self.checks[name]=r["exit_code"]
            return r
        if name in ("git_status","git_diff"):
            git=shutil.which("git")
            if not git: raise ValueError("Git unavailable")
            if not (root/".git").is_dir(): raise ValueError("Git repository unavailable")
            # Git settings can invoke external helpers; owner approves actual executable.
            self.authorize({"tool":name},always=True)
            argv=[git,"--no-optional-locks","-c","core.fsmonitor=false","-c","core.hooksPath="+os.devnull]
            argv+=["status","--short","--no-renames"] if name=="git_status" else ["diff","--no-ext-diff","--no-textconv"]
            return run_profile(argv,root,self.cancel,30)
        if name=="list_skills": return sorted(self.skills)
        if name=="load_skill":
            if args["name"] not in self.skills: raise ValueError("Unknown skill")
            return self.skills[args["name"]]
        if name=="update_task_plan":
            self.plan=args["plan"][:8000]; self.emit("plan",{"text":self.plan}); return {"ok":True}
        if name=="request_approval": return {"approved":self.approval({"reason":args["reason"][:1000]})}
