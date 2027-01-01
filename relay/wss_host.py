"""Nova Host outbound WebSocket client. No inbound port or SSH tunnel is required."""
import argparse, base64, concurrent.futures, getpass, hashlib, hmac, http.client, json, os, secrets, ssl, threading, time, uuid
from pathlib import Path
from urllib.parse import urlsplit
from relay.wss_crypto import MAX_MESSAGE, digest, packet_valid, seal, unseal, valid_id


def home():
    return Path(os.environ.get("NOVA_DATA",str(Path(os.environ.get("LOCALAPPDATA",str(Path.home())))/"NovaAI")))

def valid_url(url):
    u=urlsplit(url)
    return u.scheme=="wss" and u.hostname and not u.username and not u.password and not u.query and not u.fragment and u.path=="/v2/ws" and (u.port is None or u.port==443)

def load_settings():
    p=home()/"relay-wss.json"
    if not p.exists(): return None
    d=json.loads(p.read_text(encoding="utf-8"))
    if not valid_url(d["url"]) or len(d["secret"])<32: raise ValueError("Invalid WSS relay settings")
    return d

def make_invite(store, host_id, url, ttl=900):
    if not valid_id(host_id) or not valid_url(url): raise ValueError("Invalid Host or WSS URL")
    ident,token=str(uuid.uuid4()),secrets.token_urlsafe(32)
    expires=time.time()+min(max(ttl,60),3600)
    store.execute("INSERT INTO relay_invites VALUES (?,?,?)",(ident,digest(token),expires))
    invitation=dict(version=2,host_id=host_id,relay_url=url,credential_id=ident,invitation=token,expires=expires)
    data=base64.urlsafe_b64encode(json.dumps(invitation,separators=(",",":")).encode()).decode().rstrip("=")
    return invitation,"https://"+urlsplit(url).netloc+"/pair#"+data

class HostBridge:
    def __init__(self, store, host_id, address, port, cert=None):
        self.store, self.host_id = store,host_id
        self.last_seen={}; self.activity_lock=threading.Lock()
        self.address="127.0.0.1" if address=="0.0.0.0" else address
        self.port=int(port); self.cert=cert; self.context=None; self.pin=None
        if cert:
            pem=Path(cert).read_text(encoding="ascii").split("-----END CERTIFICATE-----")[0]+"-----END CERTIFICATE-----"
            self.pin=hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).digest()
            self.context=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT); self.context.check_hostname=False
            self.context.load_verify_locations(cadata=pem)
        elif self.address!="127.0.0.1": raise ValueError("Plain HTTP is allowed only on loopback")

    def forward(self, request):
        path,method,token,body=request["path"],request["method"],request["token"],request.get("body")
        if not isinstance(path,str) or not path.startswith("/v1/") or "\r" in path or "\n" in path or path.split("?")[0].endswith("/stream") or method not in ("GET","POST"): raise ValueError("Invalid API request")
        headers={"Authorization":"Bearer "+token}
        encoded=None
        if method=="POST":
            encoded=json.dumps(body,ensure_ascii=False).encode(); headers["Content-Type"]="application/json"
        conn=(http.client.HTTPSConnection(self.address,self.port,timeout=25,context=self.context) if self.context else http.client.HTTPConnection(self.address,self.port,timeout=25))
        try:
            conn.connect()
            if self.pin is not None and not hmac.compare_digest(hashlib.sha256(conn.sock.getpeercert(binary_form=True)).digest(),self.pin): raise PermissionError("Local TLS identity changed")
            conn.request(method,path,body=encoded,headers=headers)
            r=conn.getresponse(); payload=r.read(8_000_001)
            if len(payload)>8_000_000: raise ValueError("Response too large")
            return {"status":r.status,"data":base64.b64encode(payload).decode("ascii")}
        finally: conn.close()

    @staticmethod
    def result(status, value):
        return {"status":status,"data":base64.b64encode(json.dumps(value,ensure_ascii=False).encode()).decode("ascii")}

    def handle(self, packet):
        if not packet_valid(packet) or packet["host"]!=self.host_id: return None
        credential=packet["credential"]
        if packet["kind"]=="pair":
            rows=self.store.query("SELECT hash FROM relay_invites WHERE id=? AND expires>?",(credential,time.time()))
        else:
            rows=self.store.query("SELECT hash FROM devices WHERE id=? AND revoked=0",(credential,))
        # Never disclose credential secrets or decrypt on the broker.
        if not rows: return None
        secret_hash=rows[0]["hash"]
        try:
            req=unseal(packet,secret_hash,"request")
            if not isinstance(req,dict) or not isinstance(req.get("token"),str) or not hmac.compare_digest(digest(req["token"]),secret_hash): return None
            timestamp=req.get("time")
            if not isinstance(timestamp,(int,float)) or not abs(time.time()-timestamp)<120: raise ValueError("Request expired")
            with self.store.db() as db:
                db.execute("DELETE FROM relay_seen WHERE expires<?",(time.time(),))
                seen=db.execute("INSERT OR IGNORE INTO relay_seen VALUES (?,?,?)",(credential,packet["id"],time.time()+300)).rowcount
            if not seen: raise ValueError("Request already processed")
            if packet["kind"]=="pair":
                if req.get("path")!="/v1/pair" or req.get("method")!="POST": raise ValueError("Invalid pairing request")
                name=req.get("body",{}).get("name")
                if not isinstance(name,str): raise ValueError("Invalid device name")
                token,did=secrets.token_urlsafe(48),str(uuid.uuid4())
                with self.store.db() as db:
                    db.execute("BEGIN IMMEDIATE")
                    row=db.execute("DELETE FROM relay_invites WHERE id=? AND hash=? AND expires>? RETURNING id",(credential,secret_hash,time.time())).fetchone()
                    if not row: raise PermissionError("Invitation expired or already used")
                    db.execute("INSERT INTO devices(id,name,hash,created) VALUES(?,?,?,?)",(did,name[:80],digest(token),time.time()))
                result=self.result(200,dict(device_id=did,token=token,host_id=self.host_id))
            else:
                result=self.forward(req)
                if 200<=result["status"]<300:
                    with self.activity_lock: self.last_seen[credential]=time.time()
        except PermissionError: result=self.result(403,{"error":"Permission denied or invitation expired"})
        except (ValueError,TypeError,KeyError): result=self.result(400,{"error":"Invalid or expired request"})
        except Exception: return None
        reply={k:packet[k] for k in ("host","credential","id","kind")}
        reply["box"]=seal(reply,secret_hash,"response",result)
        return reply

class WSSHost:
    def __init__(self,settings,bridge,output=print):
        self.settings,self.bridge,self.output=settings,bridge,output
        self.stop_event=threading.Event(); self.ws=None; self.thread=threading.Thread(target=self.worker,daemon=True)
    def start(self):
        self.thread.start()
        threading.Thread(target=self.report_devices,daemon=True).start()
    def report_devices(self):
        from relay.search_client import post
        while not self.stop_event.is_set():
            if self.ws is not None:
                try:
                    rows=self.bridge.store.query("SELECT id,name,revoked FROM devices")
                    with self.bridge.activity_lock: activity=dict(self.bridge.last_seen)
                    devices=[{"id":r["id"],"name":r["name"],"revoked":bool(r["revoked"]),"last_seen":activity.get(r["id"],0)} for r in rows]
                    response=post(self.settings,self.bridge.host_id,"heartbeat",{"devices":devices},timeout=8)
                    requested=response.get("revoke",[])
                    if isinstance(requested,list):
                        # Only existing local inactive devices; never modify chat history.
                        known={r["id"] for r in rows if not r["revoked"]}
                        for device in requested[:500]:
                            if isinstance(device,str) and valid_id(device) and device in known:
                                with self.bridge.activity_lock: recently_active=time.time()-self.bridge.last_seen.get(device,0)<120
                                if not recently_active:
                                    self.bridge.store.execute("UPDATE devices SET revoked=1 WHERE id=? AND revoked=0",(device,))
                except Exception: pass
            self.stop_event.wait(30)
    def stop(self):
        self.stop_event.set()
        if self.ws:
            try: self.ws.close()
            except Exception: pass
    def worker(self):
        from websockets.sync.client import connect
        delay=1
        while not self.stop_event.is_set():
            try:
                with connect(self.settings["url"],ssl=ssl.create_default_context(),open_timeout=10,close_timeout=2,max_size=MAX_MESSAGE+4096,compression=None,ping_interval=20,ping_timeout=15) as ws:
                    self.ws=ws
                    ws.send(json.dumps({"type":"host","host":self.bridge.host_id,"secret":self.settings["secret"]}))
                    if json.loads(ws.recv(timeout=10)).get("type")!="ready": raise ValueError("Host registration failed")
                    self.output("[Nova WSS] Connected"); delay=1
                    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
                        slots=threading.BoundedSemaphore(16)
                        def process(packet):
                            try:
                                reply=self.bridge.handle(packet)
                                if reply is not None: ws.send(json.dumps({"type":"response","packet":reply}))
                                elif packet_valid(packet): ws.send(json.dumps({"type":"rejected","id":packet["id"]}))
                            except Exception: pass
                            finally: slots.release()
                        while not self.stop_event.is_set():
                            try: value=json.loads(ws.recv(timeout=1))
                            except TimeoutError: continue
                            if isinstance(value,dict) and value.get("type")=="request" and slots.acquire(False): pool.submit(process,value.get("packet"))
            except Exception as exc:
                if not self.stop_event.is_set(): self.output("[Nova WSS] Disconnected: "+type(exc).__name__)
            finally: self.ws=None
            self.stop_event.wait(delay); delay=min(20,delay*2)

if __name__=="__main__":
    from host.cli import load
    p=argparse.ArgumentParser(); p.add_argument("url"); args=p.parse_args()
    if not valid_url(args.url): p.error("Use wss://YOUR_DOMAIN/v2/ws over port 443")
    secret=getpass.getpass("Host authorization secret from Relay administrator: ")
    if len(secret)<32: p.error("Use a high-entropy secret of at least 32 characters")
    h=home(); h.mkdir(parents=True,exist_ok=True)
    target=h/"relay-wss.json"; temp=target.with_suffix(".tmp")
    temp.write_text(json.dumps({"url":args.url,"secret":secret}),encoding="utf-8"); os.replace(temp,target)
    print("WSS configured for Host ID:",load()["host_id"])
