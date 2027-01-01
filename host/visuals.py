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
            "subtitle":" · ".join(filter(None,[str(current.get("time") or "").replace("T"," "),str(result.get("timezone") or "")])),
            "temperature":numeric(current.get("temperature_2m")),"feelsLike":numeric(current.get("apparent_temperature")),
            "weatherCode":int(code) if code is not None else None,"humidity":numeric(current.get("relative_humidity_2m")),
            "wind":numeric(current.get("wind_speed_10m")),"days":days,"source":str(result.get("source") or "Источник не указан")+" · прогноз погоды"}

def append_cards(text,cards):
    return "\n\n".join(["~~~nova-visual\n"+json.dumps(card,ensure_ascii=False,allow_nan=False)+"\n~~~" for card in cards]+([text] if text else []))


def with_media(text,media):
    """Only attach image URLs returned by trusted search, not model inventions."""
    import re
    known={x["imageUrl"]:x for x in media if isinstance(x,dict) and isinstance(x.get("imageUrl"),str)}
    used=set()
    def normalize(match):
        try: block=json.loads(match[1])
        except (ValueError,TypeError): return match[0]
        if not isinstance(block,dict): return match[0]
        if block.get("type") not in ("products","cards","gallery"): return match[0]
        if not isinstance(block.get("items"),list): return ""
        for item in block["items"]:
            if not isinstance(item,dict): continue
            url=item.get("imageUrl")
            if isinstance(url,str) and url in known:
                used.add(url); item["url"]=known[url].get("url")
                if not item.get("subtitle"): item["subtitle"]=known[url].get("subtitle")
            else: item.pop("imageUrl",None)
        if block.get("type")=="gallery" and not any(isinstance(i,dict) and i.get("imageUrl") for i in block.get("items") or []): return ""
        return "~~~nova-visual\n"+json.dumps(block,ensure_ascii=False)+"\n~~~"
    text=re.sub(r"~~~nova-visual\s*\n(.*?)\n~~~",normalize,text,flags=re.S)
    remaining=[x for u,x in known.items() if u not in used]
    if not remaining: return text
    card={"type":"gallery","items":remaining[:6]}
    visual="~~~nova-visual\n"+json.dumps(card,ensure_ascii=False)+"\n~~~"
    # Place photos immediately after an introductory paragraph, not above the answer.
    if "\n\n" in text and not text.startswith("~~~"):
        a,b=text.split("\n\n",1)
        return a+"\n\n"+visual+"\n\n"+b
    return (text+"\n\n"+visual).strip()
