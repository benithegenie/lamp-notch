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

    private func changed() {
        onChange?(Snapshot(day: day, error: error, busy: busy, pending: pending))
    }

    public init(network: @escaping @MainActor (LampOp?) async throws -> LampDay) {
        self.network = network
    }

    public func refresh() async {
        // Requests run one at a time, so this answer is the newest; a refresh already queued covers this one.
        if await apply(nil, key: "refresh") == true { await onRefreshed?() }
    }

    /// nil when the same item is already queued (a double-click), else whether the write succeeded.
    @discardableResult
    public func send(_ op: LampOp, key: String? = nil) async -> Bool? {
        await apply(op, key: key)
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
