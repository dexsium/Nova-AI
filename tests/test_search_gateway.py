import tempfile, unittest, time
from pathlib import Path
from unittest.mock import patch
from relay.admin import State
from host.keyless_search import parse_mcp
from relay import search_client

class GatewayTests(unittest.TestCase):
    def test_mcp_results_json_and_markdown(self):
        for result in ({"structuredContent":{"results":[{"title":"Python pathlib","url":"https://docs.python.org/pathlib","snippets":["Paths"]}]}},
                       {"content":[{"type":"text","text":"[Python pathlib](https://docs.python.org/pathlib) Paths"}]}):
            self.assertEqual(parse_mcp(result)[0]["url"],"https://docs.python.org/pathlib")
    def test_keenable_text_blocks(self):
        value={"content":[{"type":"text","text":"Title: GAC GS4 official\nURL: https://gac.ru/models/gs4\nAcquired: 2026-12-31\nSnippets:\nprice 100\n---\nTitle: Another\nURL: https://example.com/\nSnippets:\nOther"}]}
        rows=parse_mcp(value)
        self.assertEqual(len(rows),2)
        self.assertEqual(rows[0]["indexed_at"],"2026-12-31")
        self.assertEqual(rows[0]["snippet"],"price 100")
    def test_settings_and_fallback(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"settings.json"; state=State(p,{"host":"secret"})
            state.configure(["You.com","Tavily"])
            result=[{"title":"Python pathlib","url":"https://docs.python.org/pathlib","snippet":"Python pathlib documentation"}]
            with patch.dict("relay.admin.FUNCTIONS",{"You.com":lambda q:[],"Tavily":lambda q:result}):
                self.assertEqual(state.search("Python pathlib")[0]["engine"],"Tavily")
            self.assertFalse(State(p,{}).enabled["Keenable"])
            self.assertTrue(state.authorized("host","Bearer secret"))
            self.assertFalse(state.authorized("host","Bearer wrong"))
    def test_device_names_escaped_and_secret_not_rendered(self):
        with tempfile.TemporaryDirectory() as d:
            s=State(Path(d)/"s.json",{"host":"test-secret"})
            s.heartbeat("host",{"devices":[{"id":"device","name":"<script>alert(1)</script>","last_seen":time.time(),"hash":"private-hash"}]})
            page=s.dashboard()
            self.assertIn("&lt;script&gt;",page)
            self.assertNotIn("private-hash",page)
            self.assertNotIn("test-secret",page)
            self.assertIn("Активен",page)
            self.assertNotIn("<table",page)
            self.assertIn("ID "+ "устройства",page)
    def test_gateway_credentials_not_in_url(self):
        with patch("urllib.request.build_opener") as opener:
            context=opener.return_value.open.return_value.__enter__.return_value
            context.read.return_value=b'{"results":[]}'
            search_client.post({"url":"wss://relay.example.com/v2/ws","secret":"a"*32},"host","search",{"query":"public"})
            req=opener.return_value.open.call_args.args[0]
            self.assertEqual(req.full_url,"https://relay.example.com/api/nova/search")
            self.assertEqual(req.get_header("Authorization"),"Bearer "+"a"*32)

if __name__=="__main__": unittest.main()
