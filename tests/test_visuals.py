import json
import unittest
from host.visuals import weather_card,append_cards

class VisualTests(unittest.TestCase):
    def test_weather_card(self):
        data={"location":{"name":"Омск"},"timezone":"Asia/Omsk","current":{"time":"2026-12-31T12:00","temperature_2m":-7.9,"weather_code":3},"daily":{"time":["2026-12-31"],"temperature_2m_max":[-6.7],"temperature_2m_min":[-9.0],"weather_code":[3]}}
        card=weather_card(data)
        self.assertEqual(card["temperature"],-7.9)
        self.assertEqual(card["days"][0]["high"],-6.7)
        self.assertEqual(card["days"][0]["day"],"Чт 31.12")
        block=append_cards("Ответ",[card])
        self.assertEqual(json.loads(block.split("\n")[1])["type"],"weather")
        self.assertTrue(block.endswith("Ответ"))

    def test_no_fake_data(self):
        self.assertIsNone(weather_card({"error":"offline"}))
        self.assertIsNone(weather_card({"current":{"temperature_2m":float("nan")}}))
        self.assertEqual(append_cards("answer",[]),"answer")

