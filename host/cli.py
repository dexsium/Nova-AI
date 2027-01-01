import argparse,json,os,uuid,ssl,hashlib,sys,time
from pathlib import Path
from host.store import Store
from host.runtime import Runtime
from host.server import Server
def home():
    return Path(os.environ.get("NOVA_DATA",str(Path(os.environ.get("LOCALAPPDATA",str(Path.home())))/"NovaAI")))
def load():
    p=home()/"config.json"
    if not p.exists(): raise SystemExit("Run: python -m host.cli init")
    return json.loads(p.read_text(encoding="utf-8"))
def save(config):
    home().mkdir(parents=True,exist_ok=True)
    temp=home()/"config.tmp"; temp.write_text(json.dumps(config,ensure_ascii=False,indent=2),encoding="utf-8"); temp.replace(home()/"config.json")
def cli():
    p=argparse.ArgumentParser(prog="Nova AI Host")
    sub=p.add_subparsers(dest="cmd",required=True)
    i=sub.add_parser("init"); i.add_argument("--provider",default="http://127.0.0.1:47831/v1")
    s=sub.add_parser("serve"); s.add_argument("--bind",default="127.0.0.1"); s.add_argument("--port",type=int,default=47900); s.add_argument("--cert"); s.add_argument("--key"); s.add_argument("--external-relay",action="store_true",help="Relay is managed by the parent GUI")
    a=sub.add_parser("project"); a.add_argument("id"); a.add_argument("path"); a.add_argument("--name"); a.add_argument("--mode",choices=["read_only","confirm","autonomous"],default="confirm"); a.add_argument("--profiles",help="Local JSON file: exact argv arrays with absolute executables")
    v=sub.add_parser("invite"); v.add_argument("--address",required=True); v.add_argument("--cert"); v.add_argument("--qr")
    r2=sub.add_parser("relay-invite"); r2.add_argument("--qr"); r2.add_argument("--ttl",type=int,default=900)
    sub.add_parser("devices")
    r=sub.add_parser("revoke"); r.add_argument("id")
    sub.add_parser("probe")
    args=p.parse_args()
    if args.cmd=="init":
        config=load() if (home()/"config.json").exists() else {"host_id":str(uuid.uuid4()),"projects":{},"job_timeout":1800,"max_iterations":32,"max_tools":100}
        config["provider_url"]=args.provider; save(config); print(home()); return
    config=load(); store=Store(home()/"nova.db")
    if args.cmd=="project":
        root=Path(args.path).resolve(strict=True)
        if not root.is_dir() or root==Path(root.anchor): raise SystemExit("Choose a dedicated project directory")
        commands=json.loads(Path(args.profiles).read_text(encoding="utf-8")) if args.profiles else {}
        if not isinstance(commands,dict) or any(not isinstance(v,list) or not v or not all(isinstance(x,str) for x in v) or not os.path.isabs(v[0]) for v in commands.values()): raise SystemExit("Invalid profiles")
        config["projects"][args.id]={"name":args.name or root.name,"path":str(root),"mode":args.mode,"commands":commands}
        save(config); print("Project saved. Restart Host."); return
    if args.cmd=="invite":
        if not args.address.startswith("https://") and not args.address.startswith("http://127.0.0.1:"): raise SystemExit("HTTPS required")
        fingerprint=None
        if args.cert:
            pem=Path(args.cert).read_text(encoding="ascii").split("-----END CERTIFICATE-----")[0]+"-----END CERTIFICATE-----"
            fingerprint=hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
        obj={"host_id":config["host_id"],"address":args.address.rstrip("/"),"invitation":store.invite(),"expires":time.time()+300,"fingerprint":fingerprint}
        print(json.dumps(obj))
        if args.qr:
            import qrcode
            qrcode.make(json.dumps(obj,separators=(",",":"))).save(args.qr)
        return
    if args.cmd=="relay-invite":
        from relay.wss_host import load_settings,make_invite
        settings=load_settings()
        if not settings: raise SystemExit("Configure WSS Relay first")
        invitation,link=make_invite(store,config["host_id"],settings["url"],args.ttl)
        print(link)
        if args.qr:
            import qrcode
            qrcode.make(link).save(args.qr)
        return
    if args.cmd=="devices": print(json.dumps(store.query("SELECT id,name,created,revoked FROM devices"),ensure_ascii=False,indent=2)); return
    if args.cmd=="revoke": print(store.execute("UPDATE devices SET revoked=1 WHERE id=?",(args.id,))); return
    config["api_key"]=os.environ.get("NOVA_STRATA_KEY","")
    if args.cmd=="probe":
        from host.provider import Provider
        print(json.dumps(Provider(config["provider_url"],config["api_key"]).models(),ensure_ascii=False,indent=2)); return
    if args.cmd=="serve":
        # Exclusive process lock, avoids overlapping recovery and workers.
        handle=open(home()/"host.lock","a+b")
        if os.name=="nt":
            import msvcrt
            handle.seek(0); handle.write(b"0"); handle.flush(); handle.seek(0)
            try: msvcrt.locking(handle.fileno(),msvcrt.LK_NBLCK,1)
            except OSError: raise SystemExit("Host already running")
        else:
            import fcntl
            fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
        rt=Runtime(store,config)
        server=Server((args.bind,args.port),rt,args.cert,args.key)
        print(f"Nova AI Host listening on {args.bind}:{args.port}",flush=True)
        tunnel=None
        try:
            if not args.external_relay:
                try:
                    from relay.wss_host import load_settings as load_wss,WSSHost,HostBridge
                    wss=load_wss()
                    if wss:
                        bridge=HostBridge(store,config["host_id"],args.bind,args.port,args.cert)
                        tunnel=WSSHost(wss,bridge,lambda line:print(line,flush=True)); tunnel.start()
                    else:
                        from relay.tunnel import Tunnel,load_settings
                        relay=load_settings()
                        if relay:
                            if not (args.cert and args.key): raise ValueError("TLS certificate and key are required for relay")
                            tunnel=Tunnel(relay,args.bind,args.port,lambda line:print(line,flush=True))
                            tunnel.start()
                except (ImportError,OSError,ValueError,KeyError) as exc:
                    print("[Relay] "+str(exc),flush=True)
            server.serve_forever()
        except KeyboardInterrupt: pass
        finally:
            if tunnel: tunnel.stop()
            for jid in list(rt.cancels): rt.stop(jid)
            server.server_close(); handle.close()
if __name__=="__main__": cli()
