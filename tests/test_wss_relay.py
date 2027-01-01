import asyncio, base64, json, tempfile, threading, time, unittest, uuid, ssl
from unittest.mock import patch
from pathlib import Path
from cryptography.exceptions import InvalidTag
from websockets.asyncio.server import serve
from websockets.asyncio.client import connect
from host.store import Store
from host.runtime import Runtime
from host.server import Server
from relay.wss_crypto import request, digest, unseal, seal
from relay.wss_host import HostBridge, WSSHost, make_invite
from relay.wss_server import Broker

class RelayTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.store=Store(Path(self.tmp.name)/"db.sqlite"); self.host=str(uuid.uuid4())
        rt=Runtime(self.store,{"host_id":self.host,"provider_url":"http://127.0.0.1:1/v1","projects":{}})
        self.server=Server(("127.0.0.1",0),rt)
        self.addCleanup(self.server.server_close); self.addCleanup(self.server.shutdown)
        threading.Thread(target=self.server.serve_forever,daemon=True).start()
        self.bridge=HostBridge(self.store,self.host,"127.0.0.1",self.server.server_port)
        self.invite,self.link=make_invite(self.store,self.host,"wss://relay.example.test/v2/ws")

    def decode(self, packet,token):
        result=unseal(packet,digest(token),"response")
        return result["status"],json.loads(base64.b64decode(result["data"]))

    def pair_packet(self):
        return request(self.host,self.invite["credential_id"],"pair",self.invite["invitation"],"/v1/pair",{"name":"iPhone"})

    def test_link_pair_ping_replay_and_revoke(self):
        encoded=self.link.split("#",1)[1]; decoded=json.loads(base64.urlsafe_b64decode(encoded+"="*((-len(encoded))%4)))
        self.assertEqual(decoded,self.invite)
        p=self.pair_packet(); self.assertNotIn(self.invite["invitation"],json.dumps(p))
        reply=self.bridge.handle(p); status,pair=self.decode(reply,self.invite["invitation"])
        self.assertEqual(status,200); self.assertEqual(pair["host_id"],self.host)
        self.assertIsNone(self.bridge.handle(p))
        p=request(self.host,pair["device_id"],"device",pair["token"],"/v1/ping")
        self.assertEqual(self.decode(self.bridge.handle(p),pair["token"]),(200,{"host_id":self.host}))
        self.assertEqual(self.decode(self.bridge.handle(p),pair["token"])[0],400)
        self.store.execute("UPDATE devices SET revoked=1 WHERE id=?",(pair["device_id"],))
        self.assertIsNone(self.bridge.handle(request(self.host,pair["device_id"],"device",pair["token"],"/v1/ping")))

    def test_tampering_expiry_and_direction(self):
        p=self.pair_packet(); p["id"]=str(uuid.uuid4()); self.assertIsNone(self.bridge.handle(p))
        p=self.pair_packet()
        with self.assertRaises(InvalidTag):unseal(p,digest(self.invite["invitation"]),"response")
        self.store.execute("UPDATE relay_invites SET expires=?",(time.time()-1,)); self.assertIsNone(self.bridge.handle(self.pair_packet()))

    def test_real_websocket_broker(self):
        async def run():
            secret="a"*48; broker=Broker({self.host:secret})
            async with serve(broker.handler,"127.0.0.1",0,compression=None) as server:
                url="ws://127.0.0.1:"+str(server.sockets[0].getsockname()[1])+"/v2/ws"
                async def phone(packet):
                    async with connect(url) as cl:
                        await cl.send(json.dumps({"type":"request","packet":packet})); return json.loads(await cl.recv())
                p=self.pair_packet(); self.assertEqual((await phone(p))["error"],"host_offline")
                async with connect(url) as host:
                    await host.send(json.dumps({"type":"host","host":self.host,"secret":secret})); self.assertEqual(json.loads(await host.recv())["type"],"ready")
                    pending=asyncio.create_task(phone(p)); received=json.loads(await host.recv())["packet"]
                    self.assertEqual(received,p)
                    reply=await asyncio.to_thread(self.bridge.handle,received)
                    await host.send(json.dumps({"type":"response","packet":reply}))
                    pair=self.decode((await pending)["packet"],self.invite["invitation"])[1]
                    self.assertTrue(self.store.authenticate(pair["token"]))
                    # Keep one connection for multiple independently authenticated requests.
                    async with connect(url) as cl:
                        for _ in range(3):
                            packet=request(self.host,pair["device_id"],"device",pair["token"],"/v1/ping")
                            await cl.send(json.dumps({"type":"request","packet":packet,"keep_open":True}))
                            received=json.loads(await host.recv())["packet"]
                            reply=await asyncio.to_thread(self.bridge.handle,received)
                            await host.send(json.dumps({"type":"response","packet":reply}))
                            response=json.loads(await cl.recv())["packet"]
                            self.assertEqual(self.decode(response,pair["token"]),(200,{"host_id":self.host}))

                self.assertEqual((await phone(p))["error"],"host_offline")
        asyncio.run(run())

    def test_outbound_tls_host_reconnects(self):
        from scripts.create_tls import issue_certificate
        root=Path(self.tmp.name)/"tls"; cert,_,_=issue_certificate("127.0.0.1",root)
        client_context=ssl.create_default_context(cafile=str(cert))
        server_context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); server_context.load_cert_chain(str(cert),str(root/"host.key"))
        async def run():
            secret="b"*48; broker=Broker({self.host:secret}); logs=[]
            async with serve(broker.handler,"127.0.0.1",0,ssl=server_context,compression=None) as server:
                url="wss://127.0.0.1:"+str(server.sockets[0].getsockname()[1])+"/v2/ws"
                # Explicit test trust anchor; production always uses the system trust store.
                with patch("relay.wss_host.ssl.create_default_context",return_value=client_context):
                    worker=WSSHost({"url":url,"secret":secret},self.bridge,logs.append); worker.start()
                    async def wait_online(previous=None):
                        for _ in range(100):
                            ws=broker.online.get(self.host)
                            if ws is not None and ws is not previous: return ws
                            await asyncio.sleep(.05)
                        self.fail(str(logs))
                    async def phone(packet):
                        async with connect(url,ssl=client_context) as cl:
                            await cl.send(json.dumps({"type":"request","packet":packet})); return json.loads(await cl.recv())
                    try:
                        first=await wait_online()
                        pair=self.decode((await phone(self.pair_packet()))["packet"],self.invite["invitation"])[1]
                        await first.close(4001,"Test network interruption")
                        await wait_online(first)
                        packet=request(self.host,pair["device_id"],"device",pair["token"],"/v1/ping")
                        self.assertEqual(self.decode((await phone(packet))["packet"],pair["token"]),(200,{"host_id":self.host}))
                    finally:
                        await asyncio.to_thread(worker.stop)
                        await asyncio.to_thread(worker.thread.join,5)
        asyncio.run(run())

if __name__=="__main__": unittest.main()
