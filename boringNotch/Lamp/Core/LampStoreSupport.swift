import Foundation

/// Hands a finished focus block to the outbox without losing or clobbering the saved start.
/// The block's end is saved with its start, so a later change of the length setting cannot
/// move it; `length` is used only for a new block, or for a start saved before ends were.
@MainActor
public final class LampFocusBank {
    public typealias Saved = (start: Date, end: Date)
    /// How long after its end a block can still be extended.
    public static let window: TimeInterval = 20
    public static let extra: TimeInterval = 300
    public enum Phase: Equatable { case idle, running(end: Date), ended(end: Date), due }
    private let read: () -> (start: Date, end: Date?)?
    private let write: (Saved?) -> Void
    private let add: (Date, Date) async throws -> Void
    private var inFlight: Task<Bool, Never>?
    /// True while the last attempt to bank an ended block failed, so the app can say so.
    public private(set) var failed = false

    public init(read: @escaping () -> (start: Date, end: Date?)?, write: @escaping (Saved?) -> Void,
                add: @escaping (Date, Date) async throws -> Void) {
        self.read = read
        self.write = write
        self.add = add
    }

    public func saved(length: TimeInterval) -> Saved? {
        guard let s = read() else { return nil }
        return (s.start, s.end ?? s.start.addingTimeInterval(length))
    }

    public func phase(length: TimeInterval, now: Date = Date()) -> Phase {
        guard let end = saved(length: length)?.end else { return .idle }
        if now < end { return .running(end: end) }
        return now < end.addingTimeInterval(Self.window) ? .ended(end: end) : .due
    }

    /// Moves the saved end; refused while banking, or the extension would be lost.
    @discardableResult
    public func extend(length: TimeInterval, now: Date = Date()) -> Bool {
        guard inFlight == nil, let (start, end) = saved(length: length),
              now < end.addingTimeInterval(Self.window) else { return false }
        write((start, end.addingTimeInterval(Self.extra)))
        return true
    }

    /// True when no ended block is left unbanked. The start is cleared only if it is still the
    /// banked one (compare-and-clear); concurrent callers share one add.
    public func bankEnded(length: TimeInterval, now: Date = Date()) async -> Bool {
        if let t = inFlight { return await t.value }
        guard let (start, end) = saved(length: length), now >= end else { failed = false; return true }
        let t = Task { @MainActor () -> Bool in
            do { try await add(start, end) } catch { return false }
            if read()?.start == start { write(nil) }
            return true
        }
        inFlight = t
        let ok = await t.value
        inFlight = nil
        failed = !ok
        return ok
    }

    public enum BeginResult: Equatable { case started, running, bankFailed }

    /// Starts a block, first banking an ended one; refuses if that failed or one is still running.
    public func begin(length: TimeInterval, now: Date = Date()) async -> BeginResult {
        guard await bankEnded(length: length, now: now) else { return .bankFailed }
        if let s = saved(length: length), now < s.end { return .running }
        write((now, now.addingTimeInterval(length)))
        return .started
    }

    /// Stops the block: one that has already ended is banked, not thrown away (false if that
    /// failed, and the start is kept for a retry); one still running is dropped.
    public func stop(length: TimeInterval, now: Date = Date()) async -> Bool {
        guard await bankEnded(length: length, now: now) else { return false }
        if let s = saved(length: length), now < s.end { write(nil) }
        return true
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
