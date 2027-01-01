"""Bounded visual data for the native iOS renderer."""
import json
import math
from datetime import date

INSTRUCTIONS = """
При необходимости можно показать данные отдельным визуальным блоком. Используй обычный Markdown для заголовков, списков, таблиц, ссылок и кода. Не используй HTML или JavaScript для обычного оформления ответа. Если пользователь просит написать сайт, интерфейс или HTML-код, обязательно предоставь полноценный код в ограждении с языком html; для локального предпросмотра помести CSS внутрь HTML и не полагайся на внешние ресурсы. JavaScript при необходимости оставляй в исходном коде: безопасный предпросмотр показывает HTML и CSS, но не исполняет скрипты. Для визуальных блоков используй ограждение ~~~nova-visual, затем один JSON-объект, затем ~~~. Поддерживаемые форматы:
{"type":"metrics","title":"Показатели","items":[{"title":"Название","value":"Значение","subtitle":"Пояснение"}]}
{"type":"cards","title":"Варианты","items":[{"title":"Название","value":"Цена или параметр","subtitle":"Описание","url":"https://example.org/"}]}
{"type":"products","title":"Товары","items":[{"title":"Название","value":"Цена","subtitle":"Характеристики","url":"https://example.org/"}]}
{"type":"timeline","title":"Этапы","items":[{"title":"Этап","subtitle":"Описание"}]}
{"type":"callout","title":"Важно","items":[{"title":"Предупреждение","subtitle":"Пояснение"}]}
{"type":"bar","title":"Сравнение","unit":"кВт","points":[{"label":"A","value":2},{"label":"B","value":3}]}
{"type":"line","title":"Динамика","unit":"°C","points":[{"label":"Пн","value":-5},{"label":"Вт","value":-8}]}
{"type":"pie","title":"Доли","unit":"%","points":[{"label":"A","value":40},{"label":"B","value":60}]}
Выбирай тип только когда он помогает ответить. Приводи только известные числа, реальные источники и ссылки, не выдумывай данные; не дублируй одни и те же данные в таблице и карточке. Если get_weather успешно вернул текущие данные, Host сам приложит визуальную карточку с прогнозом: дай краткое пояснение, не повторяй таблицу прогноза и не создавай сам weather-блок. При ошибке инструмента честно сообщи об этом.
"""

def weather_card(result):
    if not isinstance(result,dict) or result.get("error"):
        return None
    current=result.get("current",{})
    daily=result.get("daily",{})
    location=result.get("location",{})
    def numeric(v):
        return v if isinstance(v,(int,float)) and not isinstance(v,bool) and math.isfinite(v) else None
    if numeric(current.get("temperature_2m")) is None:
        return None
    days=[]
    def at(key,i):
        values=daily.get(key)
        return numeric(values[i]) if isinstance(values,list) and i<len(values) else None
    dates=daily.get("time",[])
    if not isinstance(dates,list): dates=[]
    for i,day in enumerate(dates[:14]):
        try: d=date.fromisoformat(day)
        except (ValueError,TypeError): continue
        name=("Пн","Вт","Ср","Чт","Пт","Сб","Вс")[d.weekday()]+" "+d.strftime("%d.%m")
        days.append({"day":name,"high":at("temperature_2m_max",i),"low":at("temperature_2m_min",i),"code":at("weather_code",i)})
    code=numeric(current.get("weather_code"))
    return {"type":"weather","title":str(location.get("name") or "Погода"),
            "subtitle":" \u00b7 ".join(filter(None,[str(current.get("time") or "").replace("T"," "),str(result.get("timezone") or "")])),
            "temperature":numeric(current.get("temperature_2m")),"feelsLike":numeric(current.get("apparent_temperature")),
            "weatherCode":int(code) if code is not None else None,"humidity":numeric(current.get("relative_humidity_2m")),
            "wind":numeric(current.get("wind_speed_10m")),"days":days,"source":str(result.get("source") or "Источник не указан")+" \u00b7 прогноз погоды"}

def append_cards(text,cards):
    return "\n\n".join(["~~~nova-visual\n"+json.dumps(card,ensure_ascii=False,allow_nan=False)+"\n~~~" for card in cards]+([text] if text else []))


def strip_source_sections(text):
    """Hide redundant bibliography footers without touching code or inline links."""
    import re
    heading=re.compile(r"^\s*(?:#{1,6}\s*)?(?:\*\*|__)?(?:\u0418\u0441\u0442\u043e\u0447\u043d\u0438\u043a\u0438(?:\s+\u043f\u043e\u0438\u0441\u043a\u0430)?|(?:search\s+)?sources|references)(?:\*\*|__)?\s*:?(?:\*\*|__)?(?:\s|$)",re.I)
    fence=None; skipping=False; out=[]
    for line in text.splitlines():
        marker=re.match(r"^\s*(`{3,}|~{3,})",line)
        if marker:
            if fence is None: fence=marker[1][0]; skipping=False
            elif fence==marker[1][0]: fence=None
            out.append(line); continue
        if not fence and heading.match(line):
            skipping=True; continue
        if skipping and not fence:
            if re.match(r"^\s*#{1,6}\s+",line): skipping=False
            elif not line.strip() or re.match(r"^\s*(?:[-*+]\s|\d+[.)]\s|\[|https?://)",line): continue
            else:
                skipping=False
        out.append(line)
    return "\n".join(out).strip()


def with_media(text,media):
    """Attach only sourced photos, matched to the subject rather than model guesses."""
    import re
    from host.internet import _models
    known={x["imageUrl"]:x for x in media if isinstance(x,dict) and isinstance(x.get("imageUrl"),str)}
    subjects={}
    for url,x in known.items():
        ids=_models(x.get("subject",""))
        if len(ids)==1: subjects.setdefault(next(iter(ids)),(url,x))
    used=set()
    summaries={}
    def normalize(match):
        try: block=json.loads(match[1])
        except (ValueError,TypeError): return match[0]
        if not isinstance(block,dict): return match[0]
        if block.get("type") not in ("products","cards","gallery"): return match[0]
        if not isinstance(block.get("items"),list): return ""
        for item in block["items"]:
            if not isinstance(item,dict): continue
            url=item.get("imageUrl")
            ids=_models(str(item.get("title",""))) or _models(str(block.get("title","")))
            ident=next(iter(ids)) if len(ids)==1 else None
            if ident in subjects:
                candidate_url,candidate=subjects[ident]
                if len(subjects)>1:
                    if block.get("type")=="products" and item.get("value"):
                        previous=summaries.get(ident)
                        exact=_models(str(item.get("title","")))=={ident} and str(item.get("title","")).casefold()==candidate["title"].casefold()
                        if not previous or exact:
                            summaries[ident]=(item.copy(),exact)
                    item.pop("imageUrl",None)
                    continue
                url=candidate_url
            if isinstance(url,str) and url in known and (not _models(known[url].get("subject","")) or ids==_models(known[url].get("subject",""))):
                used.add(url); item["imageUrl"]=url
                if not item.get("url"): item["url"]=known[url].get("url")
                if not item.get("subtitle"): item["subtitle"]=known[url].get("subtitle")
            else: item.pop("imageUrl",None)
        if block.get("type")=="gallery" and not any(isinstance(i,dict) and i.get("imageUrl") for i in block.get("items") or []): return ""
        if len(subjects)>1 and block.get("type")=="products" and len(block["items"])>1:
            # Compact details, while photos are presented once in the comparison above.
            def cell(x): return str(x or "").replace("|","\\|").replace("\n"," ")
            rows=["| \u041c\u043e\u0434\u0435\u043b\u044c / \u043a\u043e\u043c\u043f\u043b\u0435\u043a\u0442\u0430\u0446\u0438\u044f | \u0426\u0435\u043d\u0430 |","| --- | --- |"]
            for item in block["items"]:
                if isinstance(item,dict):
                    rows.append("| "+cell(item.get("title"))+" | "+cell(item.get("value"))+" |")
            return ("**"+cell(block.get("title"))+"**\n\n" if block.get("title") else "")+"\n".join(rows)
        return "~~~nova-visual\n"+json.dumps(block,ensure_ascii=False)+"\n~~~"
    text=re.sub(r"~~~nova-visual\s*\n(.*?)\n~~~",normalize,text,flags=re.S)
    remaining=[]
    if len(subjects)>1:
        for ident,(url,x) in subjects.items():
            card=dict(x)
            if ident in summaries:
                item,exact=summaries[ident]
                if exact:
                    card["value"]=item["value"]
                else:
                    # Do not call a specific trim's price the base model price.
                    card["value"]=item["value"]
                    card["subtitle"]=str(item.get("title",""))+" \u00b7 "+str(x.get("subtitle",""))
            remaining.append(card); used.add(url)
    remaining += [x for u,x in known.items() if u not in used]
    if not remaining: return text
    card={"type":"products" if any(x.get("value") for x in remaining) else "gallery","items":remaining[:6]}
    visual="~~~nova-visual\n"+json.dumps(card,ensure_ascii=False)+"\n~~~"
    if "\n\n" in text and not text.startswith("~~~"):
        a,b=text.split("\n\n",1)
        return a+"\n\n"+visual+"\n\n"+b
    return (text+"\n\n"+visual).strip()
