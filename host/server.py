import json,ssl,threading,time,urllib.parse,ipaddress
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from host.store import pack,now
from host.runtime import TERMINAL
from host.monitor import metrics
from agent.tools import safe_path,list_paths,read_text
class Server(ThreadingHTTPServer):
    daemon_threads=True
    def __init__(self,address,runtime,cert=None,key=None):
        ip=ipaddress.ip_address(address[0])
        if not ip.is_loopback and not (cert and key): raise ValueError("TLS is required outside loopback")
        self.runtime=runtime; self.remote_address=None; self.tls_context=None
        if cert and key:
            try:
                from relay.tunnel import load_settings
                relay=load_settings()
                if relay: self.remote_address=f"https://{relay['server']}:{relay['port']}"
            except (OSError,ValueError,KeyError,ImportError): pass
        self.rate={}; self.rate_lock=threading.Lock(); self.slots=threading.BoundedSemaphore(32)
        if cert and key:
            ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.minimum_version=ssl.TLSVersion.TLSv1_2
            ctx.load_cert_chain(cert,key); self.tls_context=ctx
        super().__init__(address,Handler)
    def process_request(self,request,address):
        if not self.slots.acquire(False):
            self.shutdown_request(request); return
        try: super().process_request(request,address)
        except BaseException: self.slots.release(); raise
    def process_request_thread(self,request,address):
        try:
            if self.tls_context is not None:
                # Do not perform TLS handshakes in accept(): one slow or broken
                # mobile/relay connection must not block all other Host clients.
                try:
                    request.settimeout(8)
                    request=self.tls_context.wrap_socket(request,server_side=True,do_handshake_on_connect=False)
                    request.do_handshake()
                except OSError:
                    self.shutdown_request(request)
                    return
            super().process_request_thread(request,address)
        finally: self.slots.release()
class Handler(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def setup(self):
        super().setup(); self.connection.settimeout(20)
    def log_message(self,*args): pass
    def reply(self,status,obj):
        raw=pack(obj).encode("utf-8"); self.send_response(status); self.send_header("Content-Type","application/json; charset=utf-8"); self.send_header("Content-Length",str(len(raw))); self.send_header("Cache-Control","no-store"); self.send_header("Connection","close"); self.end_headers(); self.wfile.write(raw); self.close_connection=True
    def body(self):
        n=int(self.headers.get("Content-Length","0"))
        if n<0 or n>9000000: raise ValueError("Request size limit")
        data=json.loads(self.rfile.read(n) or b"{}")
        if not isinstance(data,dict): raise ValueError("Expected object")
        return data
    def do_GET(self): self.dispatch("GET")
    def do_POST(self): self.dispatch("POST")
    def dispatch(self,method):
        rt=self.server.runtime; s=rt.store
        try:
            p=urllib.parse.urlsplit(self.path); path=p.path.rstrip("/") or "/"; q=urllib.parse.parse_qs(p.query)
            with self.server.rate_lock:
                t=time.monotonic(); self.server.rate={k:v for k,v in self.server.rate.items() if t-v[0]<60}
                key=self.client_address[0]+("pair" if path=="/v1/pair" else "api")
                started,count=self.server.rate.get(key,(t,0))
                self.server.rate[key]=(started,count+1)
                if count>=(10 if path=="/v1/pair" else 400): return self.reply(429,{"error":"Rate limit"})
            if path=="/v1/pair" and method=="POST":
                b=self.body()
                if not isinstance(b.get("invitation"),str) or not isinstance(b.get("name"),str): raise ValueError("Invalid pairing")
                return self.reply(200,{**s.pair(b["invitation"],b["name"]),"host_id":rt.config["host_id"]})
            token=self.headers.get("Authorization","")
            device=s.authenticate(token[7:] if token.startswith("Bearer ") else "")
            if not device: return self.reply(401,{"error":"Unauthorized"})
            if method=="GET":
                if path=="/v1/ping": return self.reply(200,{"host_id":rt.config["host_id"]})
                if path=="/v1/status":
                    try: models=rt.provider.models(); strata=True
                    except Exception: models=[]; strata=False
                    return self.reply(200,{"host_id":rt.config["host_id"],"strata":strata,"models":models,"active_jobs":len(rt.cancels),"remote_address":self.server.remote_address,"internet_tools":["web_search","get_weather","deep_research"] if rt.config.get("internet_enabled",True) is True else [],"capabilities":{"chat":True,"agent":True,"model_control":False}})
                if path=="/v1/memory": return self.reply(200,rt.memory.request(device["id"],"get"))
                if path=="/v1/models": return self.reply(200,{"data":rt.provider.models()})
                if path=="/v1/metrics": return self.reply(200,metrics())
                if path=="/v1/projects": return self.reply(200,[{"id":k,"name":v["name"],"path":v["path"],"mode":v.get("mode","read_only")} for k,v in rt.config.get("projects",{}).items()])
                if path=="/v1/skills": return self.reply(200,sorted(rt.skills))
                if path=="/v1/devices": return self.reply(200,s.query("SELECT id,name,created,revoked FROM devices"))
                if path=="/v1/chats": return self.reply(200,s.query("SELECT * FROM chats ORDER BY pinned DESC,updated DESC LIMIT 200"))
                if path=="/v1/jobs": return self.reply(200,s.query("SELECT id,chat,project,mode,model,prompt,status,created,updated,result FROM jobs ORDER BY created DESC LIMIT 200"))
                if path=="/v1/approvals":
                    rows=s.query("SELECT * FROM approvals WHERE status='pending'")
                    for row in rows: row["action"]=json.loads(row["action"])
                    return self.reply(200,rows)
                parts=path.split("/")
                if len(parts)==5 and parts[2]=="projects":
                    root=rt.project(parts[3])["path"]
                    if parts[4]=="files": return self.reply(200,list_paths(root,q.get("path",[""])[0]))
                    if parts[4]=="file": return self.reply(200,{"content":read_text(safe_path(root,q.get("path",[""])[0]))})
                if len(parts)==5 and parts[2]=="chats" and parts[4]=="messages":
                    return self.reply(200,s.query("SELECT id,role,content,created FROM messages WHERE chat=? ORDER BY id DESC LIMIT 200",(parts[3],))[::-1])
                if len(parts)>=4 and parts[2]=="jobs":
                    jid=parts[3]; rows=s.query("SELECT id,chat,project,mode,model,prompt,status,created,updated,result FROM jobs WHERE id=?",(jid,))
                    if not rows: return self.reply(404,{"error":"Not found"})
                    if len(parts)==4: return self.reply(200,rows[0])
                    after=max(0,int(q.get("after",["0"])[0]))
                    if parts[4]=="events":
                        wait=min(2.0,max(0.0,int(q.get("wait_ms",["0"])[0])/1000))
                        deadline=time.monotonic()+wait
                        while True:
                            events=s.events(jid,after)
                            if events or time.monotonic()>=deadline: break
                            if not s.authenticate(token[7:]): return self.reply(403,{"error":"Device revoked"})
                            if s.query("SELECT status FROM jobs WHERE id=?",(jid,))[0]["status"] in TERMINAL:
                                events=s.events(jid,after); break
                            time.sleep(.05)
                        return self.reply(200,events)
                    if parts[4]=="stream": return self.stream(jid,after,token[7:])
            if method=="POST":
                b=self.body()
                if path=="/v1/push":
                    import re
                    value=b.get("token","")
                    if not isinstance(value,str) or not re.fullmatch("[0-9a-fA-F]{32,256}",value): raise ValueError("Invalid APNs token")
                    s.execute("INSERT OR REPLACE INTO push_tokens VALUES (?,?)",(device["id"],value))
                    return self.reply(200,{"ok":True})
                if path=="/v1/memory":
                    action=b.get("action")
                    if action=="enable" and type(b.get("enabled")) is bool: return self.reply(200,rt.memory.request(device["id"],action,enabled=b["enabled"]))
                    if action=="delete" and isinstance(b.get("id"),str): return self.reply(200,rt.memory.request(device["id"],action,id=b["id"]))
                    if action=="clear": return self.reply(200,rt.memory.request(device["id"],action))
                    raise ValueError("Invalid memory action")
                if path=="/v1/jobs":
                    job=rt.submit(b,device["id"])
                    return self.reply(202,{k:v for k,v in job.items() if k!="options"})
                parts=path.split("/")
                if len(parts)==5 and parts[2]=="jobs" and parts[4]=="cancel": return self.reply(200,{"ok":rt.stop(parts[3])})
                if len(parts)==5 and parts[2]=="approvals" and parts[4]=="resolve":
                    if type(b.get("approved")) is not bool: raise ValueError("Expected approval boolean")
                    n=s.execute("UPDATE approvals SET status=? WHERE id=? AND status='pending'",("approved" if b["approved"] else "denied",parts[3]))
                    return self.reply(200,{"ok":bool(n)})
                if len(parts)==5 and parts[2]=="devices" and parts[4]=="revoke":
                    return self.reply(200,{"ok":bool(s.execute("UPDATE devices SET revoked=1 WHERE id=?",(parts[3],)))})
                if len(parts)==5 and parts[2]=="chats" and parts[4]=="update":
                    fields={k:v for k,v in b.items() if k in ("title","archived","pinned")}
                    if not fields or any((k=="title" and (not isinstance(v,str) or len(v)>120)) or (k!="title" and type(v) is not bool) for k,v in fields.items()): raise ValueError("Invalid fields")
                    n=s.execute("UPDATE chats SET "+",".join(k+"=?" for k in fields)+" WHERE id=?",(*fields.values(),parts[3]))
                    return self.reply(200,{"ok":bool(n)})
            return self.reply(404,{"error":"Not found"})
        except PermissionError: return self.reply(403,{"error":"Permission denied"})
        except (ValueError,KeyError,TypeError,UnicodeError) as e: return self.reply(400,{"error":str(e)[:200]})
        except (BrokenPipeError,ConnectionResetError): pass
        except Exception: return self.reply(503,{"error":"Host or provider unavailable"})
    def stream(self,jid,after,token):
        self.send_response(200); self.send_header("Content-Type","text/event-stream; charset=utf-8"); self.send_header("Cache-Control","no-cache"); self.send_header("Connection","close"); self.end_headers(); self.close_connection=True
        s=self.server.runtime.store
        end=time.monotonic()+25; heartbeat=0
        try:
            while time.monotonic()<end:
                if not s.authenticate(token): break
                rows=s.events(jid,after)
                for row in rows:
                    self.wfile.write(("id: "+str(row["seq"])+"\ndata: "+pack(row)+"\n\n").encode()); after=row["seq"]
                if rows: self.wfile.flush()
                status=s.query("SELECT status FROM jobs WHERE id=?",(jid,))[0]["status"]
                if status in TERMINAL and not rows: break
                if time.monotonic()-heartbeat>5:
                    self.wfile.write(b": keep-alive\n\n"); self.wfile.flush(); heartbeat=time.monotonic()
                time.sleep(.08)
        except (OSError,ConnectionError): pass
