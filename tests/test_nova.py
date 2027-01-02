import tempfile,unittest,json,threading,time,urllib.request,urllib.error,sys,uuid,ssl,subprocess,importlib.util
from pathlib import Path
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from host.provider import Provider,sse_events
from host.store import Store
from host.runtime import Runtime,TERMINAL
from host.server import Server
from agent.tools import safe_path,Tools

class MockStrata(BaseHTTPRequestHandler):
    seen=[]
    def log_message(self,*args):pass
    def do_GET(self):
        b=b'{"data":[{"id":"fixture","context_length":131072}]}'
        self.send_response(200);self.send_header("Content-Length",str(len(b)));self.end_headers();self.wfile.write(b)
    def do_POST(self):
        req=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.seen.append(req)
        last=req["messages"][-1]
        if "tools" in req and last["role"]!="tool":
            chunks=[{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-1","function":{"name":"read_file","arguments":'{"path":'}}]}}]},
                    {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":'"hello.txt"}'}}]},"finish_reason":"tool_calls"}]}]
        else:
            chunks=[{"choices":[{"delta":{"content":"Привет"}}]},{"choices":[{"delta":{"content":"!","reasoning_content":"fixture"},"finish_reason":"stop"}],"usage":{"total_tokens":10},"timings":{"predicted_per_second":42}}]
        wire=": keep-alive\r\n\r\n"+"".join("data: "+json.dumps(x,ensure_ascii=False)+"\n\n" for x in chunks)+"data: [DONE]\n\n"
        self.send_response(200);self.send_header("Content-Type","text/event-stream");self.end_headers()
        raw=wire.encode()
        for i in range(0,len(raw),7):self.wfile.write(raw[i:i+7]);self.wfile.flush()

class NovaTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.root=Path(self.tmp.name);self.store=Store(self.root/"db.sqlite")
    def tearDown(self):self.tmp.cleanup()
    def test_sse_utf8_and_keepalive(self):
        raw=": keep-alive\r\n\r\ndata: Привет\r\ndata: Мир\r\n\r\ndata: [DONE]\n\n".encode()
        self.assertEqual(list(sse_events(bytes([b]) for b in raw)),["Привет\nМир","[DONE]"])
    def test_pair_once_revoke(self):
        invite=self.store.invite()
        d=self.store.pair(invite,"iPhone")
        self.assertTrue(self.store.authenticate(d["token"]))
        with self.assertRaises(PermissionError):self.store.pair(invite,"other")
        self.store.execute("UPDATE devices SET revoked=1 WHERE id=?",(d["device_id"],))
        self.assertIsNone(self.store.authenticate(d["token"]))
    def test_expired_invitation(self):
        with self.assertRaises(PermissionError):self.store.pair(self.store.invite(-1),"x")
    def test_paths(self):
        ((self.root/"hello.txt").resolve()).write_text("hi",encoding="utf-8")
        self.assertEqual(safe_path(self.root,"hello.txt"),(self.root/"hello.txt").resolve())
        for rel in ("../a","C:\\Windows","../../x",".git/config","file.txt:stream","NUL","foo. ",".env"):
            with self.subTest(rel=rel),self.assertRaises(PermissionError):safe_path(self.root,rel,True)
    def test_tools(self):
        t=Tools({"path":str(self.root)},{},"autonomous",lambda x:True,threading.Event(),lambda *a:None)
        t.call("write_file",{"path":"hello.txt","content":"hi"})
        t.call("edit_file",{"path":"hello.txt","old":"hi","new":"hello"})
        self.assertEqual(t.call("read_file",{"path":"hello.txt"}),"hello")
        with self.assertRaises(ValueError):t.call("nonexistent",{})
        with self.assertRaises(ValueError):t.call("read_file",{"path":5})
        t.mode="read_only"
        with self.assertRaises(PermissionError):t.call("write_file",{"path":"hello.txt","content":"no"})
    def test_build_profile(self):
        t=Tools({"path":str(self.root),"commands":{"test":[sys.executable,"-c","print('real test')"]}},{},"confirm",lambda x:True,threading.Event(),lambda *a:None)
        r=t.call("run_tests",{})
        self.assertEqual(r["exit_code"],0);self.assertIn("real test",r["output"])
    def test_http_end_to_end(self):
        mock=ThreadingHTTPServer(("127.0.0.1",0),MockStrata);threading.Thread(target=mock.serve_forever,daemon=True).start()
        self.addCleanup(mock.server_close);self.addCleanup(mock.shutdown)
        provider=Provider("http://127.0.0.1:"+str(mock.server_port)+"/v1")
        self.assertEqual(provider.models()[0]["id"],"fixture")
        project=self.root/"project";project.mkdir();(project/"hello.txt").write_text("actual text",encoding="utf-8")
        rt=Runtime(self.store,{"host_id":"test","provider_url":provider.url,"projects":{"p":{"name":"test","path":str(project),"mode":"autonomous"}}},provider)
        server=Server(("127.0.0.1",0),rt);threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        base="http://127.0.0.1:"+str(server.server_port)
        def req(path,body=None,token=None):
            h={"Content-Type":"application/json"}
            if token:h["Authorization"]="Bearer "+token
            with urllib.request.urlopen(urllib.request.Request(base+path,data=None if body is None else json.dumps(body).encode(),headers=h),timeout=5) as r:return json.load(r)
        with self.assertRaises(urllib.error.HTTPError) as e:req("/v1/jobs")
        self.assertEqual(e.exception.code,401)
        with self.assertRaises(urllib.error.HTTPError) as e:req("/v1/ping")
        self.assertEqual(e.exception.code,401)
        pair=req("/v1/pair",{"invitation":self.store.invite(),"name":"test"});token=pair["token"]
        self.assertEqual(req("/v1/ping",token=token),{"host_id":"test"})
        body={"request_id":str(uuid.uuid4()),"mode":"code","model":"fixture","project":"p","prompt":"Read file"}
        job=req("/v1/jobs",body,token)
        self.assertEqual(req("/v1/jobs",body,token)["id"],job["id"])
        for _ in range(100):
            j=req("/v1/jobs/"+job["id"],token=token)
            if j["status"] in TERMINAL:break
            time.sleep(.05)
        self.assertEqual(j["status"],"needs_review")
        self.assertEqual(j["result"],"Привет!")
        events=req("/v1/jobs/"+job["id"]+"/events",token=token)
        self.assertTrue(any(x["kind"]=="tool_result" and x["payload"]["result"]=="actual text" for x in events))
        self.assertTrue(any(x["kind"]=="statistics" for x in events))
        self.assertTrue(any(x["kind"]=="skill" for x in events))
        self.assertEqual(req("/v1/jobs/"+job["id"]+"/events?after="+str(events[-1]["seq"]),token=token),[])
        self.assertTrue(any(r["messages"][-1]["role"]=="tool" and "actual text" in r["messages"][-1]["content"] for r in MockStrata.seen))
        self.assertEqual(req("/v1/chats/"+job["chat"]+"/messages",token=token)[-1]["content"],"Привет!")

    def test_iterative_repair_and_approval(self):
        project=self.root/"repair";project.mkdir()
        (project/"calc.py").write_text("def add(a,b): return a-b\n",encoding="utf-8")
        (project/"verify.py").write_text("from calc import add\nassert add(3,2)==5\n",encoding="utf-8")
        class RepairModel:
            url="fixture"
            def __init__(self):self.step=0;self.results=[]
            def complete(self,messages,model,tools,cancel,emit,params):
                if messages[-1]["role"]=="tool":self.results.append(json.loads(messages[-1]["content"]))
                steps=[("update_task_plan",{"plan":"reproduce, repair, build, test twice"}),("run_tests",{}),("edit_file",{"path":"calc.py","old":"a-b","new":"a+b"}),("build_project",{}),("run_tests",{}),("run_tests",{})]
                if self.step==len(steps):return {"role":"assistant","content":"Verified repair"},"stop",{}
                name,args=steps[self.step];self.step+=1
                return {"role":"assistant","content":None,"tool_calls":[{"id":str(self.step),"type":"function","function":{"name":name,"arguments":json.dumps(args)}}]},"tool_calls",{}
        fake=RepairModel()
        config={"host_id":"test","provider_url":"http://127.0.0.1:1/v1","projects":{"p":{"name":"repair","path":str(project),"mode":"autonomous","commands":{"test":[sys.executable,"verify.py"],"build":[sys.executable,"-m","py_compile","calc.py"]}}}}
        rt=Runtime(self.store,config,fake)
        j=rt.submit({"request_id":str(uuid.uuid4()),"mode":"code","model":"fixture","project":"p","prompt":"Fix addition"})
        end=time.monotonic()+15;approved=0
        while time.monotonic()<end:
            pending=self.store.query("SELECT id FROM approvals WHERE status='pending'")
            for a in pending:
                approved+=self.store.execute("UPDATE approvals SET status='approved' WHERE id=? AND status='pending'",(a["id"],))
            job=self.store.query("SELECT * FROM jobs WHERE id=?",(j["id"],))[0]
            if job["status"] in TERMINAL:break
            time.sleep(.05)
        self.assertEqual(job["status"],"completed")
        self.assertGreaterEqual(approved,4)
        self.assertFalse(fake.results[1]["ok"])
        self.assertTrue(fake.results[-1]["ok"])
        self.assertIn("a+b",(project/"calc.py").read_text())

    def test_restart_recovery(self):
        j,_=self.store.create_job({"request_id":"r","prompt":"p","mode":"chat","model":"m"})
        self.store.execute("UPDATE jobs SET status='running' WHERE id=?",(j["id"],))
        self.store.recover()
        self.assertEqual(self.store.query("SELECT status FROM jobs WHERE id=?",(j["id"],))[0]["status"],"interrupted")
    def test_denied_write_and_profile(self):
        t=Tools({"path":str(self.root),"commands":{"test":[sys.executable,"-c","raise Exception()"]}},{},"confirm",lambda x:False,threading.Event(),lambda *a:None)
        with self.assertRaises(PermissionError):t.call("write_file",{"path":"denied.txt","content":"no"})
        self.assertFalse((self.root/"denied.txt").exists())
        with self.assertRaises(PermissionError):t.call("run_tests",{})
    def test_relay_command_restricts_tunnel_and_keeps_host_key_checks(self):
        from relay.tunnel import ssh_args,remote_script
        cmd=ssh_args({"server":"203.0.113.1","port":47901},"0.0.0.0",47900)
        self.assertIn("0.0.0.0:47901:127.0.0.1:47900",cmd)
        self.assertIn("StrictHostKeyChecking=yes",cmd)
        self.assertIn("ExitOnForwardFailure=yes",cmd)
        self.assertEqual(cmd[-1],"nova-relay@203.0.113.1")
        script=remote_script("AAAA",47901)
        self.assertIn("AllowTcpForwarding remote",script)
        self.assertIn('permitlisten="0.0.0.0:47901"',script)
        self.assertIn("PasswordAuthentication no",script)
        self.assertIn("ForceCommand /bin/false",script)
        with self.assertRaises(ValueError):remote_script("not a key!",47901)
    def test_windows_installers_include_relay(self):
        root=Path(__file__).resolve().parents[1]
        iss=(root/"scripts/NovaAIHost.iss").read_text(encoding="utf-8")
        ps=(root/"scripts/install.ps1").read_text(encoding="utf-8")
        self.assertIn(r"..\relay\*.py",iss)
        self.assertIn("'relay'",ps)
        self.assertIn("create_tls.py",iss)
        self.assertIn("create_tls.py",ps)

    def test_require_tls_for_non_loopback(self):
        class R:pass
        with self.assertRaises(ValueError):Server(("0.0.0.0",0),R())

    @unittest.skipUnless(importlib.util.find_spec("cryptography"),"Optional TLS certificate dependency")
    def test_tls_renewal_supports_local_and_relay_names(self):
        from scripts.create_tls import issue_certificate
        tls=self.root/"relay-tls"
        path, before, _=issue_certificate("192.168.131.154",tls)
        old_key=(tls/"host.key").read_bytes()
        _, after, backup=issue_certificate("192.168.131.154",tls,["203.0.113.1"],renew=True)
        from cryptography.hazmat.primitives import hashes
        self.assertNotEqual(after.fingerprint(hashes.SHA256()),before.fingerprint(hashes.SHA256()))
        self.assertEqual((tls/"host.key").read_bytes(),old_key)
        self.assertTrue(backup.is_file())
        _, same, no_backup=issue_certificate("192.168.131.154",tls,["203.0.113.1"],renew=True)
        self.assertEqual(same.fingerprint(hashes.SHA256()),after.fingerprint(hashes.SHA256()))
        self.assertIsNone(no_backup)
        # Strict hostname verification against the same TLS certificate on both routes.
        rt=Runtime(self.store,{"host_id":"tls-relay","provider_url":"http://127.0.0.1:1/v1"})
        server=Server(("127.0.0.1",0),rt,str(path),str(tls/"host.key"))
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        import socket
        context=ssl.create_default_context(cafile=str(path))
        for host in ("192.168.131.154","203.0.113.1"):
            with context.wrap_socket(socket.create_connection(("127.0.0.1",server.server_port),timeout=5),server_hostname=host) as sock:
                self.assertTrue(sock.version().startswith("TLS"))
        with self.assertRaises(ssl.SSLCertVerificationError):
            with context.wrap_socket(socket.create_connection(("127.0.0.1",server.server_port),timeout=5),server_hostname="203.0.113.2"): pass

    @unittest.skipUnless(importlib.util.find_spec("cryptography"),"Optional TLS certificate dependency")
    def test_stalled_tls_handshake_does_not_block_relay_clients(self):
        import socket
        from scripts.create_tls import issue_certificate
        tls=self.root/"stalled-tls"
        cert,_,_=issue_certificate("127.0.0.1",tls)
        rt=Runtime(self.store,{"host_id":"tls-stalled","provider_url":"http://127.0.0.1:1/v1"})
        server=Server(("127.0.0.1",0),rt,str(cert),str(tls/"host.key"))
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        with socket.create_connection(("127.0.0.1",server.server_port),timeout=2) as stalled:
            # First TCP client deliberately sends no TLS handshake, simulating a dead relay connection.
            context=ssl.create_default_context(cafile=str(cert))
            with context.wrap_socket(socket.create_connection(("127.0.0.1",server.server_port),timeout=2),server_hostname="127.0.0.1") as live:
                self.assertTrue(live.version().startswith("TLS"))

    @unittest.skipUnless(importlib.util.find_spec("cryptography"),"Optional TLS certificate dependency")
    def test_authenticated_ping_through_transparent_tcp_relay(self):
        import socket,socketserver,select,http.client
        from scripts.create_tls import issue_certificate
        tls=self.root/"tcp-relay-tls"
        cert,_,_=issue_certificate("192.168.1.2",tls)
        rt=Runtime(self.store,{"host_id":"pinned-relay","provider_url":"http://127.0.0.1:1/v1"})
        server=Server(("127.0.0.1",0),rt,str(cert),str(tls/"host.key"))
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        class Forwarder(socketserver.BaseRequestHandler):
            def handle(self):
                with socket.create_connection(("127.0.0.1",server.server_port),timeout=3) as upstream:
                    peers={self.request:upstream,upstream:self.request}
                    while True:
                        readable,_,_=select.select(list(peers),[],[],3)
                        if not readable:return
                        for source in readable:
                            data=source.recv(65536)
                            if not data:return
                            peers[source].sendall(data)
        class ForwardingServer(socketserver.ThreadingTCPServer):
            daemon_threads=True
        relay=ForwardingServer(("127.0.0.1",0),Forwarder)
        threading.Thread(target=relay.serve_forever,daemon=True).start()
        self.addCleanup(relay.server_close);self.addCleanup(relay.shutdown)
        token=self.store.pair(self.store.invite(),"relay-test")["token"]
        context=ssl.create_default_context(cafile=str(cert))
        # The relay address is not named in the certificate. Validate the original paired Host identity.
        with context.wrap_socket(socket.create_connection(relay.server_address,timeout=3),server_hostname="192.168.1.2") as client:
            request=("GET /v1/ping HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer "+token+"\r\nConnection: close\r\n\r\n").encode()
            client.sendall(request)
            response=http.client.HTTPResponse(client);response.begin()
            self.assertEqual(response.status,200)
            self.assertEqual(json.loads(response.read())["host_id"],"pinned-relay")

    @unittest.skipUnless(importlib.util.find_spec("cryptography"),"Optional TLS certificate dependency")
    def test_https_pairing(self):
        tls=self.root/"tls"
        subprocess.run([sys.executable,"scripts/create_tls.py","127.0.0.1",str(tls)],check=True,capture_output=True)
        rt=Runtime(self.store,{"host_id":"tls-test","provider_url":"http://127.0.0.1:1/v1"})
        server=Server(("127.0.0.1",0),rt,str(tls/"host.pem"),str(tls/"host.key"))
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        context=ssl.create_default_context(cafile=str(tls/"host.pem"))
        body=json.dumps({"invitation":self.store.invite(),"name":"tls-device"}).encode()
        url="https://127.0.0.1:"+str(server.server_port)+"/v1/pair"
        with urllib.request.urlopen(urllib.request.Request(url,data=body,headers={"Content-Type":"application/json"}),context=context,timeout=5) as response: result=json.load(response)
        self.assertEqual(result["host_id"],"tls-test")
        self.assertTrue(self.store.authenticate(result["token"]))

if __name__=="__main__":unittest.main()
