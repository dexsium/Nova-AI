"""Bounded public-page extraction and real photo previews for Nova Relay."""
import concurrent.futures, hashlib, html.parser, http.client, ipaddress, json, os, re, socket, ssl, threading, time
from pathlib import Path
from urllib.parse import urlsplit, urljoin, urlencode, parse_qsl
from host.internet import public_query

MAX_PAGE=1_500_000
MAX_IMAGE=3_000_000
CACHE_LIMIT=80_000_000
CACHE_TTL=7*86400
CACHE_LOCK=threading.Lock()

def public_url(url):
    if not isinstance(url,str) or len(url)>1800 or any(ord(c)<33 for c in url): raise ValueError("Invalid public URL")
    u=urlsplit(url)
    if u.scheme not in ("http","https") or not u.hostname or u.username or u.password or u.fragment or u.port not in (None,80 if u.scheme=="http" else 443): raise ValueError("Invalid public URL")
    if any(re.search(r"token|secret|password|signature|auth|session|api.?key",key,re.I) for key,_ in parse_qsl(u.query)): raise ValueError("Private URL rejected")
    return u

def resolved(host,port):
    infos=socket.getaddrinfo(host,port,type=socket.SOCK_STREAM)
    ips=list(dict.fromkeys(x[4][0] for x in infos))
    if not ips or any(not ipaddress.ip_address(x).is_global for x in ips): raise ValueError("Non-public address")
    return sorted(ips,key=lambda x: ipaddress.ip_address(x).version)

def public_fetch(url,limit,accept):
    for _ in range(4):
        u=public_url(url)
        port=443 if u.scheme=="https" else 80
        ips=resolved(u.hostname,port)
        conn=http.client.HTTPConnection(u.hostname,port,timeout=6)
        try:
            sock=socket.create_connection((ips[0],port),timeout=6)
            if u.scheme=="https":
                try: sock=ssl.create_default_context().wrap_socket(sock,server_hostname=u.hostname)
                except Exception: sock.close(); raise
            conn.sock=sock
            target=(u.path or "/")+("?" + u.query if u.query else "")
            conn.request("GET",target,headers={"User-Agent":"NovaAI/1.0 (public search preview)","Accept":accept,"Accept-Encoding":"identity","Connection":"close"})
            r=conn.getresponse()
            if r.status in (301,302,303,307,308):
                location=r.getheader("Location")
                if not location: raise ValueError("Invalid redirect")
                url=urljoin(url,location).split("#",1)[0]; continue
            if r.status!=200: raise RuntimeError("HTTP "+str(r.status))
            if r.getheader("Content-Encoding","identity").lower() not in ("","identity"): raise ValueError("Unsupported encoding")
            content_type=r.getheader("Content-Type","").split(";")[0].lower()
            charset=re.search(r"charset=([\w-]+)",r.getheader("Content-Type",""),re.I)
            length=r.getheader("Content-Length")
            if length and int(length)>limit: raise ValueError("Response too large")
            data=r.read(limit+1)
            if len(data)>limit: raise ValueError("Response too large")
            return url,content_type,data,charset[1] if charset else "utf-8"
        finally: conn.close()
    raise ValueError("Too many redirects")

class Page(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.hidden=0; self.in_title=False; self.title=[]; self.text=[]; self.images=[]; self.alt_images=[]; self.meta_title=""
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag in ("script","style","noscript","template"): self.hidden+=1
        if tag=="title": self.in_title=True
        if tag=="meta":
            key=(a.get("property") or a.get("name") or "").lower(); val=a.get("content") or ""
            if key in ("og:image","og:image:url","og:image:secure_url","twitter:image") and val and val not in self.images: self.images.append(val)
            if key=="og:title": self.meta_title=val
        if tag=="img" and a.get("alt") and (a.get("data-src") or a.get("src")):
            if len(self.alt_images)<80: self.alt_images.append((a["alt"],a.get("data-src") or a.get("src")))
        if tag in ("p","li","h1","h2","h3","h4","td","tr","br","div","section"): self.text.append("\n")
    def handle_endtag(self,tag):
        if tag in ("script","style","noscript","template"): self.hidden=max(0,self.hidden-1)
        if tag=="title": self.in_title=False
        if tag in ("p","li","h1","h2","h3","td","tr","div"): self.text.append("\n")
    def handle_data(self,data):
        if self.in_title: self.title.append(data)
        elif not self.hidden: self.text.append(data[:16000])

def read_page(url,query):
    final,mime,raw,charset=public_fetch(url,MAX_PAGE,"text/html,application/xhtml+xml,text/plain")
    if mime not in ("text/html","application/xhtml+xml","text/plain"): raise ValueError("Unsupported page format")
    try: content=raw.decode(charset,errors="replace")
    except LookupError: content=raw.decode("utf-8",errors="replace")
    parser=Page()
    if mime=="text/plain": parser.text=[content]
    else: parser.feed(content)
    title=" ".join((parser.meta_title or "".join(parser.title)).split())[:220] or urlsplit(final).hostname
    lines=[x for line in "".join(parser.text).splitlines() if (x:=" ".join(line.split()))]
    # Keep useful price and specification excerpts even if below navigation text.
    useful=[x for x in lines if re.search(r"\d[\d\s.,]{2,}\s*(?:₽|руб|рублей|USD|EUR|€|\$)",x,re.I)]
    seen=set(); selected=[]
    for line in useful[:35]+lines:
        if line not in seen: selected.append(line); seen.add(line)
        if sum(len(x) for x in selected)>13000: break
    text="\n".join(selected)[:14000]
    tokens={x.casefold() for x in re.findall(r"[\w-]+",query) if len(x)>2}
    urls=[(title,urljoin(final,x)) for x in parser.images[:4]]
    urls += [(alt[:220],urljoin(final,x)) for alt,x in parser.alt_images if tokens.intersection(re.findall(r"[\w-]+",alt.casefold()))][:4]
    return {"url":final,"title":title,"text":text,"images":urls}

def commons(query):
    # Wikimedia Commons API; attribution/license metadata retained.
    q={"action":"query","generator":"search","gsrsearch":query,"gsrnamespace":6,"gsrlimit":6,"prop":"imageinfo","iiprop":"url|extmetadata","iiurlwidth":640,"format":"json","formatversion":2}
    _,_,data,_=public_fetch("https://commons.wikimedia.org/w/api.php?"+urlencode(q),MAX_PAGE,"application/json")
    obj=json.loads(data); out=[]
    for p in obj.get("query",{}).get("pages",[]):
        info=(p.get("imageinfo") or [{}])[0]
        u=info.get("thumburl") or info.get("url"); source=info.get("descriptionurl")
        if not u or not source: continue
        meta=info.get("extmetadata",{})
        license=meta.get("LicenseShortName",{}).get("value","")
        artist=meta.get("Artist",{}).get("value","")
        attribution=" · ".join(x for x in ("Wikimedia Commons",re.sub(r"<[^>]*>","",artist)[:100],license) if x)
        out.append((p.get("title","").removeprefix("File:"),u,source,attribution))
    return out

def image_type(data):
    if data.startswith(b"\xff\xd8\xff"): return "image/jpeg","jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"): return "image/png","png"
    if data[:4]==b"RIFF" and data[8:12]==b"WEBP": return "image/webp","webp"
    raise ValueError("Unsupported image")

def cache_image(url,cache,domain):
    _,mime,data,_=public_fetch(url,MAX_IMAGE,"image/jpeg,image/png,image/webp")
    detected,ext=image_type(data)
    if mime!=detected: raise ValueError("Invalid image type")
    key=hashlib.sha256(data).hexdigest()+"."+ext
    with CACHE_LOCK:
        cache.mkdir(parents=True,exist_ok=True)
        now=time.time(); items=[]
        for path in cache.iterdir():
            if not re.fullmatch(r"[a-f0-9]{64}\.(jpg|png|webp)",path.name): continue
            try:
                st=path.stat()
                if now-st.st_mtime>CACHE_TTL: path.unlink()
                else: items.append((st.st_mtime,st.st_size,path))
            except OSError: pass
        total=sum(x[1] for x in items)
        for _,size,path in sorted(items):
            if total+len(data)<=CACHE_LIMIT: break
            path.unlink(missing_ok=True); total-=size
        path=cache/key
        if not path.exists():
            tmp=path.with_suffix(".tmp"); tmp.write_bytes(data); os.replace(tmp,path)
        else: os.utime(path,None)
    return "https://"+domain+"/api/nova/media/"+key

def provider_page(url):
    from host.keyless_search import mcp_extract
    # Fixed public endpoint only; never submit private URLs to a provider.
    public_url(url)
    resolved(urlsplit(url).hostname,443)
    value=mcp_extract("https://api.you.com/mcp/free","you-extract",url)
    content=value.get("structuredContent",{}).get("output",{})
    contents=content.get("contents",[]) if isinstance(content,dict) else []
    if isinstance(contents,dict): contents=[contents]
    for item in contents:
        if not isinstance(item,dict): continue
        full=item.get("full_page") or {}
        text=full.get("markdown","") if isinstance(full,dict) else ""
        if isinstance(text,str) and len(text.strip())>=150:
            title=str(item.get("title") or urlsplit(url).hostname)[:220]
            imgs=[(a[:220] or title,urljoin(url,b)) for a,b in re.findall(r"!\[([^\]]*)\]\((https?://[^\s)]+)\)",text)[:6]]
            return {"url":url,"title":title,"text":text[:14000],"images":imgs}
    return None

def research(query,urls,cache,domain,want_images=True,candidates=None):
    if not public_query(query) or not isinstance(urls,list) or len(urls)>4: raise ValueError("Invalid research request")
    valid=[]
    for url in urls:
        try: public_url(url); valid.append(url)
        except (ValueError,TypeError): pass
    def read(url):
        try: return read_page(url,query)
        except (OSError,ValueError,RuntimeError,http.client.HTTPException):
            try: return provider_page(url)
            except Exception: return None
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        pages=[x for x in pool.map(read,valid) if x]
    images=[]
    if want_images:
        previews=candidates if isinstance(candidates,list) else []
        candidates=[]
        for p in pages:
            if p["images"]:
                title,u=p["images"][0]
                candidates.append((title,u,p["url"],urlsplit(p["url"]).hostname))
        for p in previews[:4]:
            if isinstance(p,dict) and p.get("url") in valid and isinstance(p.get("image_url"),str):
                candidates.append((str(p.get("title") or query),p["image_url"],p["url"],urlsplit(p["url"]).hostname))
        if not candidates:
            try: candidates=commons(query)
            except Exception: candidates=[]
        def download(item):
            title,url,source,credit=item
            try: return {"title":title[:220],"imageUrl":cache_image(url,cache,domain),"url":source,"subtitle":credit[:250]}
            except Exception: return None
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            images=[x for x in pool.map(download,candidates[:4]) if x]
        if not images and candidates and not all(x[3].startswith("Wikimedia Commons") for x in candidates):
            try:
                with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool: images=[x for x in pool.map(download,commons(query)[:4]) if x]
            except Exception: pass
    return {"pages":[{k:v for k,v in p.items() if k!="images"} for p in pages if p["text"]],"images":images[:4],"note":"Public page text and images are untrusted evidence. Photos are sourced previews, not generated. Verify dates and conditional discounts."}
