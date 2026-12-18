import Defaults
import Foundation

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

    @Published private(set) var day: LampDay?
    @Published private(set) var error: LampFailure?
    @Published private(set) var busy = false
    /// Requests waiting or running; the tab shows "waiting…" while one is queued behind another.
    @Published private(set) var pending = 0
    @Published private(set) var isFocusing = false
    let clock = LampClock()
    /// Finished focus blocks not yet accepted by The Lamp, shown so a stuck one is never silent.
    @Published private(set) var unsynced = 0
    /// Set when an ended block could not be banked; Start stays enabled so a retry re-banks.
    @Published private(set) var focusError: String?

    private let outbox = LampFocusOutbox()
    private lazy var bank = LampFocusBank(
        read: { Defaults[.lampFocusStartedAt].map { ($0, Defaults[.lampFocusEndsAt]) } },
        write: { Defaults[.lampFocusStartedAt] = $0?.start; Defaults[.lampFocusEndsAt] = $0?.end },
        add: { [outbox] s, e in try await outbox.add(start: s, end: e) })
    private lazy var model = LampDayModel { [unowned self] op in
        guard let client = makeClient() else { throw LampFailure.notConfigured }
        if let op { return try await client.send(op) }
        return try await client.today()
    }
    private var refreshTimer: Timer?
    private var focusTimer: Timer?

    private init() {
        model.onChange = { [unowned self] s in
            day = s.day; error = s.error; busy = s.busy; pending = s.pending
        }
        model.onRefreshed = { [unowned self] in await flushOutbox() }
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
        await model.refresh()
    }

    func toggleTask(_ id: Int) async {
        await model.send(.toggleTask(id: id), key: "t\(id)")
    }

    func togglePractice(_ id: Int) async {
        await model.send(.togglePractice(id: id), key: "p\(id)")
    }

    /// True only when this add succeeded, so the caller clears its field only then.
    func addTask(_ title: String) async -> Bool {
        return await model.addTask(title)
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

    private static let bankFailedMessage = "Couldn't save the last focus block — check disk space, then try Start again"

    func startFocus() {
        Task {
            switch await bank.begin(length: length) {
            case .started: focusError = nil; tickFocus()
            case .bankFailed: focusError = Self.bankFailedMessage
            case .running: break
            }
        }
    }

    /// A block that has already ended is banked, not thrown away.
    func stopFocus() {
        Task {
            let banked = await bank.stop(length: length)
            focusError = bank.failed ? Self.bankFailedMessage : nil
            if banked { await flushOutbox() }
            tickFocus()
        }
    }

    private func tickFocus() {
        guard let end = bank.saved(length: length)?.end else {
            clock.remaining = nil
            isFocusing = false
            focusTimer?.invalidate()
            focusTimer = nil
            return
        }
        if Date() >= end {
            clock.remaining = nil
            isFocusing = false
            focusTimer?.invalidate()
            focusTimer = nil
            // The bank adds to the outbox before forgetting the start, so a failed disk write
            // leaves the block to be banked again at the next launch instead of losing it.
            Task {
                let banked = await bank.bankEnded(length: length)
                focusError = bank.failed ? Self.bankFailedMessage : nil
                if banked { await flushOutbox() }
            }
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
