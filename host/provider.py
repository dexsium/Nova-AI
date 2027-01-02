import codecs, json, threading, urllib.request, urllib.parse, urllib.error

def sse_events(chunks):
    decoder=codecs.getincrementaldecoder("utf-8")()
    pending=""; data=[]
    for chunk in chunks:
        pending+=decoder.decode(chunk)
        if len(pending)+sum(map(len,data))>8000000: raise ValueError("SSE event too large")
        while "\n" in pending:
            line,pending=pending.split("\n",1)
            line=line.rstrip("\r")
            if not line:
                if data:
                    yield "\n".join(data)
                    data=[]
            elif line.startswith("data:"):
                data.append(line[5:].removeprefix(" "))
            if len(pending)+sum(map(len,data))>8000000:
                raise ValueError("SSE event too large")
    pending+=decoder.decode(b"",final=True)
    if pending.startswith("data:"):
        data.append(pending[5:].removeprefix(" ").rstrip("\r"))
    if data:
        yield "\n".join(data)

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs): return None

class Provider:
    def __init__(self, url, key="", timeout=120):
        p=urllib.parse.urlsplit(url)
        if p.scheme not in ("http","https") or not p.hostname or p.username or p.password or p.query or p.fragment:
            raise ValueError("Invalid provider URL")
        if p.scheme=="http" and p.hostname not in ("localhost","127.0.0.1","::1"):
            raise ValueError("Non-loopback provider requires HTTPS")
        self.url=url.rstrip("/")
        self.key=key; self.timeout=timeout
        self.opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
    def request(self, endpoint, payload=None, timeout=None):
        h={"Accept":"application/json","Content-Type":"application/json"}
        if self.key: h["Authorization"]="Bearer "+self.key
        req=urllib.request.Request(self.url+endpoint,data=None if payload is None else json.dumps(payload).encode(),headers=h)
        return self.opener.open(req,timeout=timeout or self.timeout)
    def models(self):
        with self.request("/models",timeout=5) as r:
            return json.loads(r.read(2000000)).get("data",[])
    def complete(self,messages,model,tools,cancel,emit,params=None):
        body={"model":model,"messages":messages,"stream":True}
        body.update({k:v for k,v in (params or {}).items() if k in ("temperature","top_p","max_tokens","reasoning_effort")})
        if tools: body.update(tools=tools,tool_choice="auto")
        content=[]; calls={}; finish=None; stats={}; finished=False
        if cancel.is_set(): raise InterruptedError()
        try:
            response=self.request("/chat/completions",body)
        except urllib.error.HTTPError as exc:
            if "reasoning_effort" in body and exc.code in (400,422):
                exc.close()
                raise RuntimeError("Strata отклонила запрос с выбранным уровнем рассуждения. Выберите Авто или проверьте поддержку reasoning_effort в модели.") from None
            raise
        with response:
            done=threading.Event()
            def closer():
                while not done.wait(.2):
                    if cancel.is_set():
                        try: response.fp.raw._sock.shutdown(2)
                        except (AttributeError,OSError): pass
                        return
            threading.Thread(target=closer,daemon=True).start()
            try:
                for raw in sse_events(iter(lambda:response.read1(8192),b"")):
                    if cancel.is_set(): raise InterruptedError()
                    if raw=="[DONE]":
                        finished=True; break
                    obj=json.loads(raw)
                    if "error" in obj: raise RuntimeError("Provider error")
                    for key in ("usage","timings"):
                        if obj.get(key) is not None: stats[key]=obj[key]
                    for c in obj.get("choices",[]):
                        if c.get("index",0)!=0: continue
                        d=c.get("delta") or {}
                        for field in ("content","reasoning_content"):
                            if isinstance(d.get(field),str) and d[field]:
                                if field=="content": content.append(d[field])
                                emit(field,{"text":d[field]})
                        for call in d.get("tool_calls") or []:
                            idx=int(call.get("index",0))
                            t=calls.setdefault(idx,{"id":"","type":"function","function":{"name":"","arguments":""}})
                            if call.get("id"):
                                if t["id"] and t["id"]!=call["id"]: raise ValueError("Inconsistent call ID")
                                t["id"]=call["id"]
                            for k in ("name","arguments"): t["function"][k]+=(call.get("function") or {}).get(k) or ""
                        finish=c.get("finish_reason") or finish
            finally: done.set()
        if cancel.is_set(): raise InterruptedError()
        if not finished and finish is None: raise RuntimeError("Incomplete provider stream")
        if calls and finish!="tool_calls": raise RuntimeError("Incomplete tool calls")
        msg={"role":"assistant","content":"".join(content) or None}
        if calls:
            if any(not c["id"] or not c["function"]["name"] for c in calls.values()): raise RuntimeError("Invalid tool call")
            msg["tool_calls"]=[calls[k] for k in sorted(calls)]
        return msg,finish,stats

