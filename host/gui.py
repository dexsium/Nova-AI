import tkinter as tk
from tkinter import ttk,messagebox,filedialog
import json,subprocess,sys,os,threading
from pathlib import Path
from host.cli import home,load
from host.store import Store

GUI_KEYS=("provider","bind","port","cert","key")
def load_gui_settings():
    tls=home()/"tls"
    defaults={"provider":"http://127.0.0.1:47831/v1","bind":"127.0.0.1","port":"47900","cert":str(tls/"host.pem") if (tls/"host.pem").is_file() else "","key":str(tls/"host.key") if (tls/"host.key").is_file() else ""}
    try: defaults["provider"]=load().get("provider_url",defaults["provider"])
    except (SystemExit,OSError,ValueError): pass
    try:
        saved=json.loads((home()/"gui-settings.json").read_text(encoding="utf-8"))
        if isinstance(saved,dict):
            defaults.update({k:saved[k] for k in GUI_KEYS if isinstance(saved.get(k),str)})
    except (OSError,ValueError): pass
    return defaults

def save_gui_settings(settings):
    folder=home(); folder.mkdir(parents=True,exist_ok=True)
    validated={k:str(settings[k]).strip() for k in GUI_KEYS}
    tmp=folder/"gui-settings.tmp"
    tmp.write_text(json.dumps(validated,ensure_ascii=False,indent=2),encoding="utf-8")
    tmp.replace(folder/"gui-settings.json")

class App:
    def __init__(self,root):
        self.root=root; self.process=None
        root.title("Nova AI Host"); root.geometry("680x490")
        f=ttk.Frame(root,padding=20); f.pack(fill="both",expand=True)
        ttk.Label(f,text="Nova AI Host",font=("Segoe UI",20,"bold")).pack(anchor="w")
        settings=load_gui_settings()
        self.provider=tk.StringVar(value=settings["provider"])
        ttk.Label(f,text="API Strata").pack(anchor="w",pady=(15,2)); self.entry(f,self.provider)
        self.bind=tk.StringVar(value=settings["bind"]); self.port=tk.StringVar(value=settings["port"]); self.cert=tk.StringVar(value=settings["cert"]); self.key=tk.StringVar(value=settings["key"])
        for label,value in [("Адрес прослушивания",self.bind),("Порт",self.port),("TLS сертификат PEM",self.cert),("TLS ключ PEM",self.key)]:
            ttk.Label(f,text=label).pack(anchor="w"); self.entry(f,value)
        bar=ttk.Frame(f); bar.pack(fill="x",pady=12)
        for title,fn in [("Запуск",self.start),("Остановить",self.stop),("Добавить проект",self.project),("Приглашение",self.invite),("Устройства",self.devices)]:
            ttk.Button(bar,text=title,command=fn).pack(side="left",padx=2)
        self.log=tk.Text(f,height=8,wrap="word"); self.log.pack(fill="both",expand=True)
        root.protocol("WM_DELETE_WINDOW",self.close)
    def entry(self,parent,value):
        field=ttk.Entry(parent,textvariable=value); field.pack(fill="x")
        def select_all():
            field.selection_range(0,"end"); field.icursor("end")
        def shortcut(event):
            # Windows virtual-key codes work with either Cyrillic or Latin layout.
            action={65:"select",67:"<<Copy>>",86:"<<Paste>>",88:"<<Cut>>"}.get(event.keycode) if os.name=="nt" else None
            if action=="select": select_all()
            elif action: field.event_generate(action)
            else: return None
            return "break"
        def context(event):
            field.focus_set()
            menu=tk.Menu(field,tearoff=False)
            menu.add_command(label="Вырезать",command=lambda:field.event_generate("<<Cut>>"))
            menu.add_command(label="Копировать",command=lambda:field.event_generate("<<Copy>>"))
            menu.add_command(label="Вставить",command=lambda:field.event_generate("<<Paste>>"))
            menu.add_separator(); menu.add_command(label="Выделить всё",command=select_all)
            try: menu.tk_popup(event.x_root,event.y_root)
            finally: menu.grab_release()
            return "break"
        field.bind("<Control-KeyPress>",shortcut,add="+")
        field.bind("<Button-3>",context,add="+")
        return field
    def cmd(self,*args): return subprocess.run([sys.executable,"-m","host.cli",*args],capture_output=True,text=True,encoding="utf-8",errors="replace")
    def output(self,text): self.log.insert("end",text+"\n"); self.log.see("end")
    def init(self): return self.cmd("init","--provider",self.provider.get())
    def remember(self):
        try: save_gui_settings({k:getattr(self,k).get() for k in GUI_KEYS})
        except OSError as exc: self.output("Не удалось сохранить настройки: "+str(exc))
    def start(self):
        if self.process and self.process.poll() is None: return
        self.remember()
        r=self.init()
        if r.returncode:return self.output(r.stderr)
        args=["serve","--bind",self.bind.get(),"--port",self.port.get()]
        if self.cert.get() and self.key.get(): args+=["--cert",self.cert.get(),"--key",self.key.get()]
        self.process=subprocess.Popen([sys.executable,"-m","host.cli",*args],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,encoding="utf-8",errors="replace")
        proc=self.process
        def reader():
            for line in proc.stdout:self.root.after(0,self.output,line.strip())
        threading.Thread(target=reader,daemon=True).start()
    def stop(self):
        if self.process and self.process.poll() is None:self.process.terminate();self.output("Host остановлен; активные задания будут отмечены прерванными при запуске.")
    def project(self):
        self.init(); path=filedialog.askdirectory()
        if path:
            import uuid
            r=self.cmd("project",str(uuid.uuid4()),path)
            self.output(r.stdout+r.stderr); self.output("Перезапустите Host. Профили команд задаются CLI.")
    def invite(self):
        from tkinter.simpledialog import askstring
        address=askstring("Сопряжение","HTTPS-адрес Host:")
        if not address:return
        self.init(); args=["invite","--address",address]
        if self.cert.get():args+=["--cert",self.cert.get()]
        r=self.cmd(*args);self.output(r.stdout+r.stderr)
    def devices(self):
        try:
            rows=Store(home()/"nova.db").query("SELECT id,name,revoked FROM devices")
            self.output(json.dumps(rows,ensure_ascii=False))
        except Exception as e:self.output(str(e))
    def close(self): self.remember();self.stop();self.root.destroy()
if __name__=="__main__":
    root=tk.Tk(); App(root);root.mainloop()
