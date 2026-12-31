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
        html='<a class="result__a" href="https://example.org/news">Test title</a><a class="result__snippet">Test <b>snippet</b></a>'
        with patch("host.internet._fetch",return_value=html):
            result=internet.call("web_search",{"query":"public news"},threading.Event())
        self.assertEqual(result["results"][0],{"url":"https://example.org/news","title":"Test title","snippet":"Test snippet"})
        with patch("host.internet._fetch",return_value="<html>blocked</html>"):
            with self.assertRaises(RuntimeError): internet.search("news")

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
        rss='<rss><channel><item><title>News</title><link>https://example.org/</link><description>Summary</description></item></channel></rss>'
        with patch("host.internet._fetch",side_effect=[RuntimeError("HTTP 429"),rss]):
            result=internet.search("public news")
        self.assertEqual(result["source"],"Bing")
        self.assertEqual(result["results"][0]["title"],"News")

    def test_invalid_args_and_cancel(self):
        with self.assertRaises(ValueError): internet.call("web_search",{"query":"x","url":"http://localhost"},threading.Event())
        cancel=threading.Event();cancel.set()
        with self.assertRaises(InterruptedError): internet.call("get_weather",{"city":"Омск"},cancel)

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
            job,_=store.create_job({"request_id":"r","mode":"chat","model":"fixture","prompt":"Погода в Омске"})
            with patch("host.internet.call",return_value={"source":"Open-Meteo"}) as call:
                self.assertEqual(runtime.run(job,threading.Event()),("completed","Weather result"))
            self.assertEqual(call.call_args.args[0],"get_weather")

if __name__=="__main__": unittest.main()
