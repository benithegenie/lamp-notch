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
    /// Kept here because the notch closes when the pointer leaves.
    @Published var restartDraft = ""
    private var restartOffer = LampRestartOffer()
    /// The block the draft was typed for.
    private var draftBlock: Date?
    private var refreshing: Task<Void, Never>?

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
        refresh: {},  // done in `ended`, which needs the answer before it offers
        banked: { [unowned self] banked in
            focusError = bank.failed ? Self.bankFailedMessage : nil
            if banked { await flushOutbox(); await refresh() }  // for the block count
        },
        ended: { [unowned self] start, end in Task { await blockEnded(start: start, end: end) } })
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

    /// Callers during a refresh wait for it: the model answers a duplicate at once, with the old day.
    func refresh() async {
        if let refreshing { return await refreshing.value }
        let task = Task { await model.refresh() }
        refreshing = task
        await task.value
        refreshing = nil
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
        await model.send(.deleteTask(id: id), key: "d\(id)")
    }

    func openLamp() {
        guard let url = URL(string: Defaults[.lampBaseURL]),
              url.scheme == "http" || url.scheme == "https", url.host != nil else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Restart note

    private func blockEnded(start: Date, end: Date) async {
        await refresh()
        guard !isFocusing else { return }  // extended, or the next block started, during the refresh
        restartOffer.ended(start: start, end: end, taskId: day?.focusTask?.id)
        publishRestart()
    }

    private func publishRestart() {
        let offer = restartOffer.offer
        if let offer, offer.blockStart != draftBlock {
            draftBlock = offer.blockStart
            restartDraft = ""
        }
        if restart != offer { restart = offer }
    }

    /// A failed send keeps the offer and the text.
    func sendRestart() async {
        let text = restartDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let offer = restart, !text.isEmpty else { return }
        let op = LampOp.addTaskItem(taskId: offer.taskId, text: String(text.prefix(200)), blockStart: offer.blockStart)
        guard await model.send(op, key: "restart") == true else { return }
        // A newer block's offer may have arrived while this was in flight.
        guard restartOffer.offer == nil || restartOffer.offer == offer else { return }
        restartOffer.sent()
        if draftBlock == offer.blockStart { restartDraft = "" }
        publishRestart()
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
            if let running { Task { await blockEnded(start: running.start, end: min(now, running.end)) } }
            if banked { await flushOutbox(); await refresh() }  // for the block count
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
            restartOffer.running()
            publishRestart()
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
        await outbox.flush { op in _ = try await client.send(op) }
        await countUnsynced()
    }

    private func countUnsynced() async {
        let count = await outbox.pending.count
        if unsynced != count { unsynced = count }
    }
}
