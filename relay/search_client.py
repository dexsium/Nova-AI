"""Authenticated HTTPS client for the operator's configured Nova Relay."""
import json, urllib.request, urllib.parse
from host.provider import NoRedirect

def post(settings, host_id, route, payload, timeout=40):
    from relay.wss_host import valid_url
    if not valid_url(settings["url"]) or route not in ("search","heartbeat","research"):
        raise ValueError("Invalid relay API")
    url="https://"+urllib.parse.urlsplit(settings["url"]).netloc+"/api/nova/"+route
    req=urllib.request.Request(url,data=json.dumps(payload,ensure_ascii=False).encode(),headers={"Content-Type":"application/json","Authorization":"Bearer "+settings["secret"],"X-Nova-Host":host_id})
    try:
        with urllib.request.build_opener(NoRedirect()).open(req,timeout=timeout) as response:
            raw=response.read(512001)
            if len(raw)>512000: raise ValueError("Relay response too large")
            return json.loads(raw)
    except OSError as e: raise RuntimeError("Relay search unavailable") from None

def configured():
    from relay.wss_host import load_settings,home
    settings=load_settings()
    if not settings: return None
    config=home()/"config.json"
    if not config.exists(): return None
    return settings,json.loads(config.read_text(encoding="utf-8"))["host_id"]

def search(query):
    pair=configured()
    if not pair: return []
    return post(*pair,"search",{"query":query}).get("results",[])

def research(query,urls,images=True,candidates=None):
    pair=configured()
    if not pair: return {"pages":[],"images":[],"note":"Research gateway unavailable"}
    return post(*pair,"research",{"query":query,"urls":urls[:4],"images":images,"candidates":candidates or []},timeout=70)
