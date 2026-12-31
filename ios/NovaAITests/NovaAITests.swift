import XCTest
@testable import NovaAI

final class NovaAITests: XCTestCase {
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

