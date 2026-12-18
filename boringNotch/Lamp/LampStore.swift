import Defaults
import Foundation

enum LampFailure {
    case notConfigured
    case client(LampError)
}

/// The per-second value lives apart so only the views showing it redraw each second.
@MainActor
final class LampClock: ObservableObject {
    @Published fileprivate(set) var remaining: TimeInterval?
    var text: String {
        let s = Int((remaining ?? 0).rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

@MainActor
final class LampStore: ObservableObject {
    static let shared = LampStore()
    static let lengths = [15, 25, 45, 50]

    @Published var day: LampDay?
    @Published var error: LampFailure?
    @Published var busy = false
    @Published private(set) var isFocusing = false
    let clock = LampClock()
    /// Finished focus blocks not yet accepted by The Lamp, shown so a stuck one is never silent.
    @Published private(set) var unsynced = 0
    /// Set when Start could not bank the ended block; Start stays enabled so a retry re-banks.
    @Published private(set) var focusError: String?

    private let outbox = LampFocusOutbox()
    private lazy var bank = LampFocusBank(
        read: { Defaults[.lampFocusStartedAt] },
        write: { Defaults[.lampFocusStartedAt] = $0 },
        add: { [outbox] s, e in try await outbox.add(start: s, end: e) })
    private var gate = LampRequestGate()
    private var refreshTimer: Timer?
    private var focusTimer: Timer?

    private init() {
        tickFocus()
        Task { await flushOutbox() }
    }

    private func makeClient() -> LampClient? {
        guard let token = LampKeychain.read(), !token.isEmpty,
              let url = URL(string: Defaults[.lampBaseURL]), url.scheme?.hasPrefix("http") == true, url.host != nil
        else { return nil }
        return LampClient(baseURL: url, token: token)
    }

    // MARK: Day

    func refresh() async {
        guard let client = makeClient() else { error = .notConfigured; return }
        guard let n = gate.begin(nil) else { return }
        busy = true
        defer { busy = false }
        do {
            let fresh = try await client.today()
            settle(n, fresh)
            await flushOutbox()
        } catch let e as LampError { settle(n, failure: e) } catch {}
    }

    /// Applies a response only if it is the newest; a stale success refreshes instead.
    private func settle(_ n: Int, _ fresh: LampDay? = nil, failure: LampError? = nil) {
        let o = gate.outcome(n, succeeded: failure == nil)
        if o.apply {
            if let failure { error = .client(failure) } else { day = fresh; error = nil }
        }
        if o.refresh { Task { await refresh() } }
    }

    private func send(_ op: LampOp, key: String? = nil) async {
        guard let client = makeClient() else { error = .notConfigured; return }
        guard let n = gate.begin(key) else { return }  // same item still in flight: ignore the click
        defer { gate.end(key) }
        busy = true
        defer { busy = false }
        do {
            let fresh = try await client.send(op)
            settle(n, fresh)
        } catch let e as LampError { settle(n, failure: e) } catch {}
    }

    func toggleTask(_ id: Int) async { await send(.toggleTask(id: id), key: "t\(id)") }
    func togglePractice(_ id: Int) async { await send(.togglePractice(id: id), key: "p\(id)") }

    /// Returns true on success so the caller can clear its field.
    func addTask(_ title: String) async -> Bool {
        await send(.addTask(title: title))
        return error == nil
    }

    func startVisible() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await LampStore.shared.refresh() }
        }
        Task { await refresh() }
    }

    func stopVisible() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: Focus

    private var length: TimeInterval { TimeInterval(Defaults[.lampFocusMinutes]) * 60 }

    func startFocus() {
        Task {
            switch await bank.begin(length: length) {
            case .started: focusError = nil; tickFocus()
            case .bankFailed: focusError = "Couldn't save the last focus block — check disk space, then try Start again"
            case .running: break
            }
        }
    }

    func stopFocus() {
        Defaults[.lampFocusStartedAt] = nil
        tickFocus()
    }

    private func tickFocus() {
        guard let start = Defaults[.lampFocusStartedAt] else {
            clock.remaining = nil
            isFocusing = false
            focusTimer?.invalidate()
            focusTimer = nil
            return
        }
        let end = start.addingTimeInterval(length)
        if Date() >= end {
            clock.remaining = nil
            isFocusing = false
            focusTimer?.invalidate()
            focusTimer = nil
            // The bank adds to the outbox before forgetting the start, so a failed disk write
            // leaves the block to be banked again at the next launch instead of losing it.
            Task { if await bank.bankEnded(length: length) { await flushOutbox() } }
            return
        }
        clock.remaining = end.timeIntervalSinceNow
        isFocusing = true
        if focusTimer == nil {
            focusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in LampStore.shared.tickFocus() }
            }
        }
    }

    private func flushOutbox() async {
        unsynced = await outbox.pending.count
        guard let client = makeClient() else { return }
        await outbox.flush { op in _ = try await client.send(op) }
        unsynced = await outbox.pending.count
    }
}
