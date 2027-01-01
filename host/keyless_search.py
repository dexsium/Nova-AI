"""Independent keyless public search adapters. No conversation or credentials."""
import gzip, io, json, re, urllib.request, urllib.parse, urllib.error
from host.provider import NoRedirect
from host.internet import _valid_results, _plain, _tavily

PROVIDERS = ("You.com", "Keenable", "Tavily", "GitHub", "Stack Exchange")
TECH = re.compile(r"(?i)\b(?:python|swift|javascript|typescript|github|linux|windows|docker|api|sdk|error|exception|stack\s*overflow|react|npm|pip|sql|rust|java|kotlin|c\+\+|git|code|programming|debug|ssl|tls|http|nginx|websocket)\b|\u043a\u043e\u0434|\u043e\u0448\u0438\u0431\u043a|\u043f\u0440\u043e\u0433\u0440\u0430\u043c\u043c")

def request(url, params=None, payload=None, headers=None, rpc_id=None):
    if params: url += "?" + urllib.parse.urlencode(params)
    h={"Accept":"application/json, text/event-stream","User-Agent":"NovaAI/1.0","Accept-Encoding":"gzip",**(headers or {})}
    data=None
    if payload is not None:
        h["Content-Type"]="application/json"
        data=json.dumps(payload,ensure_ascii=False).encode()
    req=urllib.request.Request(url,data=data,headers=h)
    try:
        with urllib.request.build_opener(NoRedirect()).open(req,timeout=8) as response:
            meta=response.headers
            if response.status==202 or response.status==204: return {},meta
            if "text/event-stream" in meta.get("Content-Type",""):
                stream=response
                if meta.get("Content-Encoding","").lower()=="gzip": stream=gzip.GzipFile(fileobj=response)
                total=0; lines=[]
                while total<1024*1024:
                    line=stream.readline(65537); total+=len(line)
                    if not line: break
                    if line.startswith(b"data:"): lines.append(line[5:].strip())
                    elif not line.strip() and lines:
                        obj=json.loads(b"\n".join(lines)); lines=[]
                        if isinstance(obj,dict) and obj.get("id")==rpc_id: return obj,meta
                raise ValueError("No matching MCP response")
            raw=response.read(1024*1024+1)
            if meta.get("Content-Encoding","").lower()=="gzip":
                raw=gzip.GzipFile(fileobj=io.BytesIO(raw)).read(1024*1024+1)
            if len(raw)>1024*1024: raise ValueError("Response too large")
            return json.loads(raw),meta
    except urllib.error.HTTPError as e: raise RuntimeError("HTTP "+str(e.code)) from None
    except (OSError,ValueError) as e: raise RuntimeError(type(e).__name__) from None

def mcp_search(url, tool, query):
    return mcp_call(url,tool,query,False)

def mcp_extract(url,tool,page):
    return mcp_call(url,tool,page,True)

def mcp_call(url, tool, query, extract):
    h={}
    def call(method, params, i=None):
        msg={"jsonrpc":"2.0","method":method,"params":params}
        if i is not None: msg["id"]=i
        obj,meta=request(url,payload=msg,headers=h,rpc_id=i)
        sid=meta.get("Mcp-Session-Id")
        if sid: h["Mcp-Session-Id"]=sid
        if obj.get("error"): raise RuntimeError("MCP protocol error")
        return obj.get("result",{})
    init=call("initialize",{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"NovaAI","version":"1.0"}},1)
    h["MCP-Protocol-Version"]=init.get("protocolVersion","2025-03-26")
    call("notifications/initialized",{})
    tools=call("tools/list",{},2).get("tools",[])
    entry=next((x for x in tools if x.get("name")==tool),None)
    if not entry: raise RuntimeError("Search tool unavailable")
    schema=entry.get("inputSchema",{}); props=schema.get("properties",{})
    if extract:
        key=next((x for x in ("urls","url","page_urls","page_url") if x in props),None)
        if not key: raise RuntimeError("Unsupported extraction schema")
        args={key:[query] if props[key].get("type")=="array" or key.endswith("urls") else query}
        if "objective" in props: args["objective"]="Extract factual page text, prices, specifications and publication date."
        if any(k not in args for k in schema.get("required",[])): raise RuntimeError("Unsupported required extraction parameter")
        result=call("tools/call",{"name":tool,"arguments":args},3)
        if result.get("isError"): raise RuntimeError("Extraction failed")
        return result
    key=next((x for x in ("query","q","search_query","searchQuery") if x in props),None)
    if not key:
        key=next((x for x in ("queries","search_queries") if x in props),None)
        if not key: raise RuntimeError("Unsupported search schema")
        args={key:[query]}
    else: args={key:query}
    for k in ("count","limit","max_results","num_results","numResults"):
        if k in props and props[k].get("type")=="integer": args[k]=min(8,props[k].get("maximum",8))
    if tool=="search_web_pages" and "objective" in props:
        args["objective"]="Find sources directly answering this public search query: "+query+". Prefer primary sources and factual excerpts, and distinguish dates and locations when relevant."
    if any(k not in args for k in schema.get("required",[])): raise RuntimeError("Unsupported required search parameter")
    result=call("tools/call",{"name":tool,"arguments":args},3)
    if result.get("isError"):
        if re.search(r"rate.limit|too many requests|quota",json.dumps(result),re.I): raise RuntimeError("HTTP 429")
        raise RuntimeError("MCP tool returned error")
    return parse_mcp(result)

def parse_mcp(value):
    rows=[]
    def visit(x,depth=0):
        if depth>12 or len(rows)>=32: return
        if isinstance(x,list):
            for item in x: visit(item,depth+1)
        elif isinstance(x,dict):
            url=x.get("url") or x.get("link") or x.get("uri")
            title=x.get("title") or x.get("name")
            excerpt=x.get("snippet") or x.get("description") or x.get("excerpt") or x.get("content") or x.get("snippets") or x.get("text") or ""
            if isinstance(excerpt,list): excerpt=" ".join(str(a) for a in excerpt)
            if isinstance(url,str) and isinstance(title,str):
                row={"url":url,"title":title,"snippet":_plain(str(excerpt))}
                published=x.get("published_at") or x.get("page_age") or x.get("published")
                if isinstance(published,str): row["published_at"]=published
                thumb=x.get("thumbnail_url") or x.get("thumbnail") or x.get("image_url")
                if isinstance(thumb,str): row["image_url"]=thumb
                rows.append(row)
            else:
                for v in x.values(): visit(v,depth+1)
        elif isinstance(x,str):
            try: visit(json.loads(x),depth+1)
            except ValueError:
                # Keenable MCP's text output has explicit result blocks, not just Markdown links.
                blocks=list(re.finditer(r"(?m)^Title:[ \t]*(.+)\nURL:[ \t]*(https?://[^\s]+)[ \t]*$",x))
                if blocks:
                    for i,m in enumerate(blocks):
                        body=x[m.end():blocks[i+1].start() if i+1<len(blocks) else len(x)]
                        snippet=body.split("Snippets:",1)[-1].strip().rstrip("-").strip()
                        row={"url":m[2],"title":m[1],"snippet":snippet}
                        for label,key in (("Acquired","indexed_at"),("Published","published_at")):
                            date=re.search(r"(?m)^"+label+r":\s*(\d{4}-\d{2}-\d{2}[^\n]*)",body)
                            if date: row[key]=date[1]
                        rows.append(row)
                    return
                # Markdown links with bounded following excerpt; no invented URLs.
                for m in re.finditer(r"\[([^\]\n]+)\]\((https?://[^\s)]+)\)([^\n]*(?:\n[^\n]+){0,2})",x):
                    rows.append({"url":m[2],"title":m[1],"snippet":m[3].strip()})
                    if len(rows)>=32: break
    if isinstance(value,dict) and value.get("structuredContent"): visit(value["structuredContent"])
    if not rows: visit(value)
    return _valid_results(rows)

def you(query): return mcp_search("https://api.you.com/mcp/free","you-search",query)
def keenable(query): return mcp_search("https://api.keenable.ai/mcp","search_web_pages",query)
def github(query):
    data,_=request("https://api.github.com/search/repositories",{"q":query,"per_page":8},headers={"Accept":"application/vnd.github+json"})
    return _valid_results([{"url":x.get("html_url"),"title":x.get("full_name"),"snippet":x.get("description")} for x in data.get("items",[])])
def stack(query):
    data,_=request("https://api.stackexchange.com/2.3/search/advanced",{"q":query,"site":"stackoverflow","sort":"relevance","pagesize":8,"filter":"withbody"})
    return _valid_results([{"url":x.get("link"),"title":_plain(x.get("title")),"snippet":_plain(x.get("body"))} for x in data.get("items",[])])
FUNCTIONS={"You.com":you,"Keenable":keenable,"Tavily":_tavily,"GitHub":github,"Stack Exchange":stack}
