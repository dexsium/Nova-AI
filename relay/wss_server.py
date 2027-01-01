"""Authenticated outbound WSS broker. Deploy behind a trusted TLS reverse proxy."""
import argparse, asyncio, hmac, json, logging, os, ssl
from pathlib import Path
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed
from relay.wss_crypto import MAX_MESSAGE, packet_valid, valid_id

class Broker:
    def __init__(self, hosts):
        self.hosts = hosts
        self.online = {}
        self.pending = {}
        self.limit = asyncio.Semaphore(256)
        self.handshakes = asyncio.Semaphore(128)

    async def handler(self, ws):
        try:
            if ws.request.path != "/v2/ws":
                await ws.close(1008, "Invalid endpoint"); return
            if self.handshakes.locked():
                await ws.close(1013, "Relay busy"); return
            async with self.handshakes:
                # Cellular photo uploads may need longer than a text request.
                first = json.loads(await asyncio.wait_for(ws.recv(), 45))
            if not isinstance(first, dict): return
            if first.get("type") == "host":
                await self.host(ws, first)
            elif first.get("type") == "request":
                packet=first.get("packet")
                await self.phone(ws, packet)
                # Opt-in sequential RPC channel: old clients retain single-request behavior.
                if first.get("keep_open") is True and packet_valid(packet) and packet["kind"]=="device":
                    identity=tuple(packet[k] for k in ("host","credential","kind"))
                    deadline=asyncio.get_running_loop().time()+35
                    while asyncio.get_running_loop().time()<deadline:
                        remaining=deadline-asyncio.get_running_loop().time()
                        next_message=json.loads(await asyncio.wait_for(ws.recv(),min(5,remaining)))
                        if not isinstance(next_message,dict) or next_message.get("type")!="request": break
                        nxt=next_message.get("packet")
                        if not packet_valid(nxt) or tuple(nxt[k] for k in ("host","credential","kind"))!=identity: break
                        await self.phone(ws,nxt)
            else: await ws.close(1008, "Invalid message")
        except (ConnectionClosed, ValueError, TypeError, asyncio.TimeoutError): pass
        finally:
            await ws.close()

    async def host(self, ws, first):
        host, secret = first.get("host"), first.get("secret")
        if not valid_id(host) or not isinstance(secret, str) or not hmac.compare_digest(self.hosts.get(host, "!"), secret) or host not in self.hosts:
            await ws.close(1008, "Unauthorized Host"); return
        previous = self.online.get(host)
        self.online[host] = ws
        if previous is not None: await previous.close(4001, "Reconnected")
        try:
            await ws.send(json.dumps({"type":"ready"}))
            async for raw in ws:
                value = json.loads(raw)
                if not isinstance(value, dict): continue
                if value.get("type")=="rejected" and valid_id(value.get("id")):
                    item=self.pending.get((host,value["id"]))
                    if item and item[0] is ws and not item[1].done(): item[1].set_result(False)
                    continue
                packet = value.get("packet")
                if value.get("type") != "response" or not packet_valid(packet) or packet["host"] != host: continue
                item = self.pending.get((host, packet["id"]))
                if item and item[0] is ws and not item[1].done(): item[1].set_result(packet)
        finally:
            if self.online.get(host) is ws: self.online.pop(host, None)
            for k, (owner, future) in list(self.pending.items()):
                if owner is ws and not future.done(): future.set_result(None)

    async def phone(self, ws, packet):
        if not packet_valid(packet):
            await ws.send(json.dumps({"error":"invalid_request"})); return
        if self.limit.locked():
            await ws.send(json.dumps({"error":"relay_busy"})); return
        async with self.limit:
            host = self.online.get(packet["host"])
            if not host:
                await ws.send(json.dumps({"error":"host_offline"})); return
            k = (packet["host"], packet["id"])
            if k in self.pending:
                await ws.send(json.dumps({"error":"duplicate_request"})); return
            future = asyncio.get_running_loop().create_future()
            self.pending[k] = (host, future)
            try:
                await host.send(json.dumps({"type":"request", "packet":packet}))
                response = await asyncio.wait_for(future, 35)
                await ws.send(json.dumps({"packet":response} if response else {"error":"host_rejected" if response is False else "host_offline"}))
            except (asyncio.TimeoutError, ConnectionClosed):
                try: await ws.send(json.dumps({"error":"host_timeout"}))
                except ConnectionClosed: pass
            finally: self.pending.pop(k, None)

async def run(args):
    hosts = json.loads(Path(args.hosts).read_text(encoding="utf-8"))
    if not isinstance(hosts, dict) or not hosts or any(not valid_id(k) or not isinstance(v,str) or len(v)<32 for k,v in hosts.items()):
        raise ValueError("Invalid Host authorization config")
    tls = None
    if args.cert and args.key:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); tls.minimum_version=ssl.TLSVersion.TLSv1_2; tls.load_cert_chain(args.cert,args.key)
    elif args.cert or args.key or args.bind not in ("127.0.0.1", "::1"):
        raise ValueError("TLS required for a non-loopback listener")
    async with serve(Broker(hosts).handler, args.bind, args.port, ssl=tls, max_size=MAX_MESSAGE+4096, compression=None, ping_interval=20, ping_timeout=15, max_queue=8):
        await asyncio.Future()

if __name__ == "__main__":
    p=argparse.ArgumentParser(); p.add_argument("--hosts",required=True); p.add_argument("--bind",default="127.0.0.1"); p.add_argument("--port",type=int,default=8790); p.add_argument("--cert"); p.add_argument("--key")
    logging.basicConfig(level=logging.INFO); asyncio.run(run(p.parse_args()))
