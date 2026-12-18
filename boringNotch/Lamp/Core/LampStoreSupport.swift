import Foundation

/// Hands a finished focus block to the outbox without losing or clobbering the saved start.
@MainActor
public final class LampFocusBank {
    private let read: () -> Date?
    private let write: (Date?) -> Void
    private let add: (Date, Date) async throws -> Void
    private var inFlight: Task<Bool, Never>?

    public init(read: @escaping () -> Date?, write: @escaping (Date?) -> Void,
                add: @escaping (Date, Date) async throws -> Void) {
        self.read = read
        self.write = write
        self.add = add
    }

    /// True when no ended block is left unbanked. The start is cleared only if it is still the
    /// banked one (compare-and-clear); concurrent callers share one add.
    public func bankEnded(length: TimeInterval, now: Date = Date()) async -> Bool {
        if let t = inFlight { return await t.value }
        guard let start = read(), now >= start.addingTimeInterval(length) else { return true }
        let end = start.addingTimeInterval(length)
        let t = Task { @MainActor () -> Bool in
            do { try await add(start, end) } catch { return false }
            if read() == start { write(nil) }
            return true
        }
        inFlight = t
        let ok = await t.value
        inFlight = nil
        return ok
    }

    public enum BeginResult: Equatable { case started, running, bankFailed }

    /// Starts a block, first banking an ended one; refuses if that failed or one is still running.
    public func begin(length: TimeInterval, now: Date = Date()) async -> BeginResult {
        guard await bankEnded(length: length, now: now) else { return .bankFailed }
        if let s = read(), now < s.addingTimeInterval(length) { return .running }
        write(now)
        return .started
    }
}

/// Runs requests one at a time, in the order they were asked for, so every response is the
/// newest and can be applied as it is. A request whose key is already waiting or running is
/// ignored (a double-click), and the caller gets nil.
@MainActor
public final class LampSerial {
    private var tail: Task<Void, Never>?
    private var keys = Set<String>()
    /// Jobs waiting or running, so a slow server shows as waiting rather than as dead clicks.
    public private(set) var pending = 0 { didSet { onChange?() } }
    public var onChange: (() -> Void)?

    public init() {}

    public func run<T>(key: String? = nil, _ work: @escaping @MainActor () async -> T) async -> T? {
        if let key { guard keys.insert(key).inserted else { return nil } }
        pending += 1
        let previous = tail
        let job = Task { @MainActor () -> T in
            await previous?.value
            defer { if let key { self.keys.remove(key) }; self.pending -= 1 }
            return await work()
        }
        tail = Task { _ = await job.value }
        return await job.value
    }
}

/// The tabs to show: Shelf only when it is shown, or while it is the current view.
public func lampVisibleTabs<V: Equatable>(_ all: [V], shelf: V, showsShelf: Bool, current: V) -> [V] {
    all.filter { showsShelf || $0 != shelf || current == shelf }
}
