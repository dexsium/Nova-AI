import json
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch
from host import internet
from host.runtime import Runtime
from host.store import Store

class InternetTests(unittest.TestCase):
    def test_weather(self):
        geocode={"results":[{"name":"Омск","country":"Россия","latitude":55.0,"longitude":73.4}]}
        forecast={"timezone":"Asia/Omsk","current":{"time":"2026-12-31T12:00","temperature_2m":-12},"daily":{"time":["2026-12-31"],"temperature_2m_max":[-10]}}
        with patch("host.internet._json",side_effect=[geocode,forecast]) as request:
            result=internet.call("get_weather",{"city":"Омск"},threading.Event())
        self.assertEqual(result["location"]["name"],"Омск")
        self.assertEqual(result["current"]["temperature_2m"],-12)
        self.assertEqual(request.call_args_list[1].args[1]["timezone"],"auto")

    def test_search(self):
        html='<a class="result__a" href="https://example.org/news">Public topic title</a><a class="result__snippet">Test <b>snippet</b></a>'
        with patch("host.internet._fetch",return_value=html):
            result=internet.call("web_search",{"query":"public topic"},threading.Event())
        self.assertEqual(result["results"][0],{"url":"https://example.org/news","title":"Public topic title","snippet":"Test snippet","engine":"DuckDuckGo"})
        with patch("host.internet._fetch",return_value="<html>blocked</html>"):
            with self.assertRaises(RuntimeError): internet.search("topic")

    def test_news_fallback_dated(self):
        rss='<rss><channel><item><title>Новости науки</title><link>https://news.google.com/rss/articles/example</link><description>Summary</description><source>Example news</source><pubDate>Thu, 31 Dec 2026 10:00:00 GMT</pubDate></item></channel></rss>'
        def fetch(base,params,*args,**kwargs):
            if "news.google.com" in base:
                self.assertIn("when:1d",params["q"])
                return rss
            raise RuntimeError("offline")
        with patch.dict("os.environ",{},clear=True),patch("host.internet._fetch",side_effect=fetch):
            result=internet.search("Новости науки на сегодня")
        self.assertEqual(result["source"],"Google News")
        self.assertEqual(result["results"][0]["published_at"],"2026-12-31T10:00:00+00:00")
        self.assertEqual(result["results"][0]["publisher"],"Example news")
        self.assertEqual(internet.news_request("Новости науки на сегодня"),(True,"Новости науки на сегодня"))
        self.assertEqual(internet.news_request("Новости пароль секрет"),(True,None))
        self.assertEqual(internet.news_request("Свежие новости науки"),(True,"Свежие новости науки"))
        self.assertEqual(internet.news_request("Привет"),(False,None))
        self.assertEqual(internet.news_request("Новости моего проекта"),(False,None))

    def test_gdelt_index_time_not_publication(self):
        data={"articles":[{"url":"https://example.org/article","title":"Headline","domain":"example.org","seendate":"20261231T100000Z"}]}
        with patch("host.internet._fetch",return_value=json.dumps(data)):
            rows=internet._gdelt_news("science news today")
        self.assertEqual(rows[0]["indexed_at"],"2026-12-31T10:00:00+00:00")
        self.assertNotIn("published_at",rows[0])

    def test_selected_web_plugin_requires_real_search(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                if messages[-1]["role"]=="tool":
                    return {"role":"assistant","content":"Search result"}, "stop", {}
                self.assert_hint=messages[0]["content"]
                return {"role":"assistant","content":None,"tool_calls":[{"id":"search","type":"function","function":{"name":"web_search","arguments":json.dumps({"query":"public topic"})}}]}, "tool_calls", {}
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"plugin","mode":"chat","model":"fixture","prompt":"Public topic","options":{"plugin":"web_search"}})
            with patch("host.internet.call",return_value={"results":[{"url":"https://example.org/a","title":"A"}]}) as call:
                status,answer=runtime.run(job,threading.Event())
            self.assertEqual(status,"completed")
            self.assertNotIn("https://example.org/a",answer)
            call.assert_called_once_with("web_search",{"query":"public topic"},unittest.mock.ANY)

    def test_selected_plugin_disabled(self):
        class Fake:
            def complete(self,*args): raise AssertionError("Disabled plugin must not call model")
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{"internet_enabled":False},Fake())
            job,_=store.create_job({"request_id":"plugin-off","mode":"chat","model":"fixture","prompt":"Public topic","options":{"plugin":"web_search"}})
            self.assertIn("отключены",runtime.run(job,threading.Event())[1])

    def test_auto_news_before_model(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                assert messages[-1]["role"]=="tool"
                return {"role":"assistant","content":"News"}, "stop", {}
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"news","mode":"chat","model":"fixture","prompt":"Новости науки на сегодня"})
            with patch("host.internet.call",return_value={"source":"Google News","results":[{"url":"https://example.org/news","title":"A"}]}) as call:
                self.assertEqual(runtime.run(job,threading.Event())[0],"completed")
            call.assert_called_once_with("web_search",{"query":"Новости науки на сегодня"},unittest.mock.ANY)

    def test_weather_fallback_and_source(self):
        fixture={"current_condition":[{"temp_C":"-8","FeelsLikeC":"-12","humidity":"93","windspeedKmph":"6","weatherCode":"122"}],
                 "nearest_area":[{"areaName":[{"value":"Omsk"}]}],
                 "weather":[{"date":"2026-12-31","maxtempC":"-6","mintempC":"-9","hourly":[{"weatherCode":"122"}]}]}
        with patch("host.internet._json",side_effect=[RuntimeError("DNS resolution failed"),fixture]):
            result=internet.weather("Omsk")
        self.assertEqual(result["source"],"wttr.in")
        self.assertEqual(result["current"]["temperature_2m"],-8)
        self.assertEqual(result["daily"]["weather_code"],[3])
        from host.visuals import weather_card
        self.assertIn("wttr.in",weather_card(result)["source"])

    def test_search_fallback(self):
        rss='<rss><channel><item><title>Public topic news</title><link>https://example.org/</link><description>Summary</description></item></channel></rss>'
        def fetch(base,*args,**kwargs):
            if "duckduckgo" in base: raise RuntimeError("HTTP 429")
            return rss
        with patch("host.internet._fetch",side_effect=fetch):
            result=internet.search("public topic")
        self.assertEqual(result["source"],"Bing")
        self.assertEqual(result["results"][0]["title"],"Public topic news")

    def test_search_combines_sources_and_dedupes(self):
        item={"url":"https://example.org/a","title":"Public topic A","snippet":"one"}
        other={"url":"https://example.org/b","title":"Public topic B","snippet":"two"}
        with patch("host.internet._duckduckgo",return_value=[item]), patch("host.internet._bing",return_value=[item,other]):
            result=internet.search("public topic")
        self.assertEqual(result["sources"],["DuckDuckGo","Bing"])
        self.assertEqual(len(result["results"]),2)
        self.assertEqual(result["results"][1]["engine"],"Bing")

    def test_price_comparison_rejects_unrelated_results_and_covers_each_model(self):
        def news(query):
            model="GS4" if "GS4" in query else "GS8"
            return [{"url":"https://example.org/"+model,"title":"GAC "+model+" цена в России","snippet":"Стоимость автомобиля","published_at":"2026-12-30T12:00:00+00:00"}]
        irrelevant={"url":"https://example.org/youtube","title":"YouTube - Wikipedia","snippet":"Video platform"}
        with patch.dict("os.environ",{},clear=True),patch("host.internet._duckduckgo",return_value=[irrelevant]),patch("host.internet._bing",return_value=[]),patch("host.internet._google_news",side_effect=news) as fallback,patch("host.internet._tavily",return_value=[]):
            value=internet.search("GAC GS4/GS8 цена в России")
        self.assertEqual(value["sources"],["Google News"])
        self.assertEqual([x["url"] for x in value["results"]],["https://example.org/GS4","https://example.org/GS8"])
        self.assertTrue(all(x["has_relevant_results"] for x in value["coverage"]))
        self.assertEqual(fallback.call_count,2)
        self.assertEqual(internet.price_request("Сколько стоит автомобиль gac gs4/gs8"),(True,"автомобиль gac gs4/gs8 цена"))
        self.assertEqual(internet.price_request("Сколько стоит мой GAC GS4"),(False,None))

    def test_general_search_falls_back_to_tavily(self):
        item={"title":"Python pathlib documentation","url":"https://docs.python.org/3/library/pathlib.html","snippet":"Python pathlib module"}
        with patch.dict("os.environ",{},clear=True),patch("host.internet._duckduckgo",return_value=[]),patch("host.internet._bing",return_value=[]),patch("host.internet._tavily",return_value=[item]) as backup:
            result=internet.search("Python pathlib documentation")
        self.assertEqual(result["sources"],["Tavily"])
        backup.assert_called_once_with("Python pathlib documentation")

    def test_tavily_keyless_request(self):
        fixture={"results":[{"title":"Python pathlib","url":"https://docs.python.org/3/library/pathlib.html","content":"Python module"}]}
        with patch.dict("os.environ",{},clear=True),patch("host.internet._tavily_blocked_until",0),patch("host.internet._fetch",return_value=json.dumps(fixture)) as fetch:
            rows=internet._tavily("Python pathlib")
        self.assertEqual(rows[0]["snippet"],"Python module")
        self.assertEqual(fetch.call_args.kwargs["headers"]["X-Tavily-Access-Mode"],"keyless")
        self.assertFalse(fetch.call_args.kwargs["payload"]["include_answer"])

    def test_searxng_requires_controlled_url(self):
        with patch.dict("os.environ",{"NOVA_SEARXNG_URL":"http://example.org"},clear=True),patch("host.internet._fetch") as fetch:
            with self.assertRaises(ValueError): internet._searxng("Python pathlib")
        fetch.assert_not_called()

    def test_price_rejects_wrong_model_and_non_price_pages(self):
        q="GAC GS4 цена в России"
        self.assertIsNone(internet._relevance(q,{"title":"GAC GS8 цена в России","snippet":""}))
        self.assertIsNone(internet._relevance(q,{"title":"GAC GS4 обзор дизайна","snippet":""}))
        self.assertIsNone(internet._relevance(q,{"title":"GAC GS4 в Китае: цена от 1 млн рублей","snippet":""}))
        self.assertIsNotNone(internet._relevance(q,{"title":"GAC GS4: цена и комплектации","snippet":""}))

    def test_search_runs_engines_concurrently(self):
        barrier=threading.Barrier(2)
        def provider(query):
            barrier.wait(timeout=2)
            return [{"url":"https://example.org/a","title":"Public topic A"}]
        with patch.dict("os.environ",{},clear=True), patch("host.internet._duckduckgo",side_effect=provider), patch("host.internet._bing",side_effect=provider):
            self.assertEqual(internet.search("public topic")["sources"],["DuckDuckGo"]) # Duplicate URLs cite the first actual result.

    def test_first_visible_chunk_is_persisted_immediately(self):
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            job,_=store.create_job({"request_id":"stream","mode":"chat","model":"fixture","prompt":"Hi"})
            class Fake:
                def complete(self,messages,model,tools,cancel,emit,opts):
                    emit("reasoning_content",{"text":"thinking"})
                    emit("content",{"text":"Hi"})
                    assert any(e["kind"]=="content" for e in store.events(job["id"]))
                    return {"role":"assistant","content":"Hi"}, "stop", {}
            runtime=Runtime(store,{},Fake())
            self.assertEqual(runtime.run(job,threading.Event()),("completed","Hi"))

    def test_met_weather_third_provider(self):
        data={"properties":{"timeseries":[{"time":"2026-12-31T12:00:00Z","data":{"instant":{"details":{"air_temperature":-9,"wind_speed":2,"relative_humidity":80}},"next_1_hours":{"summary":{"symbol_code":"cloudy"}}}}]}}
        with patch("host.internet._open_meteo",side_effect=RuntimeError("offline")), patch("host.internet._wttr_weather",side_effect=RuntimeError("offline")), patch("host.internet._public_coordinates",return_value={"name":"Omsk","latitude":55,"longitude":73.4}), patch("host.internet._json",return_value=data):
            result=internet.weather("Omsk")
        self.assertEqual(result["source"],"MET Norway")
        self.assertEqual(result["current"]["temperature_2m"],-9)
        self.assertEqual(result["current"]["wind_speed_10m"],7.2)
        self.assertEqual(result["current"]["weather_code"],3)

    def test_accuweather_primary_stops_after_success(self):
        fixture={"source":"AccuWeather","current":{"temperature_2m":-4},"daily":{}}
        with patch.dict("os.environ",{"NOVA_ACCUWEATHER_KEY":"fixture"}), patch("host.internet._accuweather",return_value=fixture), patch("host.internet._open_meteo") as fallback:
            result=internet.weather("Omsk")
        self.assertEqual(result["source"],"AccuWeather")
        fallback.assert_not_called()

    def test_weather_falls_back_to_public_search(self):
        with patch("host.internet.weather",side_effect=RuntimeError("offline")), patch("host.internet.search",return_value={"source":"Bing","results":[{"title":"Forecast","url":"https://example.org"}]}) as search:
            result=internet.call("get_weather",{"city":"Omsk"},threading.Event())
        self.assertIn("error",result)
        self.assertEqual(result["search_fallback"]["source"],"Bing")
        search.assert_called_once_with("погода Omsk сегодня прогноз")

    def test_explicit_search_before_model(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                assert messages[-1]["role"]=="tool"
                assert json.loads(messages[-1]["content"])["result"]["source"]=="Bing"
                return {"role":"assistant","content":"Found data"}, "stop", {}
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"explicit","mode":"chat","model":"fixture","prompt":"Посмотри в интернете цены RTX 3080"})
            result={"source":"Bing","results":[{"url":"https://example.org/a","title":"A"}]}
            with patch("host.internet.call",return_value=result) as call:
                status,answer=runtime.run(job,threading.Event())
            self.assertEqual(status,"completed")
            self.assertNotIn("https://example.org/a",answer)
            self.assertEqual(call.call_args.args[1],{"query":"цены RTX 3080"})
        self.assertEqual(internet.explicit_search("Поищи в интернете пароль test"),(True,None))
        self.assertEqual(internet.explicit_search("Найди цены RTX 3080 в интернете"),(True,"цены RTX 3080"))
        self.assertEqual(internet.explicit_search("Найди мой файл в интернете"),(True,None))
        self.assertEqual(internet.explicit_search("Привет"),(False,None))

    def test_invalid_args_and_cancel(self):
        with self.assertRaises(ValueError): internet.call("web_search",{"query":"x","url":"http://localhost"},threading.Event())
        cancel=threading.Event();cancel.set()
        with self.assertRaises(InterruptedError): internet.call("get_weather",{"city":"Омск"},cancel)

    def test_image_creation_does_not_search(self):
        for prompt in ("Сгенерируй изображение дома деревянного в лесу", "Создай картинку", "Нарисуй дом", "Можешь сгенерировать фото леса?"):
            self.assertTrue(internet.image_creation_request(prompt),prompt)
        for prompt in ("Найди фото дома в лесу", "Напиши промпт для генерации изображения", "Создай код", "Нарисуй график температуры"):
            self.assertFalse(internet.image_creation_request(prompt),prompt)
        class Fake:
            def complete(self,*args): raise AssertionError("Must not call text model for unavailable image generation")
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"image","mode":"chat","model":"fixture","prompt":"Сгенерируй изображение дома деревянного в лесу"})
            with patch("host.internet.call") as call:
                status,answer=runtime.run(job,threading.Event())
            self.assertEqual(status,"completed")
            self.assertIn("не подключена",answer)
            call.assert_not_called()

    def test_unrelated_cjk_search_result(self):
        item={"url":"https://example.org/a","title":"完全不相关的中文文章","snippet":"完全不相关的中文内容"}
        other={"url":"https://example.org/b","title":"Деревянные дома","snippet":"Деревянный дом в лесу"}
        with patch.dict("os.environ",{},clear=True),patch("host.internet._duckduckgo",return_value=[other]),patch("host.internet._bing",return_value=[item]):
            result=internet.search("Деревянный дом в лесу")
            self.assertEqual([x["url"] for x in result["results"]],[other["url"]])
            self.assertTrue(internet._language_relevant("Переведи китайские иероглифы",item))
        with patch("host.internet._fetch",return_value="<rss><channel/></rss>") as fetch:
            internet._bing("Деревянный дом")
            self.assertEqual(fetch.call_args.args[1]["setlang"],"ru")

    def test_fast_weather_parser(self):
        for prompt in ("Погода в Омске", "какая погода в омске сегодня?", "Погода Омск", "Погода в Омске на неделю", "Погода сегодня в Омске"):
            self.assertEqual(internet.simple_weather_request(prompt)["city"],"Омск")
        self.assertTrue(internet.simple_weather_request("Прогноз погоды в Омске на 7 дней")["week"])
        self.assertEqual(internet.simple_weather_request("Погода: New York")["city"],"New York")
        for prompt in ("Погода", "Погода в моем городе", "Погода в Омске и как одеться", "Погода завтра", "Погода в Омске завтра", "Погода пароль", "Погода в Омске или Москве"):
            self.assertIsNone(internet.simple_weather_request(prompt),prompt)

    def test_direct_weather_skips_model(self):
        class Fake:
            def complete(self,*args): raise AssertionError("Weather must not invoke model")
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"direct","mode":"chat","model":"fixture","prompt":"Погода в Омске на неделю"})
            value={"source":"Open-Meteo","location":{"name":"Омск"},"current":{"temperature_2m":-8},"daily":{"time":["2026-12-31"]}}
            with patch("host.internet.call",return_value=value) as call:
                status,answer=runtime.run(job,threading.Event())
            self.assertEqual(status,"completed")
            self.assertIn("~~~nova-visual",answer)
            self.assertIn("Open-Meteo",answer)
            self.assertIn("1 из 7",answer)
            call.assert_called_once_with("get_weather",{"city":"Омск"},unittest.mock.ANY)

    def test_explicit_reasoning_preserves_model_path(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                assert messages[-1]["role"]=="user"
                assert opts["reasoning_effort"]=="high"
                return {"role":"assistant","content":"Model answer"}, "stop", {}
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"manual","mode":"chat","model":"fixture","prompt":"Погода в Омске","options":{"reasoning_effort":"high"}})
            with patch("host.internet.call") as call:
                self.assertEqual(runtime.run(job,threading.Event()),("completed","Model answer"))
            call.assert_not_called()

    def test_weather_failure_still_uses_model_once(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                self.calls+=1
                assert messages[-1]["role"]=="tool"
                return {"role":"assistant","content":"Weather unavailable"}, "stop", {}
            calls=0
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            model=Fake()
            runtime=Runtime(store,{},model)
            job,_=store.create_job({"request_id":"fallback","mode":"chat","model":"fixture","prompt":"Погода в Омске"})
            with patch("host.internet.call",side_effect=RuntimeError("offline")) as call:
                self.assertEqual(runtime.run(job,threading.Event()),("completed","Weather unavailable"))
            self.assertEqual(model.calls,1)
            call.assert_called_once()

    def test_chat_tool_roundtrip(self):
        class Fake:
            def complete(self,messages,model,tools,cancel,emit,opts):
                assert {x["function"]["name"] for x in tools}==internet.NAMES
                if messages[-1]["role"]=="tool":
                    assert json.loads(messages[-1]["content"])["result"]["source"]=="Open-Meteo"
                    return {"role":"assistant","content":"Weather result"}, "stop", {}
                return {"role":"assistant","content":None,"tool_calls":[{"id":"weather","type":"function","function":{"name":"get_weather","arguments":json.dumps({"city":"Омск"})}}]}, "tool_calls", {}
        with tempfile.TemporaryDirectory() as d:
            store=Store(Path(d)/"db.sqlite")
            runtime=Runtime(store,{},Fake())
            job,_=store.create_job({"request_id":"r","mode":"chat","model":"fixture","prompt":"Погода в Омске и как одеться?"})
            with patch("host.internet.call",return_value={"source":"Open-Meteo"}) as call:
                self.assertEqual(runtime.run(job,threading.Event()),("completed","Weather result"))
            self.assertEqual(call.call_args.args[0],"get_weather")

if __name__=="__main__": unittest.main()
