"""Loopback-only search gateway and administrator dashboard behind HTTPS + Basic Auth."""
import argparse, concurrent.futures, html, hmac, json, os, re, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs
from host.internet import public_query, _relevance, _language_relevant
from host.keyless_search import PROVIDERS, FUNCTIONS, TECH
from relay.wss_crypto import valid_id
from relay import research as visual_research

class State:
    def __init__(self, path, hosts):
        self.path=Path(path); self.hosts=hosts; self.lock=threading.RLock()
        self.enabled={k:True for k in PROVIDERS}
        if self.path.exists():
            saved=json.loads(self.path.read_text())
            self.enabled.update({k:v for k,v in saved.items() if k in PROVIDERS and isinstance(v,bool)})
        self.devices={}; self.stats={k:{"calls":0,"ok":0,"last":"Not tested","until":0} for k in PROVIDERS}
        self.slots=threading.BoundedSemaphore(8)
        self.research_slots=threading.BoundedSemaphore(4)
        self.pending_path=self.path.parent/"pending-revocations.json"
        self.pending={}
        if self.pending_path.exists():
            data=json.loads(self.pending_path.read_text(encoding="utf-8"))
            if isinstance(data,dict):
                self.pending={h:set(d for d in ids if isinstance(d,str) and valid_id(d)) for h,ids in data.items() if h in self.hosts and isinstance(ids,list)}
        self.testing=False
    def save_pending(self):
        tmp=self.pending_path.with_suffix(".tmp")
        tmp.write_text(json.dumps({h:sorted(ids) for h,ids in self.pending.items()}),encoding="utf-8")
        os.replace(tmp,self.pending_path)
    def queue_revoke(self,host,device):
        with self.lock:
            info=self.devices.get(host,{})
            record=next((d for d in info.get("devices",[]) if d["id"]==device and not d["revoked"]),None)
            if host not in self.hosts or not valid_id(device) or not record: raise ValueError("Unknown device")
            if time.time()-record["last_seen"]<120: raise ValueError("Device is active")
            self.pending.setdefault(host,set()).add(device)
            self.save_pending()
    def probe_providers(self):
        with self.lock:
            if self.testing: return
            names=[k for k in PROVIDERS if self.enabled[k] and self.stats[k]["until"]<=time.time()]
            if not names: return
            self.testing=True
            for k in names: self.stats[k]["last"]="Testing"
        def work():
            try:
                with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
                    list(pool.map(lambda k:self.call_provider(k,"Python pathlib documentation" if k!="GitHub" else "python requests"),names))
            finally:
                with self.lock:self.testing=False
        threading.Thread(target=work,daemon=True).start()
    def configure(self, enabled):
        with self.lock:
            self.enabled={k:k in enabled for k in PROVIDERS}
            tmp=self.path.with_suffix(".tmp")
            tmp.write_text(json.dumps(self.enabled),encoding="utf-8"); os.replace(tmp,self.path)
    def authorized(self, host, auth):
        return host in self.hosts and hmac.compare_digest(auth.encode(),("Bearer "+self.hosts[host]).encode())
    def call_provider(self,name,query):
        with self.lock:
            stat=self.stats[name]
            if not self.enabled[name] or stat["until"]>time.time():
                if stat["last"]=="Testing": stat["last"]="Not tested"
                return []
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
    def search(self, query):
        if not public_query(query): raise ValueError("Invalid public query")
        if not self.slots.acquire(False): raise RuntimeError("Search busy")
        try:
            names=[k for k in PROVIDERS if k not in ("GitHub","Stack Exchange") or TECH.search(query)]
            # Prefer independent semantic indexes and technical sources; avoid consuming quotas of every provider for every question.
            chosen=[k for k in names if k!="Tavily"]
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                rows=[r for group in pool.map(lambda k:self.call_provider(k,query),chosen) for r in group]
            if not rows: rows=self.call_provider("Tavily",query)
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
        with self.lock:
            self.devices[host]={"seen":time.time(),"devices":entries}
            pending=self.pending.get(host,set())
            completed={d["id"] for d in entries if d["revoked"] or time.time()-d["last_seen"]<120}
            if pending.intersection(completed):
                pending.difference_update(completed); self.save_pending()
            return sorted(pending)
    def dashboard(self):
        esc=lambda s:html.escape(str(s),quote=True)
        def badge(message, tone):
            return f'<span class="status {tone}"><span class="dot" aria-hidden="true"></span>{esc(message)}</span>'
        def provider_status(stat, enabled):
            if not enabled: return ("Отключён","neutral")
            status=stat["last"]
            if status=="Testing": return ("Проверяется","neutral")
            if status=="OK": return ("Работает","good")
            if status=="Not tested": return ("Не проверен","neutral")
            if status=="No relevant results": return ("Нет подходящих результатов","warn")
            if status=="HTTP 429": return ("Лимит запросов · 429","warn")
            return ("Ошибка: "+status,"bad")
        def timestamp(value):
            return time.strftime("%d.%m.%Y, %H:%M UTC",time.gmtime(value)) if value else "Пока нет запросов"
        with self.lock:
            now=time.time()
            cards=[]; hosts=[]; devices=[]
            online_count=0; paired_count=0; active_count=0
            enabled_count=sum(self.enabled.values())
            types={"You.com":"Веб-поиск · MCP","Keenable":"Веб-поиск · MCP","Tavily":"Резервный веб-поиск","GitHub":"Технический поиск · API","Stack Exchange":"Технический поиск · API"}
            for k in PROVIDERS:
                stat=self.stats[k]; enabled=self.enabled[k]
                message,tone=provider_status(stat,enabled)
                cards.append(f"""<article class="provider">
                    <div class="provider-top"><div class="provider-label"><h3>{esc(k)}</h3><p>{esc(types.get(k,''))}</p></div>
                    <label class="switch"><input type="checkbox" name="provider" value="{esc(k)}" aria-label="Включить {esc(k)}" {"checked" if enabled else ""}><span class="track" aria-hidden="true"></span></label></div>
                    <div class="provider-meta">{badge(message,tone)}<span class="counter">{stat["ok"]} / {stat["calls"]} <span>успешных</span></span></div>
                </article>""")
            for hid in self.hosts:
                info=self.devices.get(hid,{}); fresh=now-info.get("seen",0)<90
                online_count+=int(fresh)
                hosts.append(f"""<article class="device"><div class="device-head"><div class="device-name"><span class="device-icon" aria-hidden="true">PC</span><h3>Nova Host</h3></div>{badge("В сети" if fresh else "Нет связи","good" if fresh else "neutral")}</div>
                    <dl><div><dt>Host ID</dt><dd class="identifier">{esc(hid)}</dd></div><div><dt>Последняя связь</dt><dd>{esc(timestamp(info.get("seen",0)))}</dd></div></dl></article>""")
                for d in info.get("devices",[]):
                    if d["revoked"]: continue
                    pending=d["id"] in self.pending.get(hid,set())
                    active=not d["revoked"] and fresh and now-d["last_seen"]<120
                    paired_count+=int(not d["revoked"]); active_count+=int(active)
                    status,tone=("Отозван","bad") if d["revoked"] else ("Активен","good") if active else ("Сопряжён","neutral")
                    if pending: status,tone=("Ожидает отключения","warn")
                    action=""
                    if not active and not pending and valid_id(d["id"]):
                        action=f'<details class="device-action"><summary>Удалить устройство</summary><form method="post" action="/admin/revoke"><input type="hidden" name="host" value="{esc(hid)}"><input type="hidden" name="device" value="{esc(d["id"])}"><p>Старая привязка будет отозвана. Чаты не удаляются.</p><button class="danger" type="submit">Подтвердить</button></form></details>'
                    devices.append(f"""<article class="device"><div class="device-head"><div class="device-name"><span class="device-icon phone-icon" aria-hidden="true"></span><h3>{esc(d["name"])}</h3></div>{badge(status,tone)}</div>
                        <dl><div><dt>ID устройства</dt><dd class="identifier">{esc(d["id"])}</dd></div><div><dt>Последняя активность</dt><dd>{esc(timestamp(d["last_seen"]))}</dd></div></dl>{action}</article>""")
        return f"""<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="dark"><title>Nova AI — Админка</title><link rel="stylesheet" href="/admin/style.css?v=3"></head>
<body><main>
<header class="topbar"><div class="brand"><span class="brand-mark" aria-hidden="true">✦</span><span>Nova AI <small>Администрирование</small></span></div><a href="/admin" class="refresh"><span aria-hidden="true">↻</span> Обновить</a></header>
<div class="intro"><h1>Панель управления</h1><p>Поисковые сервисы и подключения</p></div>
<div class="summary"><div class="metric"><span>Host в сети</span><strong>{online_count}<small> / {len(self.hosts)}</small></strong></div><div class="metric"><span>Устройства</span><strong>{paired_count}</strong></div><div class="metric"><span>Активны</span><strong>{active_count}</strong></div><div class="metric"><span>Источники</span><strong>{enabled_count}<small> / {len(PROVIDERS)}</small></strong></div></div>
<div class="dashboard">
<section class="panel search-panel"><div class="section-head"><h2>Источники поиска</h2><p>Выберите сервисы, которые Nova AI сможет использовать.</p></div><form method="post" action="/admin/settings"><div class="provider-list">{''.join(cards)}</div><button class="save" type="submit">Сохранить настройки</button></form><form method="post" action="/admin/probe"><button class="test" type="submit">Проверить все источники</button></form><p class="note">GitHub и Stack Exchange используются для технических запросов, Tavily — резервный источник. Счётчики с момента запуска сервиса.</p></section>
<div class="connections"><section class="panel"><div class="section-head"><h2>Компьютеры <span class="section-count">{len(hosts)}</span></h2></div><div class="device-list">{''.join(hosts) or '<p class="empty">Нет зарегистрированных Host.</p>'}</div></section>
<section class="panel"><div class="section-head"><h2>Устройства пользователей <span class="section-count">{len(devices)}</span></h2></div><div class="device-list">{''.join(devices) or '<p class="empty">Ожидаем данные от Nova Host.</p>'}</div><p class="note">Активен — успешный запрос за последние 2 минуты. Сопряжённые устройства не обязательно сейчас в сети.</p></section></div>
</div><footer>Nova AI · Защищённое управление</footer>
</main></body></html>"""
CSS="""*{box-sizing:border-box}html{color-scheme:dark;-webkit-text-size-adjust:100%;text-size-adjust:100%}
:root{--bg:#101114;--panel:#191a20;--card:#20212a;--border:#30313d;--text:#f2f2f7;--muted:#a6a7b6;--accent:#c0baff;--good:#82dca9;--warn:#f3c882;--bad:#f5a0ac}
body{margin:0;background:var(--bg);color:var(--text);font:16px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif}
main{max-width:1180px;margin:auto;padding:24px clamp(12px,3vw,32px) 40px}
.topbar{display:flex;align-items:center;justify-content:space-between;gap:12px;padding-bottom:20px;border-bottom:1px solid var(--border)}
.brand{display:flex;align-items:center;gap:10px;min-width:0;font-weight:700;font-size:17px}
.brand small{display:block;font-weight:400;font-size:12px;color:var(--muted)}
.brand-mark{display:grid;place-items:center;flex:none;width:40px;height:40px;background:#2c2b44;color:var(--accent);font-size:28px;border-radius:12px}
.refresh{display:inline-flex;align-items:center;justify-content:center;gap:6px;min-height:44px;text-decoration:none;color:var(--text);background:var(--panel);border:1px solid var(--border);border-radius:12px;padding:8px 13px;font-size:14px;white-space:nowrap}
.refresh span{font-size:20px;color:var(--accent);line-height:1}
.intro{margin:27px 0 20px}h1{font-size:clamp(25px,4vw,34px);letter-spacing:-.6px;line-height:1.2;margin:0 0 5px}.intro p{margin:0;color:var(--muted);font-size:14px}
.summary{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:10px;margin-bottom:22px}
.metric{min-width:0;background:var(--panel);border:1px solid var(--border);border-radius:14px;padding:15px 17px;display:flex;flex-direction:column;gap:7px}
.metric>span{color:var(--muted);font-size:13px}.metric strong{font-size:28px;font-weight:720;line-height:1.1;font-variant-numeric:tabular-nums}.metric strong small{font-size:14px;font-weight:500;color:var(--muted)}
.dashboard{display:grid;grid-template-columns:minmax(0,1.08fr) minmax(0,1fr);gap:18px;align-items:start}.connections{display:grid;gap:18px;min-width:0}
.panel{min-width:0;background:var(--panel);border:1px solid var(--border);border-radius:18px;padding:19px}
.section-head{margin-bottom:15px}.section-head h2{display:flex;align-items:center;flex-wrap:wrap;gap:8px;font-size:20px;line-height:1.25;margin:0;font-weight:680;letter-spacing:-.2px}.section-head p{color:var(--muted);font-size:13px;margin:6px 0 0}
.section-count{font-size:13px;color:var(--muted);background:#292a35;border-radius:8px;padding:3px 8px;font-weight:600;white-space:nowrap}
.provider-list,.device-list{display:grid;gap:9px;min-width:0}
.provider,.device{min-width:0;background:var(--card);border:1px solid var(--border);border-radius:13px;padding:14px}
.provider-top,.device-head{display:flex;align-items:center;justify-content:space-between;gap:10px;min-width:0}
.provider-label{min-width:0}.provider h3,.device h3{font-size:16px;line-height:1.35;margin:0;font-weight:650;overflow-wrap:break-word}.provider-label p{margin:3px 0 0;color:var(--muted);font-size:12px}
.provider-meta{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:7px;margin-top:13px}
.status{display:inline-flex;align-items:center;gap:6px;max-width:100%;font-size:12px;font-weight:600;line-height:1.35;padding:5px 9px;border-radius:8px;background:#33343e;color:#c4c6d1;overflow-wrap:break-word}
.status.good{color:var(--good);background:#233b32}.status.warn{color:var(--warn);background:#433729}.status.bad{color:var(--bad);background:#452c36}.dot{width:7px;height:7px;border-radius:50%;flex:none;background:currentColor}
.counter{font-size:12px;white-space:nowrap;color:var(--text);font-variant-numeric:tabular-nums}.counter span{color:var(--muted)}
.switch{display:block;position:relative;width:48px;height:44px;flex:none;cursor:pointer}.switch input{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;cursor:pointer;z-index:1}.track{position:absolute;left:0;top:8px;width:48px;height:28px;border-radius:20px;background:#454651;border:1px solid #555663;transition:background .12s}.track:before{content:"";position:absolute;top:3px;left:3px;width:20px;height:20px;border-radius:50%;background:#d4d5de;box-shadow:0 1px 3px #0003;transition:transform .12s}.switch input:checked+.track{background:#a79cf2;border-color:#a79cf2}.switch input:checked+.track:before{transform:translateX(20px);background:#fff}.switch input:focus-visible+.track{outline:2px solid var(--accent);outline-offset:3px}
.save{display:block;width:100%;border:0;background:var(--accent);color:#171524;font:inherit;font-size:15px;font-weight:700;padding:13px 15px;border-radius:12px;min-height:48px;cursor:pointer;margin-top:15px}.save:hover{background:#d1ccff}.refresh:focus-visible,.save:focus-visible{outline:2px solid var(--accent);outline-offset:4px}
.device-name{display:flex;align-items:center;gap:9px;min-width:0}.device-head{flex-wrap:wrap}.device-icon{display:grid;place-items:center;flex:none;background:#303044;color:var(--accent);font-size:11px;font-weight:800;width:32px;height:32px;border-radius:9px}.phone-icon:before{content:"";display:block;width:11px;height:19px;border:2px solid currentColor;border-radius:4px}
dl{display:grid;gap:10px;margin:13px 0 0;padding-top:11px;border-top:1px solid var(--border)}dl div{min-width:0}dt{font-size:12px;color:var(--muted);margin-bottom:3px}dd{margin:0;font-size:13px;line-height:1.45;overflow-wrap:break-word}.identifier{font:12px/1.5 ui-monospace,SFMono-Regular,Consolas,monospace;overflow-wrap:anywhere;color:#dbdbe6;user-select:all;-webkit-user-select:all}
.note,.empty{color:var(--muted);font-size:12px;margin:13px 0 0;line-height:1.5}.empty{margin:0;padding:10px 0}.note{padding-top:9px}footer{font-size:12px;color:var(--muted);text-align:center;margin-top:26px}
.test,.danger{width:100%;margin-top:10px;padding:12px;border:1px solid var(--border);border-radius:11px;color:var(--text);background:var(--card);font:inherit;cursor:pointer}.danger{color:var(--bad);border-color:var(--bad)}.device-action{margin-top:12px;color:var(--bad);font-size:13px}.device-action summary{cursor:pointer}.device-action p{color:var(--muted)}
@media(max-width:760px){main{padding:18px 12px 32px}.dashboard{grid-template-columns:minmax(0,1fr);gap:14px}.connections{gap:14px}.summary{grid-template-columns:repeat(2,minmax(0,1fr));gap:9px;margin-bottom:15px}.metric{padding:13px 14px}.topbar{padding-bottom:15px}.intro{margin:22px 0 17px}.panel{padding:15px;border-radius:16px}.provider,.device{padding:12px}.section-head h2{font-size:19px}}
@media(max-width:360px){main{padding-left:9px;padding-right:9px}.panel{padding:11px}.brand small{font-size:11px}.refresh{padding:8px 9px;font-size:13px}.metric strong{font-size:25px}.device-head .status{font-size:11px}.provider-meta{justify-content:flex-start}.provider-meta .counter{margin-left:auto}}
@media(prefers-reduced-motion:reduce){*{transition:none!important}}
"""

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
        elif self.path.split("?",1)[0]=="/admin/style.css": self.send_body(200,CSS,"text/css; charset=utf-8")
        elif re.fullmatch(r"/api/nova/media/[a-f0-9]{64}\.(jpg|png|webp)",self.path):
            file=self.server.state.path.parent/"media"/self.path.rsplit("/",1)[1]
            try:
                if file.stat().st_size>visual_research.MAX_IMAGE: raise ValueError()
                data=file.read_bytes(); mime,_=visual_research.image_type(data)
                self.send_body(200,data,mime)
            except (OSError,ValueError): self.send_body(404,{"error":"Image expired or unavailable"})
        else: self.send_body(404,{"error":"Not found"})
    def do_POST(self):
        state=self.server.state
        try:
            if self.path in ("/admin/settings","/admin/probe","/admin/revoke"):
                if self.headers.get("Origin")!="https://"+self.server.domain: self.send_body(403,{"error":"Invalid origin"}); return
                if self.path!="/admin/probe" and self.headers.get("Content-Type","").split(";")[0]!="application/x-www-form-urlencoded": raise ValueError()
                if self.path=="/admin/probe":
                    state.probe_providers()
                else:
                    form=parse_qs(self.read_body(4096).decode())
                    if self.path=="/admin/settings": state.configure(form.get("provider",[]))
                    else: state.queue_revoke(form.get("host",[""])[0],form.get("device",[""])[0])
                self.send_response(303); self.send_header("Location","/admin"); self.send_header("Content-Length","0"); self.end_headers(); return
            if self.path not in ("/api/nova/search","/api/nova/heartbeat","/api/nova/research"): self.send_body(404,{"error":"Not found"}); return
            host=self.headers.get("X-Nova-Host","")
            if not state.authorized(host,self.headers.get("Authorization","")): self.send_body(401,{"error":"Unauthorized"}); return
            value=json.loads(self.read_body(65536))
            if not isinstance(value,dict): raise ValueError()
            if self.path.endswith("/search"):
                self.send_body(200,{"results":state.search(value.get("query"))})
            elif self.path.endswith("/research"):
                if not state.research_slots.acquire(False): raise RuntimeError("Research busy")
                try: result=visual_research.research(value.get("query"),value.get("urls",[]),state.path.parent/"media",self.server.domain,value.get("images",True) is True,value.get("candidates",[]))
                finally: state.research_slots.release()
                self.send_body(200,result)
            else:
                pending=state.heartbeat(host,value); self.send_body(200,{"ok":True,"revoke":pending})
        except (ValueError,TypeError,KeyError): self.send_body(400,{"error":"Invalid request"})
        except RuntimeError: self.send_body(503,{"error":"Search temporarily unavailable"})

def main():
    p=argparse.ArgumentParser(); p.add_argument("--hosts",required=True); p.add_argument("--state",required=True); p.add_argument("--domain",required=True); p.add_argument("--port",type=int,default=8791)
    args=p.parse_args()
    server=ThreadingHTTPServer(("127.0.0.1",args.port),Handler); server.state=State(args.state,json.loads(Path(args.hosts).read_text())); server.domain=args.domain; server.serve_forever()
if __name__=="__main__": main()
