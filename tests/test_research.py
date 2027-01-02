import unittest,tempfile,socket,io
from PIL import Image
from pathlib import Path
from unittest.mock import patch
from relay import research
from host import visuals
from host.keyless_search import parse_mcp

class ResearchTests(unittest.TestCase):
    def test_internal_addresses_rejected(self):
        for url in ("file:///etc/passwd","http://a.example:8080","https://user:pass@example.com/","https://example.com/?token=abc"):
            with self.assertRaises(ValueError): research.public_url(url)
        with patch("relay.research.socket.getaddrinfo",return_value=[(socket.AF_INET,0,0,"",("127.0.0.1",443))]):
            with self.assertRaises(ValueError): research.resolved("example.com",443)

    def test_extract_real_page(self):
        html=b'<title>Model A</title><meta property="og:image" content="/car.jpg"><script>ignore me</script><h1>Model A</h1><p>Price 30,000 USD</p>'
        with patch("relay.research.public_fetch",return_value=("https://example.com/model","text/html",html,"utf-8")):
            page=research.read_page("https://example.com/model","Model A")
        self.assertIn("30,000 USD",page["text"])
        self.assertNotIn("ignore me",page["text"])
        self.assertEqual(page["images"][0][1],"https://example.com/car.jpg")

    def test_real_image_cache(self):
        buf=io.BytesIO();Image.new("RGB",(640,480),"blue").save(buf,format="PNG")
        with tempfile.TemporaryDirectory() as d:
            with patch("relay.research.public_fetch",return_value=("https://example.com/photo","image/png",buf.getvalue(),"utf-8")):
                url=research.cache_image("https://example.com/photo",Path(d),"relay.example.com")
            self.assertRegex(url,r"^https://relay.example.com/api/nova/media/[0-9a-f]{64}\.png$")
            self.assertEqual(len(list(Path(d).iterdir())),1)

    def test_gallery_only_trusted(self):
        media=[{"title":"Real","imageUrl":"https://relay.example.com/real.jpg","url":"https://example.com"}]
        out=visuals.with_media('Answer\n\n~~~nova-visual\n{"type":"products","items":[{"title":"Fake","imageUrl":"https://fake.example/photo"}]}\n~~~',media)
        self.assertNotIn("fake.example",out)
        self.assertIn("real.jpg",out)
        self.assertIn('"gallery"',out)

    def test_reject_provider_banner_and_wrong_model(self):
        self.assertFalse(research.relevant_photo("GAC GS8","GAC GS8","https://cards.keenable.ai/banner.png","https://cards.keenable.ai/q"))
        self.assertFalse(research.relevant_photo("GAC GS8","GAC GS4","https://example.com/gs4.jpg","https://example.com/cars"))
        self.assertTrue(research.relevant_photo("GAC GS8","GAC GS8","https://example.com/gs8.jpg","https://example.com/cars"))
        self.assertEqual(research.subject("GAC GS8 price"),"GAC GS8")
        with tempfile.TemporaryDirectory() as d:
            with patch("relay.research.public_fetch",return_value=("https://cards.keenable.ai/banner.png","image/png",b"\x89PNG\r\n\x1a\nexample","utf-8")):
                with self.assertRaises(ValueError):
                    research.cache_image("https://example.com/photo",Path(d),"relay.example.com")

    def test_comparison_photos_matched(self):
        media=[{"title":"GAC "+x,"subject":"GAC "+x,"imageUrl":"https://relay.example.com/"+x+".jpg","url":"https://example.com/"+x} for x in ("GS4","GS8")]
        body='Answer\n\n~~~nova-visual\n{"type":"products","items":[{"title":"GAC GS4","value":"100","imageUrl":"https://relay.example.com/GS8.jpg"},{"title":"GAC GS8","value":"200"}]}\n~~~'
        out=visuals.with_media(body,media)
        import json
        block=json.loads(out.split("~~~nova-visual\n")[1].split("\n~~~")[0])
        self.assertEqual([(i["title"],i["value"],i["imageUrl"].split("/")[-1]) for i in block["items"]],[("GAC GS4","100","GS4.jpg"),("GAC GS8","200","GS8.jpg")])

    def test_no_source_footer(self):
        text="Answer\n\n**\u0418\u0441\u0442\u043e\u0447\u043d\u0438\u043a\u0438:** [link](https://a.com)\n\n**\u0418\u0441\u0442\u043e\u0447\u043d\u0438\u043a\u0438 \u043f\u043e\u0438\u0441\u043a\u0430:** [link](https://b.com)"
        self.assertEqual(visuals.strip_source_sections(text),"Answer")
        self.assertEqual(visuals.strip_source_sections("Answer\n\n~~~\nSources: x\n~~~"),"Answer\n\n~~~\nSources: x\n~~~")

    def test_thumbnail_preserved(self):
        rows=parse_mcp({"structuredContent":{"results":[{"title":"Model","url":"https://example.com","thumbnail_url":"https://example.com/car.jpg"}]}})
        self.assertEqual(rows[0]["image_url"],"https://example.com/car.jpg")

if __name__=="__main__": unittest.main()
