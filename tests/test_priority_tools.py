import unittest, tempfile, threading, uuid, io
from pathlib import Path
from unittest.mock import patch
from PIL import Image
from host import python_tool, deep_research
from host.memory import Memory
from host.store import Store
from relay.memory_vault import Vault
from relay import research

class PriorityToolsTests(unittest.TestCase):
    def test_python_calculation(self):
        value=python_tool.execute({'code':'import statistics\na=[x*x for x in range(5)]\nprint(statistics.mean(a))\nsum(a)'},threading.Event())
        self.assertEqual(value,{'output':'6','result':30})
    def test_python_rejects_access_and_resource_abuse(self):
        for code in ('import os','open("secret")','(1).__class__','__import__("socket")','a=[0]*2000\na=[a]*2000','2**1000','while True: pass'):
            with self.subTest(code=code):self.assertIn('error',python_tool.execute({'code':code},threading.Event()))
        cancel=threading.Event();cancel.set()
        with self.assertRaises(InterruptedError):python_tool.execute({'code':'1+2'},cancel)
    def test_memory_lifecycle_and_isolation(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);store=Store(root/'host.sqlite');vault=Vault(root/'vault.sqlite');host=str(uuid.uuid4())
            a=store.pair(store.invite(),'A')['device_id'];b=store.pair(store.invite(),'B')['device_id'];memory=Memory(store,host)
            with patch('host.memory.search_client.configured',return_value=({'url':'fake'},host)),patch('host.memory.search_client.post',side_effect=lambda settings,h,route,payload,timeout:vault.call(h,payload)):
                self.assertEqual(memory.request(a,'get'),{'enabled':False,'entries':[]})
                self.assertIsNone(memory.context(a))
                with self.assertRaises(PermissionError):memory.save(a,{'fact':'I like tea'},'remember I like tea')
                memory.request(a,'enable',enabled=True)
                with self.assertRaises(ValueError):memory.save(a,{'fact':'I like tea'},'I like tea')
                with self.assertRaises(ValueError):memory.save(a,{'fact':'password abc'},'remember password abc')
                self.assertTrue(memory.save(a,{'fact':'I like tea'},'remember I like tea')['saved'])
                self.assertFalse(memory.save(a,{'fact':'I like tea'},'remember I like tea')['saved'])
                rows=memory.context(a);self.assertEqual(rows[0]['fact'],'I like tea')
                self.assertNotIn(b'I like tea',(root/'vault.sqlite').read_bytes())
                self.assertEqual(memory.request(b,'get')['entries'],[])
                memory.request(a,'enable',enabled=False);self.assertIsNone(memory.context(a))
                self.assertEqual(len(memory.request(a,'get')['entries']),1)
                memory.request(a,'delete',id=rows[0]['id']);self.assertEqual(memory.request(a,'get')['entries'],[])
                memory.request(a,'enable',enabled=True);memory.save(a,{'fact':'I like tea'},'remember I like tea')
                self.assertEqual(memory.request(a,'clear')['entries'],[])
    def test_research_reads_and_marks_gaps(self):
        rows={'first topic':[{'url':'https://one.example/a','title':'A','snippet':'A snippet'},{'url':'https://two.example/b','title':'B'}], 'second topic':[{'url':'https://one.example/a?utm_source=x','title':'A'},{'url':'https://three.example/c','title':'C'}]}
        def extract(query,urls,images):
            return {'pages':[] if 'two.' in urls[0] else [{'url':urls[0],'title':'Evidence','text':'Read evidence. '*20}]}
        phases=[]
        with patch('host.internet.search',side_effect=lambda q:{'results':rows[q]}),patch('relay.search_client.research',side_effect=extract):
            value=deep_research.research({'queries':list(rows)},threading.Event(),lambda p,i:phases.append(p))
        self.assertEqual(phases,['search','read','compare']);self.assertEqual(len(value['pages']),2);self.assertEqual(len(value['unread']),1);self.assertEqual(value['independent_domains'],2)
        with patch('host.internet.search',return_value={'results':[]}):
            self.assertIn('error',deep_research.research({'queries':list(rows)},threading.Event()))
    def test_image_shape_and_brand(self):
        self.assertFalse(research.relevant_photo('GAC GS8','Other GS8','https://example.com/gs8.jpg','https://example.com/model'))
        self.assertFalse(research.relevant_photo('GAC GS8','GAC GS8 banner','https://example.com/gs8.jpg','https://example.com/model'))
        self.assertFalse(research.relevant_photo('GAC GS8','GAC GS8','https://example.com/gs4.jpg','https://example.com/model'))
        for size in ((32,32),(1600,200)):
            buf=io.BytesIO();Image.new('RGB',size).save(buf,format='PNG')
            with tempfile.TemporaryDirectory() as d,patch('relay.research.public_fetch',return_value=('https://example.com/gs8.png','image/png',buf.getvalue(),'utf-8')):
                with self.assertRaises(ValueError):research.cache_image('https://example.com/gs8.png',Path(d),'relay.example.com')
        with tempfile.TemporaryDirectory() as d,patch('relay.research.public_fetch',return_value=('https://example.com/gs8.png','image/png',b'\x89PNG\r\n\x1a\ninvalid','utf-8')):
            with self.assertRaises(ValueError):research.cache_image('https://example.com/gs8.png',Path(d),'relay.example.com')

if __name__=='__main__':unittest.main()
