import XCTest
import CoreGraphics
import Security
import CryptoKit
@testable import NovaAI

final class NovaAITests: XCTestCase {
    func testDrawerOpensOnlyFromNarrowScreenEdge() {
        let swipe=CGSize(width:160,height:10)
        XCTAssertTrue(NovaDrawerSwipe.shouldOpen(at:5,translation:swipe,predicted:swipe,width:390))
        XCTAssertFalse(NovaDrawerSwipe.shouldOpen(at:22,translation:swipe,predicted:swipe,width:390))
        XCTAssertFalse(NovaDrawerSwipe.shouldOpen(at:150,translation:swipe,predicted:swipe,width:390))
        XCTAssertFalse(NovaDrawerSwipe.canBegin(at:5,translation:CGSize(width:40,height:90)))
        XCTAssertFalse(NovaDrawerSwipe.canBegin(at:5,translation:CGSize(width:-100,height:0)))
    }
    func testTypingBufferPreservesTextAndSmoothsLargeBursts() {
        var buffer=NovaTypingBuffer()
        let text=String(repeating:"abc",count:180)+"\u{1F469}\u{200D}\u{1F4BB}"
        buffer.append(text)
        var output=buffer.take()
        XCTAssertGreaterThan(output.count,0)
        XCTAssertLessThan(output.count,text.count)
        while buffer.count>0 { output+=buffer.take() }
        XCTAssertEqual(output,text)
        buffer.append("new");buffer.reset()
        XCTAssertEqual(buffer.take(),"")
    }
    func testActivityUsesActualToolOutcome() throws {
        let start=AgentEvent(seq:1,job:"j",kind:"tool_start",payload:["id":.string("x"),"name":.string("web_search")],created:1)
        let failed=AgentEvent(seq:2,job:"j",kind:"tool_result",payload:["id":.string("x"),"name":.string("web_search"),"ok":.bool(false)],created:2)
        XCTAssertTrue(NovaActivityStep.steps([start])[0].working)
        let steps=NovaActivityStep.steps([start,failed])
        XCTAssertEqual(steps.count,1)
        XCTAssertFalse(steps[0].working)
        XCTAssertEqual(steps[0].icon,"exclamationmark.circle")
    }
    func testRelayRetriesOnlySafeOperations() {
        let disconnected=NSError(domain:NSPOSIXErrorDomain,code:57)
        XCTAssertTrue(NovaRelayClient.canRetry(disconnected,path:"/v1/jobs",body:["request_id":"stable"]))
        XCTAssertTrue(NovaRelayClient.canRetry(disconnected,path:"/v1/chats",body:nil))
        XCTAssertFalse(NovaRelayClient.canRetry(disconnected,path:"/v1/pair",body:[:]))
        XCTAssertFalse(NovaRelayClient.canRetry(disconnected,path:"/v1/jobs",body:[:]))
        XCTAssertFalse(NovaRelayClient.canRetry(NSError(domain:NSURLErrorDomain,code:NSURLErrorServerCertificateUntrusted),path:"/v1/jobs",body:["request_id":"stable"]))
        let tls=NSError(domain:NSURLErrorDomain,code:NSURLErrorSecureConnectionFailed)
        XCTAssertTrue(NovaRelayClient.canRetry(tls,path:"/v1/metrics",body:nil))
        XCTAssertFalse(NovaRelayClient.canRetry(tls,path:"/v1/pair",body:[:]))
        XCTAssertFalse(NovaRelayClient.canRetry(NSError(domain:NSURLErrorDomain,code:NSURLErrorServerCertificateHasBadDate),path:"/v1/metrics",body:nil))
    }

    func testSentImageHistoryMatchesExactUserMessage() throws {
        let photo=MessageImage(name:"camera.jpg",mime:"image/jpeg",data:Data([1,2,3]))
        let saved=SentImages(job:"job-1",created:100.125,prompt:"same",images:[photo])
        let rows=[Message(id:1,role:"user",content:"same",created:99),Message(id:2,role:"user",content:"same",created:100.125),Message(id:3,role:"assistant",content:"same",created:100.125)]
        let restored=try JSONDecoder().decode([SentImages].self,from:JSONEncoder().encode([saved]))
        let merged=SentImages.attach(restored,to:rows)
        XCTAssertNil(merged[0].images);XCTAssertEqual(merged[1].images,[photo]);XCTAssertNil(merged[2].images)
        let legacy=try JSONDecoder().decode(Message.self,from:Data(#"{"id":1,"role":"user","content":"old"}"#.utf8))
        XCTAssertNil(legacy.created);XCTAssertNil(legacy.images)
    }

    func testRelayEnvelopePythonInteroperability() throws {
        let metadata=["host":"00000000-0000-0000-0000-000000000001","credential":"00000000-0000-0000-0000-000000000002","id":"00000000-0000-0000-0000-000000000003","kind":"pair"]
        let encrypted=try XCTUnwrap(Data(base64Encoded:"AAECAwQFBgcICQoLyIuKURwoqgvjoVabvsLPbUzPgrxeYO0QGlo4OWSe"))
        let key=NovaRelayClient.key("fixture-token-for-nova-relay-crypto-test-only")
        let sealed=try AES.GCM.SealedBox(combined:encrypted)
        XCTAssertEqual(String(data:try AES.GCM.open(sealed,using:key,authenticating:NovaRelayClient.aad(metadata,"response")),encoding:.utf8),#"{"status":200}"#)
        XCTAssertThrowsError(try AES.GCM.open(sealed,using:key,authenticating:NovaRelayClient.aad(metadata,"request")))
    }
    func testRelayPairLink() throws {
        let invite=RelayInvitation(version:2,host_id:"00000000-0000-0000-0000-000000000001",relay_url:"wss://relay.example.test/v2/ws",credential_id:"00000000-0000-0000-0000-000000000002",invitation:String(repeating:"a",count:43),expires:Date().timeIntervalSince1970+600)
        let encoded=try JSONEncoder().encode(invite).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
        XCTAssertEqual(try RelayInvitation.parse("https://relay.example.test/pair#"+encoded).id,invite.id)
        XCTAssertEqual(try RelayInvitation.parse("novaai://pair?data="+encoded).host_id,invite.host_id)
        XCTAssertThrowsError(try RelayInvitation.parse("https://fake.example.test/pair#"+encoded))
        XCTAssertFalse(NovaRelayClient.validURL("ws://relay.example.test/v2/ws"))
        XCTAssertFalse(NovaRelayClient.validURL("wss://relay.example.test:444/v2/ws"))
    }
    func testDecodeEvent() throws {
        let json = #"{"seq":1,"job":"a","kind":"content","payload":{"text":"Привет"},"created":1}"#
        let event = try JSONDecoder().decode(AgentEvent.self,from:Data(json.utf8))
        XCTAssertEqual(event.text,"Привет")
    }
    func testRemoteRequiresPinnedHTTPS() throws {
        let local = "https://192.168.1.2:47900"
        let remote = "https://203.0.113.1:47901"
        var ep = Endpoint(host_id:"x",address:local,fingerprint:nil)
        ep.remote_address = remote
        XCTAssertThrowsError(try API(endpoint:ep,token:"fixture"))
        var pinned = Endpoint(host_id:"x",address:local,fingerprint:String(repeating:"a",count:64))
        pinned.remote_address = remote
        XCTAssertNoThrow(try API(endpoint:pinned,token:"fixture"))
        pinned.remote_address = "http://203.0.113.1:47901"
        XCTAssertThrowsError(try API(endpoint:pinned,token:"fixture"))
        let old = #"{"host_id":"x","address":"https://192.168.1.2:47900","fingerprint":null}"#
        XCTAssertNil(try JSONDecoder().decode(Endpoint.self,from:Data(old.utf8)).remote_address)
    }
    func testRoutePreferenceAndFallback() {
        XCTAssertEqual(NovaRoutePolicy.order(preferRemote:true, selected:0, fresh:false), [1,0])
        XCTAssertEqual(NovaRoutePolicy.order(preferRemote:false, selected:1, fresh:false), [0,1])
        XCTAssertEqual(NovaRoutePolicy.order(preferRemote:false, selected:1, fresh:true), [1,0])
        XCTAssertEqual(NovaRoutePolicy.order(preferRemote:true, selected:1, fresh:true, excluding:1), [0])
    }
    func testRelayVerifiesOriginalPinnedHostWithoutRelaySAN() throws {
        // Self-signed Host cert with ONLY the original LAN IP in its SAN.
        let data = try XCTUnwrap(Data(base64Encoded: "MIIBUDCB96ADAgECAgEqMAoGCCqGSM49BAMCMBYxFDASBgNVBAMMCzE5Mi4xNjguMS4yMB4XDTI2MTIwMTAwMDAwMFoXDTI3MTIwMTAwMDAwMFowFjEUMBIGA1UEAwwLMTkyLjE2OC4xLjIwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARo0/HK2jewz9J56iZuPIYsHihDjkFs0gZuP6j/jCgEj4FBdXt63/m23qYKf+tVd6hrJ7SgTSV3PhA1709bY/vIozYwNDAPBgNVHREECDAGhwTAqAECMAwGA1UdEwEB/wQCMAAwEwYDVR0lBAwwCgYIKwYBBQUHAwEwCgYIKoZIzj0EAwIDSAAwRQIhAMEVTbs29fw3mTDQrQilYdHo8n86k77oImZIld6nvjtzAiAaEtWhK7la/3eRviH4ZFoLEjhdgF7FdtYBUhO124SWfg=="))
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, data as CFData))
        let pin = "9f3fc0fed901bb13a2994f04a31f72b6c89012c6d3c556b0e5936f1743abc9a8"
        func trust() throws -> SecTrust {
            var value:SecTrust?
            XCTAssertEqual(SecTrustCreateWithCertificates(cert, SecPolicyCreateSSL(true, "203.0.113.1" as CFString), &value), errSecSuccess)
            let result = try XCTUnwrap(value)
            XCTAssertEqual(SecTrustSetVerifyDate(result, Date(timeIntervalSince1970:1798761600) as CFDate), errSecSuccess)
            return result
        }
        XCTAssertNil(TrustDelegate.verifyPinned(try trust(), fingerprint:pin, identityHost:"192.168.1.2"))
        XCTAssertNotNil(TrustDelegate.verifyPinned(try trust(), fingerprint:pin, identityHost:"203.0.113.1"))
        XCTAssertNotNil(TrustDelegate.verifyPinned(try trust(), fingerprint:String(repeating:"0", count:64), identityHost:"192.168.1.2"))
    }
    func testRejectHTTP() throws {
        XCTAssertThrowsError(try API(endpoint:Endpoint(host_id:"x",address:"http://192.168.1.2:47900",fingerprint:nil),token:nil))
    }
    func testInAppBrowserRejectsUnsafeLinks() {
        for value in ["https://example.com/article", "http://example.org"] {
            XCTAssertNotNil(NovaBrowserPage(url: URL(string: value)!))
        }
        for value in ["file:///tmp/test", "javascript:alert(1)", "mailto:someone@example.org", "https://user:password@example.org", "https:relative"] {
            XCTAssertNil(NovaBrowserPage(url: URL(string: value)!))
        }
    }
    func testUnreadOnlyForCompletedJobsLeftByUser() throws {
        func job(_ id:String,_ status:String,_ result:String?=nil)->Job {
            Job(id:id,chat:"chat",project:nil,mode:"chat",model:"test",prompt:"Hi",status:status,created:0,updated:1,result:result)
        }
        var tracker=NovaUnreadTracker()
        XCTAssertFalse(tracker.complete(job("old","completed","old answer"),activeChat:nil))
        tracker.leave(job("foreign","running"),submittedJobID:nil)
        XCTAssertTrue(tracker.pending.isEmpty)
        tracker.leave(job("one","running"),submittedJobID:"one")
        XCTAssertTrue(tracker.unread.isEmpty)
        XCTAssertFalse(tracker.complete(job("one","running"),activeChat:"other"))
        XCTAssertTrue(tracker.complete(job("one","completed","answer"),activeChat:"other"))
        XCTAssertEqual(tracker.unread,["chat"])
        tracker=try JSONDecoder().decode(NovaUnreadTracker.self,from:JSONEncoder().encode(tracker))
        XCTAssertTrue(tracker.read("chat"))
        XCTAssertTrue(tracker.unread.isEmpty)
        XCTAssertFalse(tracker.complete(job("one","completed","answer"),activeChat:"other"))
        tracker.leave(job("two","running"),submittedJobID:"two")
        XCTAssertTrue(tracker.complete(job("two","completed","seen"),activeChat:"chat"))
        XCTAssertTrue(tracker.unread.isEmpty)
        tracker.leave(job("three","running"),submittedJobID:"three")
        XCTAssertTrue(tracker.complete(job("three","failed","error"),activeChat:"other"))
        XCTAssertTrue(tracker.unread.isEmpty)
    }
    func testJobState() {
        let job=Job(id:"1",chat:"1",project:nil,mode:"chat",model:"test",prompt:"Hi",status:"completed",created:0,updated:1,result:"ok")
        XCTAssertTrue(job.terminal)
    }

    func testMarkdownVisualBlocks() {
        let marker=String(repeating:"\u{0060}",count:3)
        let raw="# Title\n\n- Item\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n"+marker+"swift\nlet x=1\n"+marker+"\n"
        XCTAssertEqual(NovaMarkdown.parse(raw),[.heading(1,"Title"),.bullet("•","Item",0),.table([["A","B"],["1","2"]]),.code("swift","let x=1")])
    }
    func testMultilineQuoteIsOneCopyableBlock() {
        XCTAssertEqual(NovaMarkdown.parse("> First line\n> Second line\n>\n> Third line"), [.quote("First line\nSecond line\n\nThird line")])
    }
    func testSSEEventsWithoutBlankSeparators() throws {
        let first = #"data: {"seq":1,"job":"j","kind":"content","payload":{"text":"При"},"created":1}"#
        let second = #"data: {"seq":2,"job":"j","kind":"content","payload":{"text":"вет!"},"created":2}"#
        XCTAssertNil(try NovaStreamLine.event(from: "id: 1"))
        XCTAssertNil(try NovaStreamLine.event(from: ": keep-alive"))
        XCTAssertEqual(try NovaStreamLine.event(from: first)?.text, "При")
        XCTAssertEqual(try NovaStreamLine.event(from: second)?.text, "вет!")
    }
    func testHTMLPreviewPolicy() {
        let html = "<html><body><h1>Test</h1></body></html>"
        XCTAssertTrue(NovaHTMLDocument.canPreview(language: "HTML", code: html))
        XCTAssertTrue(NovaHTMLDocument.canPreview(language: "", code: html))
        XCTAssertFalse(NovaHTMLDocument.canPreview(language: "swift", code: html))
        XCTAssertFalse(NovaHTMLDocument.canPreview(language: "html", code: String(repeating: "x", count: 512_001)))
        let isolated = NovaHTMLDocument.isolated(html)
        XCTAssertTrue(isolated.contains("script-src 'none'"))
        XCTAssertTrue(isolated.contains("connect-src 'none'"))
        XCTAssertTrue(isolated.hasSuffix(html))
    }
    func testVisualSchemaValidation() throws {
        let value=try JSONDecoder().decode(NovaVisual.self,from:Data(#"{"type":"bar","title":"Test","points":[{"label":"A","value":2}]}"#.utf8))
        XCTAssertTrue(value.isValid)
        let invalid=try JSONDecoder().decode(NovaVisual.self,from:Data(#"{"type":"pie","points":[{"label":"A","value":-1}]}"#.utf8))
        XCTAssertFalse(invalid.isValid)
    }
}

