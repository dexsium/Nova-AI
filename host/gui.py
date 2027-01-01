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
        self.root=root; self.process=None; self.tunnel=None
        root.title("Nova AI Host"); root.geometry("760x590"); root.minsize(680,490)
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
        logbar=ttk.Frame(f); logbar.pack(fill="x",pady=(0,5))
        ttk.Label(logbar,text="Журнал Host").pack(side="left")
        ttk.Button(logbar,text="Сохранить журнал",command=self.save_log).pack(side="right",padx=2)
        ttk.Button(logbar,text="Копировать всё",command=self.copy_log_all).pack(side="right",padx=2)
        ttk.Button(logbar,text="Копировать выделенное",command=self.copy_log_selection).pack(side="right",padx=2)
        logframe=ttk.Frame(f); logframe.pack(fill="both",expand=True)
        scrollbar=ttk.Scrollbar(logframe,orient="vertical")
        self.log=tk.Text(logframe,height=10,wrap="word",state="disabled",
                         font=("Consolas",10),yscrollcommand=scrollbar.set,exportselection=False)
        scrollbar.configure(command=self.log.yview)
        scrollbar.pack(side="right",fill="y"); self.log.pack(side="left",fill="both",expand=True)
        self.log.bind("<Control-KeyPress>",self.log_shortcut)
        self.log.bind("<Button-3>",self.log_context)
        self.log.bind("<Button-1>",lambda event:self.log.focus_set(),add="+")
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
    def select_log_all(self):
        self.log.focus_set()
        self.log.tag_add("sel","1.0","end-1c")
        return "break"
    def put_clipboard(self,text):
        if text:
            self.root.clipboard_clear()
            self.root.clipboard_append(text)
    def copy_log_all(self):
        self.put_clipboard(self.log.get("1.0","end-1c"))
        return "break"
    def copy_log_selection(self):
        if self.log.tag_ranges("sel"):
            self.put_clipboard(self.log.get("sel.first","sel.last"))
        return "break"
    def log_shortcut(self,event):
        key=event.keysym.lower()
        if os.name=="nt":
            key={65:"a",67:"c"}.get(event.keycode,key)
        if key=="a": return self.select_log_all()
        if key=="c": return self.copy_log_selection()
    def log_context(self,event):
        self.log.focus_set()
        menu=tk.Menu(self.log,tearoff=False)
        menu.add_command(label="Копировать выделенное",command=self.copy_log_selection,
                         state="normal" if self.log.tag_ranges("sel") else "disabled")
        menu.add_command(label="Копировать всё",command=self.copy_log_all)
        menu.add_command(label="Выделить всё",command=self.select_log_all)
        menu.add_separator()
        menu.add_command(label="Сохранить журнал...",command=self.save_log)
        try: menu.tk_popup(event.x_root,event.y_root)
        finally: menu.grab_release()
        return "break"
    def save_log(self):
        path=filedialog.asksaveasfilename(parent=self.root,title="Сохранить журнал Host",
                                         initialfile="nova-host-log.txt",defaultextension=".txt",
                                         filetypes=[("Текстовый файл","*.txt"),("Все файлы","*.*")])
        if path:
            try: Path(path).write_text(self.log.get("1.0","end-1c"),encoding="utf-8")
            except OSError as exc: messagebox.showerror("Nova AI Host",str(exc),parent=self.root)
    def cmd(self,*args): return subprocess.run([sys.executable,"-m","host.cli",*args],capture_output=True,text=True,encoding="utf-8",errors="replace")
    def output(self,text):
        at_bottom=self.log.yview()[1]>=0.999
        selected=bool(self.log.tag_ranges("sel"))
        self.log.configure(state="normal")
        try: self.log.insert("end",text+"\n")
        finally: self.log.configure(state="disabled")
        if at_bottom and not selected: self.log.see("end")
    def init(self): return self.cmd("init","--provider",self.provider.get())
    def remember(self):
        try: save_gui_settings({k:getattr(self,k).get() for k in GUI_KEYS})
        except OSError as exc: self.output("Не удалось сохранить настройки: "+str(exc))
    def start(self):
        if self.process and self.process.poll() is None: return
        self.remember()
        r=self.init()
        if r.returncode:return self.output(r.stderr)
        args=["serve","--bind",self.bind.get(),"--port",self.port.get(),"--external-relay"]
        if self.cert.get() and self.key.get(): args+=["--cert",self.cert.get(),"--key",self.key.get()]
        self.process=subprocess.Popen([sys.executable,"-u","-m","host.cli",*args],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,encoding="utf-8",errors="replace",env={**os.environ,"PYTHONIOENCODING":"utf-8"})
        proc=self.process
        def reader():
            for line in proc.stdout:self.root.after(0,self.output,line.rstrip("\r\n"))
        threading.Thread(target=reader,daemon=True).start()
        try:
            from relay.wss_host import load_settings as load_wss,WSSHost,HostBridge
            wss=load_wss()
            if wss:
                bridge=HostBridge(Store(home()/"nova.db"),load()["host_id"],self.bind.get(),self.port.get(),self.cert.get() or None)
                self.tunnel=WSSHost(wss,bridge,lambda msg:self.root.after(0,self.output,msg)); self.tunnel.start()
                return
            from relay.tunnel import Tunnel,load_settings
            settings=load_settings()
            if settings:
                if not (self.cert.get() and self.key.get()):
                    raise ValueError("TLS certificate and key are required for relay")
                self.tunnel=Tunnel(settings,self.bind.get(),self.port.get(),
                                   lambda msg:self.root.after(0,self.output,msg))
                self.tunnel.start()
        except (OSError,ValueError,KeyError,ImportError) as exc: self.output("[Relay] "+str(exc))
    def stop(self):
        if self.tunnel:
            self.tunnel.stop();self.tunnel=None
        if self.process and self.process.poll() is None:self.process.terminate();self.output("Host остановлен; активные задания будут отмечены прерванными при запуске.")
    def project(self):
        self.init(); path=filedialog.askdirectory()
        if path:
            import uuid
            r=self.cmd("project",str(uuid.uuid4()),path)
            self.output(r.stdout+r.stderr); self.output("Перезапустите Host. Профили команд задаются CLI.")
    def invite(self):
        from tkinter.simpledialog import askstring
        try:
            from relay.wss_host import load_settings as load_wss
            if load_wss():
                self.init(); r=self.cmd("relay-invite")
                if r.returncode: self.output(r.stderr); return
                link=r.stdout.strip(); self.put_clipboard(link)
                messagebox.showinfo("Nova AI", "Одноразовая ссылка скопирована. Отправьте её только своему iPhone. Действует 15 минут.")
                return
        except (OSError,ValueError,ImportError) as exc: self.output(str(exc)); return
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
    root=tk.Tk(); app=App(root)
    if "--autostart" in sys.argv: root.after(300,app.start)
    root.mainloop()
