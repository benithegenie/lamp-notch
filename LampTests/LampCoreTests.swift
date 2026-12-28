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
        XCTAssertEqual(day.tasks.map(\.id), [10, 11, 12])  // shown as sent: inbox (12) is a pad group too
        XCTAssertEqual(day.tasks[2].horizon, "inbox")
        XCTAssertEqual(day.tasks[0].items.count, 2)
        XCTAssertEqual(day.tasks[1].repeatRule, "weekly")
        XCTAssertEqual(day.focusTask?.next, "intro")
        XCTAssertEqual(day.focus?.today, 2)
        XCTAssertEqual(day.focus?.streak, 4)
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
        async let a = box.flush(using: send)
        async let b = box.flush(using: send)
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

    final class Cell: @unchecked Sendable {
        var start: Date?
        var end: Date?
        var planned: Date?
        var saved: (start: Date, end: Date?, planned: Date?)? { start.map { ($0, end, planned) } }
        func set(_ s: LampFocusBank.Saved?) { start = s?.start; end = s?.end; planned = s?.planned }
    }

    @MainActor func bank(_ cell: Cell, add: @escaping (Date, Date) async throws -> Void) -> LampFocusBank {
        LampFocusBank(read: { cell.saved }, write: { cell.set($0) }, add: add)
    }

    @MainActor func testBankStartDuringAddSurvivesAndOldBlockQueued() async throws {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0
        let added = Counter()
        var gate: CheckedContinuation<Void, Never>?
        let bank = bank(cell, add: { s, _ in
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
        let bank = bank(cell, add: { _, _ in throw Boom() })
        let ok = await bank.begin(length: 1500, now: t0.addingTimeInterval(2000))
        XCTAssertEqual(ok, .bankFailed)
        XCTAssertEqual(cell.start, t0)
    }

    @MainActor func testBeginRefusesRunningBlockWithoutFailure() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0
        let bank = bank(cell, add: { _, _ in })
        let ok = await bank.begin(length: 1500, now: t0.addingTimeInterval(10))
        XCTAssertEqual(ok, .running)
    }

    @MainActor func testStopEndedUnbankedBlockPutsItInTheOutbox() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        let bank = bank(cell, add: { s, e in try await box.add(start: s, end: e) })
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(1501))  // before the tick banked it
        XCTAssertTrue(ok)
        let pending = await box.pending
        XCTAssertEqual(pending, [LampFocusOutbox.Block(start: t0, end: t0.addingTimeInterval(1500))])
        XCTAssertNil(cell.start)
    }

    @MainActor func testStopRunningBlockDropsIt() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        let added = Counter()
        let bank = bank(cell, add: { s, _ in added.starts.append(s) })
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(10))
        XCTAssertTrue(ok)
        XCTAssertNil(cell.start)
        XCTAssertTrue(added.starts.isEmpty)
    }

    @MainActor func testStopFailedBankKeepsStartAndFlagsFailure() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        let bank = bank(cell, add: { _, _ in throw Boom() })
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(2000))
        XCTAssertFalse(ok)
        XCTAssertEqual(cell.start, t0)
        XCTAssertTrue(bank.failed)
    }

    @MainActor func testTimerEndFailedBankIsVisibleThenClearsOnRetry() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        var fail = true
        let bank = bank(cell, add: { _, _ in if fail { throw Boom() } })
        let ok = await bank.bankEnded(length: 1500, now: t0.addingTimeInterval(1500))
        XCTAssertFalse(ok)
        XCTAssertTrue(bank.failed)  // the store shows its focus error from this
        fail = false
        let retried = await bank.bankEnded(length: 1500, now: t0.addingTimeInterval(1600))
        XCTAssertTrue(retried)
        XCTAssertFalse(bank.failed)
    }

    @MainActor func testFailedBankThenNewLengthBanksOldBlockWithItsOwnLength() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var fail = true
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in if fail { throw Boom() }; added.append([s, e]) })
        let first = await bank.begin(length: 1500, now: t0)
        XCTAssertEqual(first, .started)
        let refused = await bank.begin(length: 900, now: t0.addingTimeInterval(1600))
        XCTAssertEqual(refused, .bankFailed)
        fail = false
        let later = t0.addingTimeInterval(1700)
        let again = await bank.begin(length: 3000, now: later)  // longer: the old block must not "run" again
        XCTAssertEqual(again, .started)
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1500)]])
        XCTAssertEqual(cell.start, later)
        XCTAssertEqual(cell.end, later.addingTimeInterval(3000))
    }

    @MainActor func testStartSavedWithoutEndFallsBackToLength() async {
        let cell = Cell()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        cell.start = t0  // saved by an older build, before the end was kept
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in added.append([s, e]) })
        let ok = await bank.bankEnded(length: 1500, now: t0.addingTimeInterval(1500))
        XCTAssertTrue(ok)
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1500)]])
    }


    // MARK: focus end window

    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func running() -> Cell {
        let cell = Cell()
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        return cell
    }

    @MainActor func testPhaseBoundaries() {
        let cell = Cell()
        let bank = bank(cell, add: { _, _ in })
        XCTAssertEqual(bank.phase(length: 1500, now: t0), .idle)
        cell.start = t0; cell.end = t0.addingTimeInterval(1500)
        let end = t0.addingTimeInterval(1500)
        XCTAssertEqual(bank.phase(length: 1500, now: t0.addingTimeInterval(1499)), .running(end: end))
        XCTAssertEqual(bank.phase(length: 1500, now: t0.addingTimeInterval(1500)), .ended(end: end))
        XCTAssertEqual(bank.phase(length: 1500, now: t0.addingTimeInterval(1519)), .ended(end: end))
        XCTAssertEqual(bank.phase(length: 1500, now: t0.addingTimeInterval(1520)), .due)
    }

    @MainActor func testExtendWhileRunningMovesOnlyTheEnd() {
        let cell = running()
        let bank = bank(cell, add: { _, _ in })
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(10)))
        XCTAssertEqual(cell.start, t0)
        XCTAssertEqual(cell.end, t0.addingTimeInterval(1800))
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(10)))
        XCTAssertEqual(cell.start, t0)
        XCTAssertEqual(cell.end, t0.addingTimeInterval(2100))
    }

    @MainActor func testExtendInWindowCountsFromSavedEnd() {
        let cell = running()
        let bank = bank(cell, add: { _, _ in })
        let now = t0.addingTimeInterval(1510)
        XCTAssertTrue(bank.extend(length: 1500, now: now))
        XCTAssertEqual(cell.end, t0.addingTimeInterval(1800))
        XCTAssertEqual(bank.phase(length: 1500, now: now), .running(end: t0.addingTimeInterval(1800)))
    }

    @MainActor func testExtendAfterWindowRefused() {
        let cell = running()
        let bank = bank(cell, add: { _, _ in })
        XCTAssertFalse(bank.extend(length: 1500, now: t0.addingTimeInterval(1520)))
        XCTAssertEqual(cell.start, t0)
        XCTAssertEqual(cell.end, t0.addingTimeInterval(1500))
    }

    @MainActor func testExtendWithoutBlockRefused() {
        var writes = 0
        let bank = LampFocusBank(read: { nil }, write: { _ in writes += 1 }, add: { _, _ in })
        XCTAssertFalse(bank.extend(length: 1500, now: t0))
        XCTAssertEqual(writes, 0)
    }

    @MainActor func testExtendDuringBankingRefused() async {
        let cell = running()
        var added: [[Date]] = []
        var gate: CheckedContinuation<Void, Never>?
        let bank = bank(cell, add: { s, e in
            added.append([s, e])
            await withCheckedContinuation { gate = $0 }
        })
        let now = t0.addingTimeInterval(1505)  // inside the window: only the in-flight add can refuse
        let banking = Task { await bank.bankEnded(length: 1500, now: now) }
        while gate == nil { await Task.yield() }
        XCTAssertFalse(bank.extend(length: 1500, now: now))
        XCTAssertEqual(cell.end, t0.addingTimeInterval(1500))
        gate?.resume()
        _ = await banking.value
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1500)]])
    }

    @MainActor func testExtendedBlockBankedOnceWithFullLength() async throws {
        let cell = running()
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in added.append([s, e]) })
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(10)))
        _ = await bank.bankEnded(length: 1500, now: t0.addingTimeInterval(1820))
        _ = await bank.bankEnded(length: 1500, now: t0.addingTimeInterval(1821))
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1800)]])
        let block = try XCTUnwrap(added.first)
        XCTAssertEqual(try encoded(.bankFocusBlock(start: block[0], end: block[1]))["minutes"] as? Int, 30)
    }

    @MainActor func testStopInWindowBanks() async {
        let cell = running()
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in added.append([s, e]) })
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(1505))
        XCTAssertTrue(ok)
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1500)]])
    }

    @MainActor func testStopAfterExtendingAnEndedBlockBanksTheFinishedTime() async {
        let cell = running()
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in added.append([s, e]) })
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(1505)))
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(1600))
        XCTAssertTrue(ok)
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1600)]])
        XCTAssertNil(cell.start)
    }

    @MainActor func testStopBeforeTheFirstPlannedEndStillDropsAnExtendedBlock() async {
        let cell = running()
        var added = 0
        let bank = bank(cell, add: { _, _ in added += 1 })
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(10)))
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(20)))
        XCTAssertEqual(cell.planned, t0.addingTimeInterval(1500))  // the first end, not the second
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(1499))
        XCTAssertTrue(ok)
        XCTAssertEqual(added, 0)
        XCTAssertNil(cell.start)
        XCTAssertNil(cell.planned)
    }

    @MainActor func testStopExtendedBlockFailedAddKeepsItAndRetries() async {
        let cell = running()
        var fail = true
        var added: [[Date]] = []
        let bank = bank(cell, add: { s, e in if fail { throw Boom() }; added.append([s, e]) })
        XCTAssertTrue(bank.extend(length: 1500, now: t0.addingTimeInterval(1505)))
        let ok = await bank.stop(length: 1500, now: t0.addingTimeInterval(1600))
        XCTAssertFalse(ok)
        XCTAssertTrue(bank.failed)
        XCTAssertEqual(cell.start, t0)
        XCTAssertEqual(cell.end, t0.addingTimeInterval(1800))
        fail = false
        let retried = await bank.stop(length: 1500, now: t0.addingTimeInterval(1601))
        XCTAssertTrue(retried)
        XCTAssertFalse(bank.failed)
        XCTAssertEqual(added, [[t0, t0.addingTimeInterval(1601)]])
    }

    // MARK: focus phases

    final class Phases {
        var now: Date
        var banked: [Bool] = []
        var added = 0
        init(_ now: Date) { self.now = now }
    }

    @MainActor func testPhasesEndedThenBankOnce() async {
        let cell = running()
        let log = Phases(t0)
        let bank = bank(cell, add: { _, _ in log.added += 1 })
        let phases = LampFocusPhases(bank: bank, now: { log.now }, length: { 1500 }, publish: { _ in },
                                     banked: { log.banked.append($0) })
        XCTAssertNil(phases.tick())
        XCTAssertEqual(phases.state, .init(isFocusing: true, remaining: 1500, ticking: true))

        log.now = t0.addingTimeInterval(1500)
        await phases.tick()?.value
        XCTAssertNil(phases.tick())
        XCTAssertEqual(phases.state, .init(isEnded: true, ticking: true))
        XCTAssertEqual(log.added, 0)

        log.now = t0.addingTimeInterval(1520)
        await phases.tick()?.value
        XCTAssertNil(phases.tick())
        XCTAssertEqual(phases.state, .init())
        XCTAssertEqual(log.added, 1)
        XCTAssertEqual(log.banked, [true])
    }

    @MainActor func testPhasesExtendReturnsToRunning() async {
        let cell = running()
        let log = Phases(t0.addingTimeInterval(1505))
        let bank = bank(cell, add: { _, _ in })
        let phases = LampFocusPhases(bank: bank, now: { log.now }, length: { 1500 }, publish: { _ in },
                                     banked: { _ in })
        await phases.tick()?.value
        XCTAssertTrue(bank.extend(length: 1500, now: log.now))
        phases.tick()
        XCTAssertEqual(phases.state, .init(isFocusing: true, remaining: 295, ticking: true))
        log.now = t0.addingTimeInterval(1800)
        await phases.tick()?.value
    }

    // MARK: focus task choice

    func focusDay(_ id: Int?) -> LampDay {
        let task = id.map { #"{"id":\#($0),"title":"t","next":null,"links":[]}"# } ?? "null"
        let json = #"{"date":"d","quote":null,"practices":[],"practiceDone":0,"practiceTotal":0,"tasks":[],"focusTask":\#(task)}"#
        return try! JSONDecoder().decode(LampDay.self, from: Data(json.utf8))
    }

    @MainActor func testChoosingTheCurrentFocusTaskSendsAClear() async {
        var sent: [LampOp] = []
        let model = LampDayModel { op in
            if let op { sent.append(op) }
            return self.focusDay(op == nil ? 1 : nil)
        }
        await model.refresh()
        await model.chooseFocus(1)
        XCTAssertEqual(sent, [.setFocusTask(id: nil)])
    }

    @MainActor func testDifferentFocusChoiceWhileOneIsInFlightIsSent() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var sent: [LampOp] = []
        let model = LampDayModel { op in
            guard case .setFocusTask(let id)? = op else { return self.focusDay(nil) }
            sent.append(op!)
            if sent.count == 1 { await withCheckedContinuation { release = $0; signal.yield() } }
            return self.focusDay(id)
        }
        let first = Task { await model.chooseFocus(1) }
        var it = running.makeAsyncIterator()
        await it.next()  // the first choice is in flight
        let again = await model.chooseFocus(1)
        XCTAssertNil(again)  // double-click
        let second = Task { await model.chooseFocus(2) }
        for _ in 0..<20 { await Task.yield() }
        let third = Task { await model.chooseFocus(1) }  // back again: not a double-click
        for _ in 0..<20 { await Task.yield() }
        release?.resume()
        _ = await first.value; _ = await second.value; _ = await third.value
        XCTAssertEqual(sent, [.setFocusTask(id: 1), .setFocusTask(id: 2), .setFocusTask(id: 1)])
        XCTAssertEqual(model.day?.focusTask?.id, 1)
    }

    func testSetFocusTaskEncoding() throws {
        let o = try encoded(.setFocusTask(id: 7))
        XCTAssertEqual(o["op"] as? String, "setFocusTask")
        XCTAssertEqual(o["id"] as? Int, 7)
        let cleared = try encoded(.setFocusTask(id: nil))
        XCTAssertEqual(cleared["op"] as? String, "setFocusTask")
        XCTAssertTrue(cleared["id"] is NSNull)
    }


    @MainActor func testSerialRunsOneAtATimeInOrder() async {
        let serial = LampSerial()
        var log: [String] = []
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        let a = Task { await serial.run { () -> Int in
            log.append("a+")
            await withCheckedContinuation { release = $0; signal.yield() }
            log.append("a-"); return 1
        } }
        var it = running.makeAsyncIterator()
        await it.next()  // a is running and held
        XCTAssertEqual(serial.pending, 1)
        let b = Task { await serial.run { () -> Int in log.append("b+"); log.append("b-"); return 2 } }
        while serial.pending < 2 { await Task.yield() }  // b is queued behind a
        XCTAssertEqual(log, ["a+"])
        release?.resume()
        let x = await a.value, y = await b.value
        XCTAssertEqual(x, 1); XCTAssertEqual(y, 2)
        XCTAssertEqual(log, ["a+", "a-", "b+", "b-"])
        XCTAssertEqual(serial.pending, 0)
    }

    @MainActor func testSerialIgnoresQueuedKeyThenAllowsItAgain() async {
        let serial = LampSerial()
        var runs = 0
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        let first = Task { await serial.run(key: "t1") { () -> Bool in
            runs += 1
            await withCheckedContinuation { release = $0; signal.yield() }
            return true
        } }
        var it = running.makeAsyncIterator()
        await it.next()  // the first holds its key
        let second = await serial.run(key: "t1") { runs += 1; return true }
        XCTAssertNil(second)  // double-click while the first is in flight
        release?.resume()
        _ = await first.value
        let third = await serial.run(key: "t1") { runs += 1; return true }
        XCTAssertEqual(third, true)
        XCTAssertEqual(runs, 2)
    }

    func testClientRequestTimesOutAfterTenSeconds() async throws {
        let data = try fixture()
        StubProtocol.handler = { _ in (200, data) }
        _ = try await client().today()
        XCTAssertEqual(StubProtocol.lastRequest?.timeoutInterval, 10)
    }

    func testVisibleTabs() {
        let all = ["home", "shelf", "lamp"]
        XCTAssertEqual(lampVisibleTabs(all, shelf: "shelf", showsShelf: false, current: "home"), ["home", "lamp"])
        XCTAssertEqual(lampVisibleTabs(all, shelf: "shelf", showsShelf: false, current: "shelf"), all)
        XCTAssertEqual(lampVisibleTabs(all, shelf: "shelf", showsShelf: true, current: "home"), all)
    }

    // MARK: day model

    func day(_ date: String) -> LampDay {
        let json = #"{"date":"\#(date)","quote":null,"practices":[],"practiceDone":0,"practiceTotal":0,"tasks":[],"focusTask":null}"#
        return try! JSONDecoder().decode(LampDay.self, from: Data(json.utf8))
    }

    @MainActor func testModelFailedAddReturnsFalseAndSetsError() async {
        let model = LampDayModel { _ in throw LampError.unauthorized }
        let ok = await model.addTask("x")
        XCTAssertFalse(ok)
        guard case .client(.unauthorized)? = model.error else { return XCTFail("\(String(describing: model.error))") }
        XCTAssertNil(model.day)
    }

    @MainActor func testModelSuccessfulAddReplacesDayAndClearsError() async {
        var fail = true
        let model = LampDayModel { _ in
            if fail { throw LampError.server(status: 500, message: nil) }
            return self.day("added")
        }
        await model.refresh()
        XCTAssertNotNil(model.error)
        fail = false
        let ok = await model.addTask("x")
        XCTAssertTrue(ok)
        XCTAssertEqual(model.day?.date, "added")
        XCTAssertNil(model.error)
    }

    @MainActor func testModelRefreshQueuedBehindWriteAppliesAfterIt() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var refreshed = 0
        let model = LampDayModel { op in
            if op == nil { return self.day("refresh") }
            await withCheckedContinuation { release = $0; signal.yield() }
            return self.day("write")
        }
        model.onRefreshed = { refreshed += 1 }
        let write = Task { await model.send(.toggleTask(id: 1), key: "t1") }
        var it = running.makeAsyncIterator()
        await it.next()  // the write is in flight
        let refresh = Task { await model.refresh() }
        while model.pending < 2 { await Task.yield() }  // the refresh is queued behind it
        XCTAssertNil(model.day)
        release?.resume()
        _ = await write.value
        await refresh.value
        XCTAssertEqual(model.day?.date, "refresh")
        XCTAssertEqual(refreshed, 1)
        XCTAssertEqual(model.pending, 0)
    }
    @MainActor func testModelSnapshotIsCurrentOnEveryChange() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var fail = false
        var snaps: [LampDayModel.Snapshot] = []
        let model = LampDayModel { op in
            if fail { throw LampError.unauthorized }
            if op == nil { return self.day("refresh") }
            await withCheckedContinuation { release = $0; signal.yield() }
            return self.day("write")
        }
        model.onChange = { s in
            XCTAssertEqual(s.day?.date, model.day?.date)
            XCTAssertEqual(String(describing: s.error), String(describing: model.error))
            XCTAssertEqual(s.busy, model.busy)
            XCTAssertEqual(s.pending, model.pending)
            snaps.append(s)
        }
        await model.refresh()  // success
        XCTAssertEqual(snaps.last?.day?.date, "refresh")
        XCTAssertNil(snaps.last?.error)
        XCTAssertEqual(snaps.last?.busy, false)
        XCTAssertEqual(snaps.last?.pending, 0)

        let write = Task { await model.send(.toggleTask(id: 1), key: "t1") }  // queued job
        var it = running.makeAsyncIterator()
        await it.next()
        let refresh = Task { await model.refresh() }
        while model.pending < 2 { await Task.yield() }
        XCTAssertEqual(snaps.last?.pending, 2)
        XCTAssertEqual(snaps.last?.busy, true)
        release?.resume()
        _ = await write.value
        await refresh.value
        XCTAssertEqual(snaps.last?.pending, 0)

        fail = true
        await model.refresh()  // failure
        guard case .client(.unauthorized)? = snaps.last?.error else { return XCTFail("\(snaps)") }
        XCTAssertEqual(snaps.last?.busy, false)
        XCTAssertEqual(snaps.last?.day?.date, "refresh")
    }

    @MainActor func testModelSameTitleAddWhileFirstInFlightWritesOnce() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var writes = 0
        let model = LampDayModel { op in
            writes += 1
            if writes == 1 { await withCheckedContinuation { release = $0; signal.yield() } }
            return self.day("added")
        }
        let first = Task { await model.addTask("milk") }
        var it = running.makeAsyncIterator()
        await it.next()  // the first add is in flight
        let second = Task { await model.addTask("milk") }
        for _ in 0..<20 { await Task.yield() }
        release?.resume()
        let ok = await first.value, again = await second.value
        XCTAssertTrue(ok)
        XCTAssertFalse(again)
        XCTAssertEqual(writes, 1)
    }

    @MainActor func testModelNotConfiguredFlowsThroughModel() async {
        var last: LampDayModel.Snapshot?
        let model = LampDayModel { _ in throw LampFailure.notConfigured }
        model.onChange = { last = $0 }
        await model.refresh()
        guard case .notConfigured? = model.error, case .notConfigured? = last?.error else { return XCTFail() }
        _ = await model.send(.toggleTask(id: 1), key: "t1")
        guard case .notConfigured? = last?.error else { return XCTFail() }
        let ok = await model.addTask("x")
        XCTAssertFalse(ok)
        guard case .notConfigured? = model.error else { return XCTFail() }
    }

    // MARK: card rules

    func task(_ id: Int, done: Bool = false, horizon: String? = nil, waitingOn: String? = nil,
              items: [(String, Bool)] = []) -> LampTask {
        let dict: [String: Any] = [
            "id": id, "title": "t\(id)", "done": done, "starred": false,
            "horizon": horizon ?? NSNull(), "waitingOn": waitingOn ?? NSNull(),
            "items": items.enumerated().map { ["id": $0.offset, "text": $0.element.0, "done": $0.element.1] },
        ]
        return try! JSONDecoder().decode(LampTask.self, from: JSONSerialization.data(withJSONObject: dict))
    }

    func testListsWithoutFocusTask() {
        let tasks = [task(1, horizon: "inbox"), task(2, done: true), task(3), task(4, done: true), task(5)]
        let l = lampLists(tasks, focusTaskId: nil)
        XCTAssertEqual(l.current?.id, 3)
        XCTAssertEqual(l.pad.map(\.id), [2, 4, 5])
        XCTAssertEqual(l.inbox.map(\.id), [1])
        XCTAssertNil(lampLists([], focusTaskId: nil).current)
        XCTAssertNil(lampLists([task(1, done: true), task(2, horizon: "inbox")], focusTaskId: nil).current)
    }

    func testListsWithFocusTask() {
        let tasks = [task(1), task(2), task(3, horizon: "inbox"), task(4, horizon: "inbox")]
        let l = lampLists(tasks, focusTaskId: 2)
        XCTAssertNil(l.current)
        XCTAssertEqual(l.pad.map(\.id), [1])  // the former top task moves to the pad
        XCTAssertEqual(l.inbox.map(\.id), [3, 4])
        XCTAssertEqual(lampLists(tasks, focusTaskId: 3).inbox.map(\.id), [4])
    }

    func testSubLine() {
        let items = [("eggs", true), ("buy milk", false)]
        XCTAssertNil(lampSubLine(task(1, done: true, horizon: "waiting", waitingOn: "Anna", items: items)))
        XCTAssertEqual(lampSubLine(task(1, horizon: "waiting", waitingOn: "Anna", items: items)), "follow up with Anna")
        XCTAssertEqual(lampSubLine(task(1, horizon: "waiting", items: items)), "next: buy milk")
        XCTAssertEqual(lampSubLine(task(1, horizon: "week", waitingOn: "Anna", items: items)), "next: buy milk")
        XCTAssertNil(lampSubLine(task(1, items: [("eggs", true)])))
    }

    func testDue() {
        func check(_ iso: String, _ today: String, _ text: String, _ state: LampDueState,
                   line: UInt = #line) {
            let due = lampDue(iso, today: today)
            XCTAssertEqual(due.text, text, line: line)
            XCTAssertEqual(due.state, state, line: line)
        }
        check("2026-12-27", "2026-12-28", "late", .late)
        check("2026-12-28", "2026-12-28", "today", .today)
        check("2026-12-29", "2026-12-28", "tomorrow", .tomorrow)
        check("2027-01-05", "2026-12-28", "Jan 5", .later)
        check("2027-01-01", "2026-12-31", "tomorrow", .tomorrow)
        check("soon", "2026-12-28", "soon", .later)
        check("", "2026-12-28", "", .later)
    }

    func testISODateIsTheLocalDay() {
        var c = DateComponents(year: 2026, month: 3, day: 5, hour: 0, minute: 30)
        let cal = Calendar(identifier: .gregorian)
        XCTAssertEqual(lampISODate(cal.date(from: c)!), "2026-03-05")
        c.hour = 23
        XCTAssertEqual(lampISODate(cal.date(from: c)!), "2026-03-05")
    }

    func testLink() {
        XCTAssertEqual(lampLink("see https://a.hu/x).")?.absoluteString, "https://a.hu/x")
        XCTAssertEqual(lampLink("http://a.hu")?.absoluteString, "http://a.hu")
        for text in ["javascript:alert(1)", "file:///etc", "https://.", "", nil] {
            XCTAssertNil(lampLink(text), text ?? "nil")
        }
    }

    func testFaceLine() {
        let before = "If my life was a movie, what would the audience be screaming right now?"
        func line(_ focusing: Bool, _ blocks: Int?, pending: Bool = false) -> String? {
            lampFaceLine(isFocusing: focusing, blocksToday: blocks, blockPending: pending)
        }
        XCTAssertEqual(line(true, nil), "Don't half-ass it.")
        XCTAssertEqual(line(true, 0, pending: true), "Don't half-ass it.")
        XCTAssertEqual(line(false, 0), before)
        XCTAssertNil(line(false, 0, pending: true))
        XCTAssertNil(line(false, 1))
        XCTAssertNil(line(false, nil))
    }

    func testRestartOffer() {
        var r = LampRestartOffer()
        r.ended(start: t0, end: t0.addingTimeInterval(59), taskId: 1)
        XCTAssertNil(r.offer)
        r.ended(start: t0, end: t0.addingTimeInterval(60), taskId: nil)
        XCTAssertNil(r.offer)
        r.ended(start: t0, end: t0.addingTimeInterval(60), taskId: 1)
        XCTAssertEqual(r.offer, .init(taskId: 1, blockStart: t0))
        r.ended(start: t0, end: t0.addingTimeInterval(360), taskId: 2)
        XCTAssertEqual(r.offer?.taskId, 1)
        r.running()
        XCTAssertNil(r.offer)
        r.ended(start: t0, end: t0.addingTimeInterval(360), taskId: 1)
        r.sent()
        XCTAssertNil(r.offer)
        r.running()
        r.ended(start: t0, end: t0.addingTimeInterval(660), taskId: 1)  // extended after the note was sent
        XCTAssertNil(r.offer)
        let later = t0.addingTimeInterval(3600)
        r.ended(start: later, end: later.addingTimeInterval(60), taskId: 3)
        XCTAssertEqual(r.offer, .init(taskId: 3, blockStart: later))
    }

    func testRestartSentAfterTheBlockRunsAgain() {
        var r = LampRestartOffer()
        r.ended(start: t0, end: t0.addingTimeInterval(60), taskId: 1)
        r.running()  // extended while the send was in flight
        r.sent()
        r.ended(start: t0, end: t0.addingTimeInterval(360), taskId: 1)
        XCTAssertNil(r.offer)
    }

    @MainActor func phases(_ cell: Cell, _ log: Phases, ended: @escaping (Date, Date) -> Void,
                           add: @escaping () throws -> Void = {}) -> (LampFocusBank, LampFocusPhases) {
        let bank = bank(cell, add: { _, _ in try add() })
        return (bank, LampFocusPhases(bank: bank, now: { log.now }, length: { 1500 }, publish: { _ in },
                                      banked: { _ in }, ended: ended))
    }

    @MainActor func testPhasesReportEndedOnceAndAgainAfterAnExtension() async {
        let log = Phases(t0.addingTimeInterval(1500))
        var ends: [[Date]] = []
        let (bank, phases) = phases(running(), log) { ends.append([$0, $1]) }
        await phases.tick()?.value
        phases.tick()
        XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(1500)]])
        XCTAssertTrue(bank.extend(length: 1500, now: log.now))
        phases.tick()
        log.now = t0.addingTimeInterval(1800)
        await phases.tick()?.value
        log.now = t0.addingTimeInterval(1820)
        await phases.tick()?.value
        XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(1500)], [t0, t0.addingTimeInterval(1800)]])
    }

    @MainActor func testPhasesReportEndedOnDueWhenTheWindowWasSkipped() async {
        let log = Phases(t0)
        var ends: [[Date]] = []
        let (_, phases) = phases(running(), log, ended: { ends.append([$0, $1]) }, add: { throw Boom() })
        phases.tick()
        XCTAssertTrue(ends.isEmpty)
        log.now = t0.addingTimeInterval(5000)
        await phases.tick()?.value
        await phases.tick()?.value  // the bank failed, so the block is still due
        XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(1500)]])
    }

    @MainActor func testPhasesStopReportsARunningBlockOnce() async {
        let log = Phases(t0)
        var ends: [[Date]] = []
        let (_, phases) = phases(running(), log) { ends.append([$0, $1]) }
        phases.tick()
        log.now = t0.addingTimeInterval(90)
        _ = await phases.stop()
        await phases.tick()?.value
        XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(90)]])
    }

    @MainActor func testPhasesStopDoesNotReportAnEndedBlockAgain() async {
        let log = Phases(t0.addingTimeInterval(1500))
        var ends: [[Date]] = []
        let (_, phases) = phases(running(), log) { ends.append([$0, $1]) }
        await phases.tick()?.value
        let banked = await phases.stop()
        await phases.tick()?.value
        XCTAssertTrue(banked)
        XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(1500)]])
    }

    @MainActor func testPhasesStopPastAnUntickedEndReportsThePlannedEndOnce() async {
        for fails in [false, true] {
            let log = Phases(t0)
            var ends: [[Date]] = []
            let (_, phases) = phases(running(), log, ended: { ends.append([$0, $1]) },
                                     add: { if fails { throw Boom() } })
            phases.tick()
            log.now = t0.addingTimeInterval(1505)
            let banked = await phases.stop()
            await phases.tick()?.value
            XCTAssertEqual(banked, !fails)
            XCTAssertEqual(ends, [[t0, t0.addingTimeInterval(1500)]], "fails: \(fails)")
        }
    }

    func testDeleteAndRestartNoteEncoding() throws {
        let delete = try encoded(.deleteTask(id: 7))
        XCTAssertEqual(delete as NSDictionary, ["op": "deleteTask", "id": 7] as NSDictionary)
        let start = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        let item = try encoded(.addTaskItem(taskId: 7, text: "x", blockStart: start))
        XCTAssertEqual(item as NSDictionary, ["op": "addTaskItem", "taskId": 7, "text": "x",
                                              "clientKey": "2026-12-28T10:00:00.000Z"] as NSDictionary)
    }

    func testDecodeFocusStats() throws {
        func day(_ extra: String) throws -> LampDay {
            let json = #"{"date":"d","quote":null,"practices":[],"practiceDone":0,"practiceTotal":0,"tasks":[],"focusTask":null\#(extra)}"#
            return try JSONDecoder().decode(LampDay.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try day(#","focus":{"today":2,"streak":4,"more":1}"#).focus, LampFocusStats(today: 2, streak: 4))
        XCTAssertNil(try day("").focus)
    }

    // MARK: restart note

    @MainActor final class Server {
        var taskId: Int? = 1
        var focusing = false
        var answer: Bool? = true
        var sent: [LampOp] = []
        var onRefresh: () -> Void = {}
        var onSend: () async -> Void = {}
        lazy var note = LampRestartNote(
            refresh: { self.onRefresh() }, focusTaskId: { self.taskId }, isFocusing: { self.focusing },
            send: { self.sent.append($0); await self.onSend(); return self.answer })
    }

    @MainActor func block(_ server: Server, at offset: TimeInterval = 0) async {
        let start = t0.addingTimeInterval(offset)
        await server.note.blockEnded(start: start, end: start.addingTimeInterval(60))
    }

    @MainActor func testRestartNoteKeepsOfferAndTextOnFailureAndClearsBothOnSuccess() async {
        let server = Server()
        await block(server)
        server.note.draft = " call Anna "
        server.answer = false
        await server.note.sendDraft()
        XCTAssertEqual(server.note.offer, .init(taskId: 1, blockStart: t0))
        XCTAssertEqual(server.note.draft, " call Anna ")
        server.answer = true
        await server.note.sendDraft()
        XCTAssertNil(server.note.offer)
        XCTAssertEqual(server.note.draft, "")
        XCTAssertEqual(server.sent.last, .addTaskItem(taskId: 1, text: "call Anna", blockStart: t0))
    }

    @MainActor func testRestartNoteNewOfferClearsTheOldDraft() async {
        let server = Server()
        await block(server)
        server.note.draft = "old"
        server.note.running()
        XCTAssertEqual(server.note.draft, "old")
        await block(server, at: 3600)
        XCTAssertEqual(server.note.draft, "")
    }

    @MainActor func testRestartNoteLateAnswerLeavesANewerOfferAlone() async {
        let server = Server()
        await block(server)
        server.note.draft = "old"
        server.onSend = {
            await self.block(server, at: 3600)
            server.note.draft = "new"
        }
        await server.note.sendDraft()
        XCTAssertEqual(server.note.offer, .init(taskId: 1, blockStart: t0.addingTimeInterval(3600)))
        XCTAssertEqual(server.note.draft, "new")
    }

    @MainActor func testRestartNoteNoOfferWhenFocusRestartsDuringTheRefresh() async {
        let server = Server()
        server.onRefresh = { server.focusing = true }
        await block(server)
        XCTAssertNil(server.note.offer)
    }

    @MainActor func testRestartNoteTextFitsTheServerLimit() async {
        XCTAssertEqual(lampNoteText(String(repeating: "\u{1F600}", count: 200)), String(repeating: "\u{1F600}", count: 100))
        XCTAssertEqual(lampNoteText("a" + String(repeating: "\u{1F600}", count: 200)).utf16.count, 199)
        XCTAssertEqual(lampNoteText(" " + String(repeating: "a", count: 201)), String(repeating: "a", count: 200))
        let server = Server()
        await block(server)
        server.note.draft = String(repeating: "\u{1F600}", count: 200)
        await server.note.sendDraft()
        XCTAssertEqual(server.sent, [.addTaskItem(taskId: 1, text: String(repeating: "\u{1F600}", count: 100), blockStart: t0)])
    }

    @MainActor func testRestartNoteDeletedTaskDropsTheOffer() async {
        let server = Server()
        await block(server)
        server.note.taskDeleted(2)
        XCTAssertNotNil(server.note.offer)
        server.note.taskDeleted(1)
        XCTAssertNil(server.note.offer)
        server.note.running()  // the same block, extended
        await block(server)  // it ends again with a stale id
        XCTAssertNil(server.note.offer)
    }

    @MainActor func testRestartNoteTaskDeletedDuringTheRefreshGetsNoOffer() async {
        let server = Server()
        server.onRefresh = { server.note.taskDeleted(1) }
        await block(server)
        XCTAssertNil(server.note.offer)
        server.onRefresh = {}
        server.note.running()
        await block(server)
        XCTAssertNil(server.note.offer)
    }

    @MainActor func testRestartNoteReadsTheTaskBeforeTheOutboxIsDelivered() async {
        var taskId = 1
        let model = LampDayModel { op in
            if op != nil { taskId = 2 }
            return self.focusDay(taskId)
        }
        var release: CheckedContinuation<Void, Never>?
        model.onRefreshed = { await withCheckedContinuation { release = $0 } }  // delivering the outbox
        let note = LampRestartNote(
            refresh: { await model.fetch() }, focusTaskId: { model.day?.focusTask?.id },
            isFocusing: { false }, send: { await model.send($0) })
        let ended = Task { await note.blockEnded(start: self.t0, end: self.t0.addingTimeInterval(60)) }
        while model.day == nil { await Task.yield() }
        let refresh = Task { await model.refresh() }
        while release == nil { await Task.yield() }
        _ = await model.send(.setFocusTask(id: 2))
        release?.resume()
        release = nil
        await ended.value
        await refresh.value
        XCTAssertEqual(note.offer?.taskId, 1)
    }

    // MARK: refresh and reload

    @MainActor func testModelSecondRefreshCallerGetsTheNewDay() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var requests = 0
        let model = LampDayModel { _ in
            requests += 1
            await withCheckedContinuation { release = $0; signal.yield() }
            return self.day("new")
        }
        let first = Task { await model.refresh() }
        var it = running.makeAsyncIterator()
        await it.next()
        let second = Task { () -> String? in await model.refresh(); return model.day?.date }
        for _ in 0..<20 { await Task.yield() }
        release?.resume()
        let seen = await second.value
        await first.value
        XCTAssertEqual(seen, "new")
        XCTAssertEqual(requests, 1)
    }

    @MainActor func testModelReloadRequestsAgainWhileARefreshIsOpen() async {
        let (running, signal) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        var requests = 0
        let model = LampDayModel { _ in
            requests += 1
            if requests > 1 { return self.day("new count") }
            await withCheckedContinuation { release = $0; signal.yield() }
            return self.day("old count")
        }
        let refresh = Task { await model.refresh() }
        var it = running.makeAsyncIterator()
        await it.next()
        let reload = Task { await model.reload() }
        while model.pending < 2 { await Task.yield() }
        release?.resume()
        await refresh.value
        await reload.value
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.day?.date, "new count")
    }

    @MainActor func testModelReloadFromOnRefreshedDoesNotDeadlock() async {
        var requests = 0
        var reloaded = false
        let model = LampDayModel { _ in requests += 1; return self.day("d") }
        model.onRefreshed = {
            if !reloaded { reloaded = true; await model.reload() }
        }
        await model.refresh()
        XCTAssertEqual(requests, 2)
    }

    func testOutboxFlushSaysWhetherItDelivered() async throws {
        let box = LampFocusOutbox(fileURL: tmpFile())
        let empty = await box.flush { _ in }
        XCTAssertFalse(empty)
        try await box.add(start: t0, end: t0.addingTimeInterval(60))
        let failed = await box.flush { _ in throw LampError.unauthorized }
        XCTAssertFalse(failed)
        let delivered = await box.flush { _ in }
        XCTAssertTrue(delivered)
    }
}
