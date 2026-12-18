import XCTest
@testable import LampCore

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubProtocol.lastRequest = request
        guard let (status, data) = try? StubProtocol.handler!(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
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

    func testOfflineAndDecoding() async {
        StubProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await client().today(); XCTFail() } catch LampError.offline {} catch { XCTFail("\(error)") }
        StubProtocol.handler = { _ in (200, Data("nope".utf8)) }
        do { _ = try await client().today(); XCTFail() } catch LampError.decoding {} catch { XCTFail("\(error)") }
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
        XCTAssertEqual(left, 2)  // first sent; an unknown failure stops the pass and keeps the rest
        var sent = 0
        await box.flush { _ in sent += 1 }
        XCTAssertEqual(sent, 2)
        var extra = 0
        await box.flush { _ in extra += 1 }
        XCTAssertEqual(extra, 0)
        let onDisk = await LampFocusOutbox(fileURL: url).pending
        XCTAssertTrue(onDisk.isEmpty)
    }

    final class Counter: @unchecked Sendable { var n = 0; var starts: [Date] = [] }

    func testOutboxConcurrentFlushSendsEachOnce() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let t = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<3 { try await box.add(start: t.addingTimeInterval(Double(i) * 2000), end: t.addingTimeInterval(Double(i) * 2000 + 1500)) }
        let c = Counter()
        let send: @Sendable (LampOp) async throws -> Void = { op in
            try await Task.sleep(nanoseconds: 50_000_000)
            if case .bankFocusBlock(let s, _) = op { c.starts.append(s) }
        }
        async let a: Void = box.flush(using: send)
        async let b: Void = box.flush(using: send)
        _ = await (a, b)
        XCTAssertEqual(c.starts.count, 3)
        XCTAssertEqual(Set(c.starts).count, 3)
        let left = await box.pending.count
        XCTAssertEqual(left, 0)
    }

    func testOutboxFailingBlockDoesNotStallOrGetDropped() async throws {
        let url = tmpFile()
        let box = LampFocusOutbox(fileURL: url)
        let t = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<3 { try await box.add(start: t.addingTimeInterval(Double(i) * 2000), end: t.addingTimeInterval(Double(i) * 2000 + 1500)) }
        let c = Counter()
        await box.flush { _ in
            c.n += 1
            if c.n == 1 { throw LampError.server(status: 400, message: "db hiccup") }
        }
        XCTAssertEqual(c.n, 3)
        let left = await box.pending
        XCTAssertEqual(left.map(\.start), [t])  // the 400 block stays queued, the rest were sent
        let rejected = url.deletingLastPathComponent().appendingPathComponent("focus-rejected.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path))
    }

    func testOutboxOfflineStopsThePass() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(60))
        try await box.add(start: t.addingTimeInterval(120), end: t.addingTimeInterval(180))
        let c = Counter()
        await box.flush { _ in c.n += 1; throw LampError.offline(underlying: URLError(.notConnectedToInternet)) }
        XCTAssertEqual(c.n, 1)
        let left = await box.pending.count
        XCTAssertEqual(left, 2)
    }

    func testOutboxNotFoundKeepsQueue() async throws {
        let url = tmpFile()
        let box = LampFocusOutbox(fileURL: url)
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(60))
        try await box.add(start: t.addingTimeInterval(120), end: t.addingTimeInterval(180))
        let c = Counter()
        await box.flush { _ in c.n += 1; throw LampError.server(status: 404, message: nil) }
        XCTAssertEqual(c.n, 1)  // a wrong URL fails every block: stop after the first
        let left = await box.pending.count
        XCTAssertEqual(left, 2)
        let rejected = url.deletingLastPathComponent().appendingPathComponent("focus-rejected.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path))
    }

    func testOutboxUnauthorizedStopsThePass() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(60))
        try await box.add(start: t.addingTimeInterval(120), end: t.addingTimeInterval(180))
        let c = Counter()
        await box.flush { _ in c.n += 1; throw LampError.unauthorized }
        XCTAssertEqual(c.n, 1)
        let left = await box.pending.count
        XCTAssertEqual(left, 2)
    }

    func testOutboxCorruptFileMovedAside() async throws {
        let url = tmpFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: url)
        let box = LampFocusOutbox(fileURL: url)
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(60))
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        let aside = names.first { $0.hasPrefix("focus-outbox.corrupt-") }
        XCTAssertNotNil(aside)
        let data = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(aside!))
        XCTAssertEqual(String(data: data, encoding: .utf8), "garbage")
    }

    func testOutboxDecodingErrorCountsAsBanked() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let t = Date(timeIntervalSince1970: 1_000_000)
        try await box.add(start: t, end: t.addingTimeInterval(1500))
        await box.flush { _ in throw LampError.decoding(underlying: Boom()) }
        let left = await box.pending
        XCTAssertTrue(left.isEmpty)
        let c = Counter()
        await box.flush { _ in c.n += 1 }
        XCTAssertEqual(c.n, 0)
    }

    final class Cell: @unchecked Sendable { var start: Date? }

    @MainActor func testBankStartDuringAddSurvivesAndOldBlockQueued() async throws {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0
        let added = Counter()
        var gate: CheckedContinuation<Void, Never>?
        let bank = LampFocusBank(read: { cell.start }, write: { cell.start = $0 }, add: { s, _ in
            added.starts.append(s)
            await withCheckedContinuation { gate = $0 }
        })
        let later = t0.addingTimeInterval(2000)
        let banking = Task { await bank.bankEnded(length: 1500, now: later) }
        while gate == nil { await Task.yield() }
        let begun = Task { await bank.begin(length: 1500, now: later) }
        await Task.yield()
        gate?.resume()
        _ = await banking.value
        let ok = await begun.value
        XCTAssertEqual(ok, .started)
        XCTAssertEqual(cell.start, later)
        XCTAssertEqual(added.starts, [t0])
    }

    @MainActor func testBeginRefusesWhenAddFails() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0
        let bank = LampFocusBank(read: { cell.start }, write: { cell.start = $0 }, add: { _, _ in throw Boom() })
        let ok = await bank.begin(length: 1500, now: t0.addingTimeInterval(2000))
        XCTAssertEqual(ok, .bankFailed)
        XCTAssertEqual(cell.start, t0)
    }

    @MainActor func testBeginRefusesRunningBlockWithoutFailure() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0
        let bank = LampFocusBank(read: { cell.start }, write: { cell.start = $0 }, add: { _, _ in })
        let ok = await bank.begin(length: 1500, now: t0.addingTimeInterval(10))
        XCTAssertEqual(ok, .running)
    }


    @MainActor func testSerialRunsOneAtATimeInOrder() async {
        let serial = LampSerial()
        var log: [String] = []
        async let a: Int? = serial.run { log.append("a+"); try? await Task.sleep(nanoseconds: 30_000_000); log.append("a-"); return 1 }
        async let b: Int? = serial.run { log.append("b+"); log.append("b-"); return 2 }
        let (x, y) = await (a, b)
        XCTAssertEqual(x, 1); XCTAssertEqual(y, 2)
        XCTAssertEqual(log, ["a+", "a-", "b+", "b-"])
    }

    @MainActor func testSerialIgnoresQueuedKeyThenAllowsItAgain() async {
        let serial = LampSerial()
        var runs = 0
        async let first: Bool? = serial.run(key: "t1") { runs += 1; try? await Task.sleep(nanoseconds: 30_000_000); return true }
        await Task.yield()
        let second = await serial.run(key: "t1") { runs += 1; return true }
        XCTAssertNil(second)  // double-click while the first is in flight
        _ = await first
        let third = await serial.run(key: "t1") { runs += 1; return true }
        XCTAssertEqual(third, true)
        XCTAssertEqual(runs, 2)
    }
}
