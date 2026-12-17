import XCTest
@testable import LampCore

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubProtocol.lastRequest = request
        let (status, data) = StubProtocol.handler!(request)
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LampCoreTests: XCTestCase {
    func fixture() throws -> Data {
        try Data(contentsOf: Bundle.module.url(forResource: "Fixtures/day", withExtension: "json")!)
    }

    func client() -> LampClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        return LampClient(baseURL: URL(string: "http://localhost:3000")!, token: "tok", session: URLSession(configuration: cfg))
    }

    func testDecodeFixture() throws {
        let day = try JSONDecoder().decode(LampDay.self, from: fixture())
        XCTAssertNil(day.quote)
        XCTAssertEqual(day.practices[0].streak, 12)
        XCTAssertEqual(day.tasks.count, 3)
        XCTAssertEqual(day.padTasks.map(\.id), [10, 11])
        XCTAssertEqual(day.tasks[0].items.count, 2)
        XCTAssertEqual(day.tasks[1].repeatRule, "weekly")
        XCTAssertEqual(day.focusTask?.next, "intro")
    }

    func testDecodeQuote() throws {
        let json = #"{"date":"d","quote":{"text":"t","author":null},"practices":[],"practiceDone":0,"practiceTotal":0,"tasks":[],"focusTask":null}"#
        let day = try JSONDecoder().decode(LampDay.self, from: Data(json.utf8))
        XCTAssertEqual(day.quote, LampQuote(text: "t", author: nil))
    }

    func encoded(_ op: LampOp) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(op)) as! [String: Any]
    }

    func testOpEncoding() throws {
        XCTAssertEqual(try encoded(.togglePractice(id: 4))["op"] as? String, "togglePractice")
        XCTAssertEqual(try encoded(.toggleTask(id: 5))["id"] as? Int, 5)
        XCTAssertEqual(try encoded(.addTask(title: "x"))["title"] as? String, "x")
        let start = Date(timeIntervalSince1970: 1_781_688_600.0)  // whole second
        let o = try encoded(.bankFocusBlock(start: start, end: start.addingTimeInterval(25 * 60 + 40)))
        XCTAssertEqual(o["startedAt"] as? String, "2026-06-17T09:30:00.000Z")
        XCTAssertEqual(o["endedAt"] as? String, "2026-06-17T09:55:40.000Z")
        XCTAssertEqual(o["minutes"] as? Int, 26)  // 25.67 rounds up
        let o2 = try encoded(.bankFocusBlock(start: start, end: start.addingTimeInterval(25 * 60 + 29)))
        XCTAssertEqual(o2["minutes"] as? Int, 25)
    }

    func testBearerAndSuccess() async throws {
        let data = try fixture()
        StubProtocol.handler = { _ in (200, data) }
        let day = try await client().today()
        XCTAssertEqual(day.date, "2026-12-17")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        _ = try await client().send(.toggleTask(id: 1))
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "POST")
    }

    func testUnauthorizedAndServer() async {
        StubProtocol.handler = { _ in (401, Data(#"{"error":"unauthorized"}"#.utf8)) }
        do { _ = try await client().today(); XCTFail() } catch LampError.unauthorized {} catch { XCTFail("\(error)") }
        StubProtocol.handler = { _ in (500, Data(#"{"error":"no token"}"#.utf8)) }
        do { _ = try await client().today(); XCTFail() } catch LampError.server(let s, let m) {
            XCTAssertEqual(s, 500); XCTAssertEqual(m, "no token")
        } catch { XCTFail("\(error)") }
    }

    // MARK: outbox

    func tmpFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("outbox.json")
    }

    struct Boom: Error {}

    func testOutboxFailureKeepsAndReloads() async throws {
        let url = tmpFile()
        let box = LampFocusOutbox(fileURL: url)
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(1500))
        try await box.add(start: t.addingTimeInterval(2000), end: t.addingTimeInterval(3500))
        await box.flush { _ in throw Boom() }
        let pending = await box.pending
        XCTAssertEqual(pending.count, 2)
        let reloaded = LampFocusOutbox(fileURL: url)
        let reloadedPending = await reloaded.pending
        XCTAssertEqual(reloadedPending.count, 2)
    }

    func testOutboxPartialThenSuccessThenNoResend() async throws {
        let url = tmpFile()
        let box = LampFocusOutbox(fileURL: url)
        let t = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<3 { try await box.add(start: t.addingTimeInterval(Double(i) * 2000), end: t.addingTimeInterval(Double(i) * 2000 + 1500)) }
        var n = 0
        await box.flush { _ in n += 1; if n == 2 { throw Boom() } }
        let left = await box.pending.count
        XCTAssertEqual(left, 2)  // first removed, failed one and later kept
        var sent = 0
        await box.flush { _ in sent += 1 }
        XCTAssertEqual(sent, 2)
        var extra = 0
        await box.flush { _ in extra += 1 }
        XCTAssertEqual(extra, 0)
        let onDisk = await LampFocusOutbox(fileURL: url).pending
        XCTAssertTrue(onDisk.isEmpty)
    }
}
