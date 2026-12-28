import AppKit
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
    /// The block is over but can still be extended; it is not banked yet.
    @Published private(set) var isFocusEnded = false
    let clock = LampClock()
    /// Finished focus blocks not yet accepted by The Lamp, shown so a stuck one is never silent.
    @Published private(set) var unsynced = 0
    /// Set when an ended block could not be banked; Start stays enabled so a retry re-banks.
    @Published private(set) var focusError: String?
    /// The "Next time start with…" offer.
    @Published private(set) var restart: LampRestartOffer.Offer?
    @Published var restartDraft = "" {
        didSet { if note.draft != restartDraft { note.draft = restartDraft } }
    }
    private lazy var note = LampRestartNote(
        refresh: { [unowned self] in await refresh() },
        focusTaskId: { [unowned self] in day?.focusTask?.id },
        isFocusing: { [unowned self] in isFocusing },
        send: { [unowned self] op in await model.send(op, key: "restart") })

    private let outbox = LampFocusOutbox()
    private lazy var bank = LampFocusBank(
        read: { Defaults[.lampFocusStartedAt].map { ($0, Defaults[.lampFocusEndsAt], Defaults[.lampFocusPlannedEnd]) } },
        write: {
            Defaults[.lampFocusStartedAt] = $0?.start
            Defaults[.lampFocusEndsAt] = $0?.end
            Defaults[.lampFocusPlannedEnd] = $0?.planned
        },
        add: { [outbox] s, e in try await outbox.add(start: s, end: e) })
    private lazy var phases = LampFocusPhases(
        bank: bank, now: { Date() }, length: { [unowned self] in length },
        publish: { [unowned self] in show($0) },
        banked: { [unowned self] banked in
            focusError = bank.failed ? Self.bankFailedMessage : nil
            if banked { await flushOutbox() }
        },
        ended: { [unowned self] start, end in Task { await note.blockEnded(start: start, end: end) } })
    private lazy var model = LampDayModel { [unowned self] op in
        guard let client = makeClient() else { throw LampFailure.notConfigured }
        if let op { return try await client.send(op) }
        return try await client.today()
    }
    private var refreshTimer: Timer?
    private var focusTimer: Timer?

    private init() {
        model.onChange = { [unowned self] s in
            if day != s.day { day = s.day }
            if error != nil || s.error != nil { error = s.error }  // not Equatable
            if busy != s.busy { busy = s.busy }
            if pending != s.pending { pending = s.pending }
        }
        model.onRefreshed = { [unowned self] in await flushOutbox() }
        note.onChange = { [unowned self] in
            if restartDraft != note.draft { restartDraft = note.draft }
            if restart != note.offer { restart = note.offer }
        }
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

    /// Picking the current focus task again clears it.
    func setFocusTask(_ id: Int) async {
        await model.chooseFocus(id)
    }

    /// True only when this add succeeded, so the caller clears its field only then.
    func addTask(_ title: String) async -> Bool {
        return await model.addTask(title)
    }

    func deleteTask(_ id: Int) async {
        if await model.send(.deleteTask(id: id), key: "d\(id)") == true { note.taskDeleted(id) }
    }

    func openLamp() {
        guard let url = URL(string: Defaults[.lampBaseURL]),
              url.scheme == "http" || url.scheme == "https", url.host != nil else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Restart note

    func sendRestart() async {
        await note.sendDraft()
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

    private static let bankFailedMessage = "Couldn't save the last focus block — check disk space, then try again"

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
        // Read before bank.stop, which forgets the start. An ended block is reported by the phases.
        let now = Date()
        let running = isFocusing ? bank.saved(length: length) : nil
        Task {
            let banked = await bank.stop(length: length, now: now)
            focusError = bank.failed ? Self.bankFailedMessage : nil
            tickFocus()  // before the flush, so Done closes the peek without waiting for the network
            if let running { Task { await note.blockEnded(start: running.start, end: min(now, running.end)) } }
            if banked { await flushOutbox() }
        }
    }

    func extendFocus() {
        bank.extend(length: length)
        tickFocus()
    }

    private func tickFocus() {
        phases.tick()
    }

    private func show(_ state: LampFocusPhases.State) {
        // @Published notifies on every assignment, and this runs each second.
        if isFocusing != state.isFocusing { isFocusing = state.isFocusing }
        if isFocusEnded != state.isEnded { isFocusEnded = state.isEnded }
        if state.isFocusing {
            note.running()
        }
        if state.ticking {
            clock.remaining = state.remaining
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        guard focusTimer == nil else { return }
        focusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in LampStore.shared.tickFocus() }
        }
    }

    private func stopTimer() {
        clock.remaining = nil
        focusTimer?.invalidate()
        focusTimer = nil
    }

    private func flushOutbox() async {
        await countUnsynced()
        guard let client = makeClient() else { return }
        let delivered = await outbox.flush { op in _ = try await client.send(op) }
        await countUnsynced()
        if delivered { await model.reload() }  // for the block count
    }

    private func countUnsynced() async {
        let count = await outbox.pending.count
        if unsynced != count { unsynced = count }
    }
}
