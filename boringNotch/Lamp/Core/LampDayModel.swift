import Foundation

public enum LampFailure: Error {
    case notConfigured
    case client(LampError)
}

/// The day, its error and the one-at-a-time request queue. The network is a closure
/// (nil op = GET) so tests can stub it; `onChange` fires on every change for the app to publish.
@MainActor
public final class LampDayModel {
    public struct Snapshot {
        public let day: LampDay?
        public let error: LampFailure?
        public let busy: Bool
        public let pending: Int
    }

    public private(set) var day: LampDay? { didSet { changed() } }
    public private(set) var error: LampFailure? { didSet { changed() } }
    public private(set) var busy = false { didSet { changed() } }
    public var pending: Int { serial.pending }
    public var onChange: ((Snapshot) -> Void)? {
        didSet { serial.onChange = { [weak self] in self?.changed() } }
    }
    /// Runs after every successful refresh (the app flushes its focus outbox there).
    public var onRefreshed: (() async -> Void)?

    private let network: @MainActor (LampOp?) async throws -> LampDay
    private let serial = LampSerial()
    private var fetching: Task<Bool, Never>?
    /// The newest focus choice not yet answered.
    private var queuedFocus: (tapped: Int, target: Int?, number: Int)?
    private var focusChoices = 0

    private func changed() {
        onChange?(Snapshot(day: day, error: error, busy: busy, pending: pending))
    }

    public init(network: @escaping @MainActor (LampOp?) async throws -> LampDay) {
        self.network = network
    }

    /// The GET alone, returning once the day is set. Callers during one wait for it, so none
    /// returns with the old day.
    @discardableResult
    public func fetch() async -> Bool {
        if let fetching { return await fetching.value }
        let task = Task { () -> Bool in
            defer { self.fetching = nil }
            return await self.apply(nil, key: nil) == true
        }
        fetching = task
        return await task.value
    }

    public func refresh() async {
        if await fetch() { await onRefreshed?() }
    }

    /// Always queues a new GET and never joins a running refresh, whose answer may predate a write
    /// made elsewhere; so it is also safe to call from `onRefreshed`.
    public func reload() async {
        if await apply(nil, key: nil) == true { await onRefreshed?() }
    }

    /// nil when the same item is already queued (a double-click), else whether the write succeeded.
    @discardableResult
    public func send(_ op: LampOp, key: String? = nil) async -> Bool? {
        await apply(op, key: key)
    }

    /// Selects the task, or clears it if it already is the choice. Only a repeat of the newest
    /// unanswered choice is a double-click (nil); any other one is sent after those before it.
    @discardableResult
    public func chooseFocus(_ id: Int) async -> Bool? {
        if queuedFocus?.tapped == id { return nil }
        let target = lampFocusChoice(tapped: id, current: queuedFocus.map { $0.target } ?? day?.focusTask?.id)
        focusChoices += 1
        let number = focusChoices
        queuedFocus = (id, target, number)
        defer { if queuedFocus?.number == number { queuedFocus = nil } }
        return await send(.setFocusTask(id: target))
    }

    /// True only when this add succeeded, so the caller clears its field only then. The same
    /// title already queued or in flight is ignored (Enter pressed twice).
    public func addTask(_ title: String) async -> Bool {
        await send(.addTask(title: title), key: "add:\(title)") == true
    }

    private func apply(_ op: LampOp?, key: String?) async -> Bool? {
        await serial.run(key: key) { () -> Bool in
            self.busy = true
            defer { self.busy = false }
            do { self.day = try await self.network(op); self.error = nil; return true }
            catch let e as LampError { self.error = .client(e); return false }
            catch let f as LampFailure { self.error = f; return false }
            catch { return false }
        }
    }
}
