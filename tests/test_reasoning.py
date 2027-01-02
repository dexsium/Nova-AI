import io
import unittest
import threading
from host.provider import Provider

class ReasoningTests(unittest.TestCase):
    def test_effort_passes_through(self):
        class MockResponse(io.BytesIO):
            def read1(self, size): return self.read(size)
        provider=Provider("http://127.0.0.1:1234/v1")
        seen=[]
        def request(endpoint,body):
            seen.append(body)
            return MockResponse(b'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n')
        provider.request=request
        for options in ({"reasoning_effort":"high"},{"temperature":0.5}):
            provider.complete([{"role":"user","content":"test"}],"model",[],threading.Event(),lambda *args:None,options)
        self.assertEqual(seen[0]["reasoning_effort"],"high")
        self.assertNotIn("reasoning_effort",seen[1])

if __name__=="__main__": unittest.main()

