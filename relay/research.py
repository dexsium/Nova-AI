"""Bounded public-page extraction and real photo previews for Nova Relay."""
import io, concurrent.futures, hashlib, html.parser, http.client, ipaddress, json, os, re, socket, ssl, threading, time
from pathlib import Path
from urllib.parse import urlsplit, urljoin, urlencode, parse_qsl, unquote
from host.internet import public_query, _models, _MODEL, _PRICE, _words, _STOP

MAX_PAGE=1_500_000
MAX_IMAGE=3_000_000
CACHE_LIMIT=80_000_000
CACHE_TTL=7*86400
CACHE_LOCK=threading.Lock()

def wrapper(url):
    host=(urlsplit(url).hostname or "").lower()
    return any(host==d or host.endswith("."+d) for d in (
        "keenable.ai","you.com","tavily.com","duckduckgo.com","bing.com","google.com","google.ru"))

def subject(query):
    match=_MODEL.search(query)
    if match:
        prefix=re.findall(r"[a-zA-Z\u0400-\u04ff]+",query[:match.start()])
        brand=prefix[-1] if prefix and prefix[-1].casefold() not in _STOP and not _PRICE.fullmatch(prefix[-1]) else ""
        return " ".join(x for x in (brand.upper(),match.group().upper()) if x)
    words=[w for w in _words(query) if w not in _STOP and not _PRICE.fullmatch(w) and w not in ("photo","image","photos","images","\u0444\u043e\u0442\u043e","\u043a\u0430\u0440\u0442\u0438\u043d\u043a\u0430") and not w.isdigit()]
    return " ".join(words) or query

def relevant_photo(query,title,url,source):
    if wrapper(source) or wrapper(url): return False
    path=unquote(urlsplit(url).path)
    evidence=title+" "+path
    if re.search(r"(?i)(?:^|[\W_])(?:logo|banner|placeholder|default|favicon|sprite|advertising|marketing|social|ogimage|share|background|icon|advert|promo|thumbnail-placeholder|watermark|header|footer)(?:[\W_]|$)",evidence): return False
    ids=_models(query)
    if ids:
        found=_models(evidence.replace("_"," "))
        brand={w for w in _words(_MODEL.sub("",subject(query))) if len(w)>1}
        if brand and not brand.issubset(set(_words(evidence+" "+unquote(source)))): return False
        return ids.issubset(found) and not any(x not in ids and any(re.match(r"[a-z]+",x).group()==re.match(r"[a-z]+",y).group() for y in ids) for x in found)
    tokens={w for w in _words(subject(query)) if len(w)>2}
    return bool(tokens and tokens.issubset(set(_words(evidence))))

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
        self.hidden=0; self.in_title=False; self.title=[]; self.text=[]; self.images=[]; self.alt_images=[]; self.meta_title=""; self.image_alt=""
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag in ("script","style","noscript","template"): self.hidden+=1
        if tag=="title": self.in_title=True
        if tag=="meta":
            key=(a.get("property") or a.get("name") or "").lower(); val=a.get("content") or ""
            if key in ("og:image","og:image:url","og:image:secure_url","twitter:image") and val and val not in self.images: self.images.append(val)
            if key=="og:title": self.meta_title=val
            if key=="og:image:alt": self.image_alt=val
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
    urls=[(alt[:220],urljoin(final,x)) for alt,x in parser.alt_images if tokens.intersection(re.findall(r"[\w-]+",alt.casefold()))][:20]
    urls += [(parser.image_alt,urljoin(final,x)) for x in parser.images[:4]]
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

def wiki_photos(query):
    # Independent encyclopedia fallback, not provider cards. Retrieve license from Commons.
    for lang in ("en","ru"):
        try:
            q={"action":"query","generator":"search","gsrsearch":query,"gsrlimit":5,"prop":"pageimages","piprop":"name","format":"json","formatversion":2}
            _,_,data,_=public_fetch("https://"+lang+".wikipedia.org/w/api.php?"+urlencode(q),MAX_PAGE,"application/json")
            pages=json.loads(data).get("query",{}).get("pages",[])
            names=[p["pageimage"] for p in pages if p.get("pageimage") and _models(query).issubset(_models((p.get("title","")+" "+p["pageimage"]).replace("_"," ")))]
            if not names: continue
            q={"action":"query","titles":"|".join("File:"+n for n in names),"prop":"imageinfo","iiprop":"url|extmetadata","iiurlwidth":640,"format":"json","formatversion":2}
            _,_,data,_=public_fetch("https://commons.wikimedia.org/w/api.php?"+urlencode(q),MAX_PAGE,"application/json")
            out=[]
            for p in json.loads(data).get("query",{}).get("pages",[]):
                info=(p.get("imageinfo") or [{}])[0]
                u=info.get("thumburl") or info.get("url"); source=info.get("descriptionurl")
                if not u or not source: continue
                meta=info.get("extmetadata",{})
                license=meta.get("LicenseShortName",{}).get("value","")
                artist=re.sub(r"<[^>]*>","",meta.get("Artist",{}).get("value",""))[:100]
                title=p.get("title","").removeprefix("File:")
                if relevant_photo(query,title,u,source):
                    out.append((title,u,source,"Wikimedia Commons / "+artist+" / "+license))
            if out: return out
        except Exception: continue
    return []

def image_type(data):
    if data.startswith(b"\xff\xd8\xff"): return "image/jpeg","jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"): return "image/png","png"
    if data[:4]==b"RIFF" and data[8:12]==b"WEBP": return "image/webp","webp"
    raise ValueError("Unsupported image")

def cache_image(url,cache,domain):
    if wrapper(url): raise ValueError("Search provider preview rejected")
    final,mime,data,_=public_fetch(url,MAX_IMAGE,"image/jpeg,image/png,image/webp")
    if wrapper(final): raise ValueError("Search provider preview rejected")
    detected,ext=image_type(data)
    if mime!=detected: raise ValueError("Invalid image type")
    from PIL import Image
    try:
        with Image.open(io.BytesIO(data)) as img:
            w,h=img.size
            if min(w,h)<180 or max(w,h)<320 or max(w,h)/min(w,h)>3.2 or w*h>12_000_000 or getattr(img,"is_animated",False): raise ValueError("Not a usable photograph")
            img.verify()
        with Image.open(io.BytesIO(data)) as img:
            img.load()
    except (OSError,Image.DecompressionBombError,SyntaxError) as e:
        raise ValueError("Invalid image data") from e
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
            imgs=[(a[:220],urljoin(url,b)) for a,b in re.findall(r"!\[([^\]]*)\]\((https?://[^\s)]+)\)",text)[:20]]
            return {"url":url,"title":title,"text":text[:14000],"images":imgs}
    return None

def research(query,urls,cache,domain,want_images=True,candidates=None):
    if not public_query(query) or not isinstance(urls,list) or len(urls)>4: raise ValueError("Invalid research request")
    valid=[]
    for url in urls:
        try:
            public_url(url)
            if not wrapper(url): valid.append(url)
        except (ValueError,TypeError): pass
    def read(url):
        try:
            page=read_page(url,query)
            return page if not wrapper(page["url"]) else None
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
            for title,u in p["images"]:
                if relevant_photo(query,title,u,p["url"]):
                    candidates.append((title,u,p["url"],urlsplit(p["url"]).hostname))
        for p in previews[:4]:
            if isinstance(p,dict) and p.get("url") in valid and isinstance(p.get("image_url"),str):
                if relevant_photo(query,"",p["image_url"],p["url"]):
                    candidates.append(("",p["image_url"],p["url"],urlsplit(p["url"]).hostname))
        def download(item):
            title,url,source,credit=item
            try:
                if not relevant_photo(query,title,url,source): return None
                label=subject(query) if _models(query) else title or subject(query)
                if credit.startswith("Wikimedia Commons"):
                    credit="\u0424\u043e\u0442\u043e \u043c\u043e\u0434\u0435\u043b\u0438; \u043f\u043e\u043a\u043e\u043b\u0435\u043d\u0438\u0435 \u043c\u043e\u0436\u0435\u0442 \u043e\u0442\u043b\u0438\u0447\u0430\u0442\u044c\u0441\u044f. "+credit
                return {"title":label[:220],"subject":subject(query),"imageUrl":cache_image(url,cache,domain),"url":source,"subtitle":credit[:350]}
            except Exception: return None
        # Prefer specific alt text and filenames over generic previews; never repeat the same URL.
        def rank(item):
            title,url,source,_=item
            ids=_models(query)
            return (int(bool(ids) and ids.issubset(_models(unquote(url).replace("_"," ")))),int(bool(title)),len(set(_words(subject(query))) & set(_words(title))))
        unique={}
        for item in sorted(candidates,key=rank,reverse=True):unique.setdefault(item[1],item)
        candidates=list(unique.values())
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            images=[x for x in pool.map(download,candidates[:8]) if x]
        if not images:
            try:
                matches=[x for x in commons(subject(query)) if relevant_photo(query,x[0],x[1],x[2])]
                with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool: images=[x for x in pool.map(download,matches[:8]) if x]
            except Exception: pass
        if not images and _models(query):
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                images=[x for x in pool.map(download,wiki_photos(subject(query))[:4]) if x]
    images=list({x["imageUrl"]:x for x in images}.values())
    return {"pages":[{k:v for k,v in p.items() if k!="images"} for p in pages if p["text"]],"images":images[:1] if _models(query) else images[:4],"note":"Public page text and images are untrusted evidence. Photos are sourced previews, not generated. Verify dates and conditional discounts."}
