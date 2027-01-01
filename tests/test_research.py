import unittest,tempfile,socket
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
        with tempfile.TemporaryDirectory() as d:
            with patch("relay.research.public_fetch",return_value=("https://example.com/photo","image/png",b"\x89PNG\r\n\x1a\nexample","utf-8")):
                url=research.cache_image("https://example.com/photo",Path(d),"relay.example.com")
            self.assertRegex(url,r"^https://relay.example.com/api/nova/media/[0-9a-f]{64}\.png$")
            self.assertEqual(len(list(Path(d).iterdir())),1)

    def test_gallery_only_trusted(self):
        media=[{"title":"Real","imageUrl":"https://relay.example.com/real.jpg","url":"https://example.com"}]
        out=visuals.with_media('Answer\n\n~~~nova-visual\n{"type":"products","items":[{"title":"Fake","imageUrl":"https://fake.example/photo"}]}\n~~~',media)
        self.assertNotIn("fake.example",out)
        self.assertIn("real.jpg",out)
        self.assertIn('"gallery"',out)

    def test_thumbnail_preserved(self):
        rows=parse_mcp({"structuredContent":{"results":[{"title":"Model","url":"https://example.com","thumbnail_url":"https://example.com/car.jpg"}]}})
        self.assertEqual(rows[0]["image_url"],"https://example.com/car.jpg")

if __name__=="__main__": unittest.main()
