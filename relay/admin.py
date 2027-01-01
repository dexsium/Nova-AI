"""Loopback-only search gateway and administrator dashboard behind HTTPS + Basic Auth."""
import argparse, concurrent.futures, html, hmac, json, os, re, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs
from host.internet import public_query, _relevance, _language_relevant
from host.keyless_search import PROVIDERS, FUNCTIONS, TECH

class State:
    def __init__(self, path, hosts):
        self.path=Path(path); self.hosts=hosts; self.lock=threading.RLock()
        self.enabled={k:True for k in PROVIDERS}
        if self.path.exists():
            saved=json.loads(self.path.read_text())
            self.enabled.update({k:v for k,v in saved.items() if k in PROVIDERS and isinstance(v,bool)})
        self.devices={}; self.stats={k:{"calls":0,"ok":0,"last":"Not tested","until":0} for k in PROVIDERS}
        self.slots=threading.BoundedSemaphore(8)
    def configure(self, enabled):
        with self.lock:
            self.enabled={k:k in enabled for k in PROVIDERS}
            tmp=self.path.with_suffix(".tmp")
            tmp.write_text(json.dumps(self.enabled),encoding="utf-8"); os.replace(tmp,self.path)
    def authorized(self, host, auth):
        return host in self.hosts and hmac.compare_digest(auth.encode(),("Bearer "+self.hosts[host]).encode())
    def search(self, query):
        if not public_query(query): raise ValueError("Invalid public query")
        if not self.slots.acquire(False): raise RuntimeError("Search busy")
        try:
            def provider(name):
                with self.lock:
                    stat=self.stats[name]
                    if not self.enabled[name] or stat["until"]>time.time(): return []
                    stat["calls"]+=1
                try:
                    rows=FUNCTIONS[name](query)
                    relevant=[{**r,"engine":name} for r in rows if _language_relevant(query,r) and _relevance(query,r) is not None]
                    with self.lock: stat["ok"]+=bool(relevant); stat["last"]="OK" if relevant else "No relevant results"
                    return relevant
                except Exception as e:
                    # Only classified status. Never store request text, URLs or credentials.
                    detail=str(e) if isinstance(e,RuntimeError) and str(e) in ("HTTP 401","HTTP 403","HTTP 429","HTTP 502","HTTP 503","HTTP 404","MCP protocol error","MCP tool returned error","Search tool unavailable","Unsupported search schema","Unsupported required search parameter") else type(e).__name__
                    match=re.search(r"\bHTTP (\d{3})\b",str(e)) if isinstance(e,RuntimeError) else None
                    if match: detail="HTTP "+match[1]
                    with self.lock:
                        stat["last"]=detail
                        if "429" in detail: stat["until"]=time.time()+300
                        elif detail!="No results": stat["until"]=time.time()+30
                    return []
            names=[k for k in PROVIDERS if k not in ("GitHub","Stack Exchange") or TECH.search(query)]
            # Prefer independent semantic indexes and technical sources; avoid consuming quotas of every provider for every question.
            chosen=[k for k in names if k!="Tavily"]
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                rows=[r for group in pool.map(provider,chosen) for r in group]
            if not rows: rows=provider("Tavily")
            # Match the Host's result limit while keeping highly relevant independent citations.
            rows.sort(key=lambda r:-_relevance(query,r))
            seen=set(); selected=[]
            for row in rows:
                if row["url"] in seen: continue
                seen.add(row["url"]); selected.append(row)
                if len(selected)==8: break
            return selected
        finally: self.slots.release()
    def heartbeat(self, host, value):
        devices=value.get("devices")
        if not isinstance(devices,list) or len(devices)>500: raise ValueError("Invalid devices")
        entries=[]
        for d in devices:
            if not isinstance(d,dict) or not isinstance(d.get("id"),str) or not isinstance(d.get("name"),str): continue
            seen=d.get("last_seen",0)
            entries.append({"id":d["id"][:80],"name":d["name"][:80],"revoked":bool(d.get("revoked")),"last_seen":min(time.time(),max(0,seen)) if isinstance(seen,(int,float)) else 0})
        with self.lock: self.devices[host]={"seen":time.time(),"devices":entries}
    def dashboard(self):
        esc=lambda s:html.escape(str(s),quote=True)
        with self.lock:
            rows="".join(f'<tr><td>{esc(k)}</td><td><input type="checkbox" name="provider" value="{esc(k)}" {"checked" if self.enabled[k] else ""}></td><td>{esc(self.stats[k]["last"])}</td><td>{self.stats[k]["ok"]} / {self.stats[k]["calls"]}</td></tr>' for k in PROVIDERS)
            hosts=""; devices=""
            for hid in self.hosts:
                info=self.devices.get(hid,{}); fresh=time.time()-info.get("seen",0)<90
                hosts+=f'<tr><td>{esc(hid)}</td><td>{"Online" if fresh else "No recent heartbeat"}</td></tr>'
                for d in info.get("devices",[]):
                    active=fresh and time.time()-d["last_seen"]<120
                    status="Revoked" if d["revoked"] else "Recently active" if active else "Paired"
                    last=time.strftime("%Y-%m-%d %H:%M UTC",time.gmtime(d["last_seen"])) if d["last_seen"] else "—"
                    devices+=f'<tr><td>{esc(d["name"])}</td><td>{esc(d["id"])}</td><td>{status}</td><td>{last}</td></tr>'
        return f"""<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Nova AI · Admin</title><link rel="stylesheet" href="/admin/style.css"></head><body><main><header><span>NOVA AI</span><h1>Панель управления</h1><p>Поиск и подключённые устройства</p></header><section><h2>Источники поиска</h2><form method="post" action="/admin/settings"><table><thead><tr><th>Сервис</th><th>Включён</th><th>Последний статус</th><th>Успех / запросы</th></tr></thead><tbody>{rows}</tbody></table><button>Сохранить настройки</button></form><p>GitHub и Stack Exchange — технические запросы. Tavily — резервный источник. Счётчики с момента запуска сервиса.</p></section><section><h2>Компьютеры</h2><table><tr><th>Host ID</th><th>Связь</th></tr>{hosts}</table></section><section><h2>Устройства пользователей</h2><table><tr><th>Имя</th><th>ID</th><th>Статус</th><th>Последняя активность</th></tr>{devices or '<tr><td colspan="4">Ожидаем данные от обновлённого Nova Host.</td></tr>'}</table><p>Активность — запрос за последние 2 минуты, не постоянное присутствие. Переписка и ключи не отображаются.</p><a href="/admin">Обновить</a></section></main></body></html>"""
CSS="""*{box-sizing:border-box}body{margin:0;background:#111217;color:#eee;font:15px system-ui,sans-serif}main{max-width:1050px;margin:auto;padding:32px 18px}header{margin-bottom:28px}header span{color:#b7b2fc;font-weight:700;letter-spacing:2px}h1{font-size:30px;margin:12px 0 0}h2{font-size:20px;margin-top:0}section{background:#1b1d26;border:1px solid #343646;padding:20px;border-radius:16px;margin:16px 0;overflow:auto}table{width:100%;border-collapse:collapse;text-align:left}td,th{padding:12px 10px;border-bottom:1px solid #343646;overflow-wrap:anywhere}th,p{color:#a6a7b5}button{background:#b7b2fc;color:#171625;border:0;border-radius:10px;font-weight:700;padding:12px 20px;margin-top:16px;cursor:pointer}input{accent-color:#b7b2fc;width:20px;height:20px}a{color:#b7b2fc}"""

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def send_body(self,status,body,mime="application/json"):
        if isinstance(body,bytes): data=body
        else: data=json.dumps(body,ensure_ascii=False).encode() if mime=="application/json" else body.encode()
        self.send_response(status); self.send_header("Content-Type",mime); self.send_header("Content-Length",str(len(data))); self.send_header("Cache-Control","no-store"); self.end_headers(); self.wfile.write(data)
    def read_body(self,limit):
        n=int(self.headers.get("Content-Length","0"))
        if not 0<n<=limit: raise ValueError("Invalid body length")
        return self.rfile.read(n)
    def do_GET(self):
        if self.path in ("/admin","/admin/"): self.send_body(200,self.server.state.dashboard(),"text/html; charset=utf-8")
        elif self.path=="/admin/style.css": self.send_body(200,CSS,"text/css; charset=utf-8")
        else: self.send_body(404,{"error":"Not found"})
    def do_POST(self):
        state=self.server.state
        try:
            if self.path=="/admin/settings":
                if self.headers.get("Origin")!="https://"+self.server.domain: self.send_body(403,{"error":"Invalid origin"}); return
                if self.headers.get("Content-Type","").split(";")[0]!="application/x-www-form-urlencoded": raise ValueError()
                state.configure(parse_qs(self.read_body(4096).decode()).get("provider",[]))
                self.send_response(303); self.send_header("Location","/admin"); self.send_header("Content-Length","0"); self.end_headers(); return
            if self.path not in ("/api/nova/search","/api/nova/heartbeat"): self.send_body(404,{"error":"Not found"}); return
            host=self.headers.get("X-Nova-Host","")
            if not state.authorized(host,self.headers.get("Authorization","")): self.send_body(401,{"error":"Unauthorized"}); return
            value=json.loads(self.read_body(65536))
            if not isinstance(value,dict): raise ValueError()
            if self.path.endswith("/search"):
                self.send_body(200,{"results":state.search(value.get("query"))})
            else:
                state.heartbeat(host,value); self.send_body(200,{"ok":True})
        except (ValueError,TypeError,KeyError): self.send_body(400,{"error":"Invalid request"})
        except RuntimeError: self.send_body(503,{"error":"Search temporarily unavailable"})

def main():
    p=argparse.ArgumentParser(); p.add_argument("--hosts",required=True); p.add_argument("--state",required=True); p.add_argument("--domain",required=True); p.add_argument("--port",type=int,default=8791)
    args=p.parse_args()
    server=ThreadingHTTPServer(("127.0.0.1",args.port),Handler); server.state=State(args.state,json.loads(Path(args.hosts).read_text())); server.domain=args.domain; server.serve_forever()
if __name__=="__main__": main()
