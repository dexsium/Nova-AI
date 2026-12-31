import XCTest
@testable import NovaAI

final class NovaAITests: XCTestCase {
    func testDecodeEvent() throws {
        let json = #"{"seq":1,"job":"a","kind":"content","payload":{"text":"Привет"},"created":1}"#
        let event = try JSONDecoder().decode(AgentEvent.self,from:Data(json.utf8))
        XCTAssertEqual(event.text,"Привет")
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
    func testVisualSchemaValidation() throws {
        let value=try JSONDecoder().decode(NovaVisual.self,from:Data(#"{"type":"bar","title":"Test","points":[{"label":"A","value":2}]}"#.utf8))
        XCTAssertTrue(value.isValid)
        let invalid=try JSONDecoder().decode(NovaVisual.self,from:Data(#"{"type":"pie","points":[{"label":"A","value":-1}]}"#.utf8))
        XCTAssertFalse(invalid.isValid)
    }
}
