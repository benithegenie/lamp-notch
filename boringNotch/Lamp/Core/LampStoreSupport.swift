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

/// Ignores a repeat of a request that is still in flight and tells which response is the newest.
public struct LampRequestGate {
    private var busy = Set<String>()
    private var seq = 0

    public init() {}

    /// nil when `key` is already in flight; otherwise this request's sequence number.
    public mutating func begin(_ key: String?) -> Int? {
        if let key { guard busy.insert(key).inserted else { return nil } }
        seq += 1
        return seq
    }

    public mutating func end(_ key: String?) { if let key { busy.remove(key) } }

    public func isLatest(_ n: Int) -> Bool { n == seq }

    public struct Outcome: Equatable {
        public let apply: Bool
        public let refresh: Bool
        public init(apply: Bool, refresh: Bool) { self.apply = apply; self.refresh = refresh }
    }

    /// Only the newest response touches `day`/`error`; a stale success asks for a refresh so the
    /// day catches up with the change it made.
    public func outcome(_ n: Int, succeeded: Bool) -> Outcome {
        isLatest(n) ? Outcome(apply: true, refresh: false) : Outcome(apply: false, refresh: succeeded)
    }
}
