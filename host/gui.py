import tkinter as tk
from tkinter import ttk,messagebox,filedialog
import json,subprocess,sys,os,threading
from pathlib import Path
from host.cli import home,load
from host.store import Store
class App:
    def __init__(self,root):
        self.root=root; self.process=None
        root.title("Nova AI Host"); root.geometry("680x490")
        f=ttk.Frame(root,padding=20); f.pack(fill="both",expand=True)
        ttk.Label(f,text="Nova AI Host",font=("Segoe UI",20,"bold")).pack(anchor="w")
        self.provider=tk.StringVar(value="http://127.0.0.1:47831/v1")
        try: self.provider.set(load()["provider_url"])
        except SystemExit: pass
        ttk.Label(f,text="API Strata").pack(anchor="w",pady=(15,2)); ttk.Entry(f,textvariable=self.provider).pack(fill="x")
        self.bind=tk.StringVar(value="127.0.0.1"); self.port=tk.StringVar(value="47900"); self.cert=tk.StringVar(); self.key=tk.StringVar()
        for label,value in [("Адрес прослушивания",self.bind),("Порт",self.port),("TLS сертификат PEM",self.cert),("TLS ключ PEM",self.key)]:
            ttk.Label(f,text=label).pack(anchor="w"); ttk.Entry(f,textvariable=value).pack(fill="x")
        bar=ttk.Frame(f); bar.pack(fill="x",pady=12)
        for title,fn in [("Запуск",self.start),("Остановить",self.stop),("Добавить проект",self.project),("Приглашение",self.invite),("Устройства",self.devices)]:
            ttk.Button(bar,text=title,command=fn).pack(side="left",padx=2)
        self.log=tk.Text(f,height=8,wrap="word"); self.log.pack(fill="both",expand=True)
        root.protocol("WM_DELETE_WINDOW",self.close)
    def cmd(self,*args): return subprocess.run([sys.executable,"-m","host.cli",*args],capture_output=True,text=True,encoding="utf-8",errors="replace")
    def output(self,text): self.log.insert("end",text+"\n"); self.log.see("end")
    def init(self): return self.cmd("init","--provider",self.provider.get())
    def start(self):
        if self.process and self.process.poll() is None: return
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
    def close(self): self.stop();self.root.destroy()
if __name__=="__main__":
    root=tk.Tk(); App(root);root.mainloop()
