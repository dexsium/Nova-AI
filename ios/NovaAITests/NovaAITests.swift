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
    func testJobState() {
        let job=Job(id:"1",chat:"1",project:nil,mode:"chat",model:"test",prompt:"Hi",status:"completed",created:0,updated:1,result:"ok")
        XCTAssertTrue(job.terminal)
    }
}
