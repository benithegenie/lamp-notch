import Foundation

/// Hands a finished focus block to the outbox without losing or clobbering the saved start.
/// The block's end is saved with its start, so a later change of the length setting cannot
/// move it; `length` is used only for a new block, or for a start saved before ends were.
@MainActor
public final class LampFocusBank {
    /// `planned` is the originally chosen end, set only once the block has been extended.
    public typealias Saved = (start: Date, end: Date, planned: Date?)
    /// How long after its end a block can still be extended.
    public static let window: TimeInterval = 20
    public static let extra: TimeInterval = 300
    public enum Phase: Equatable { case idle, running(end: Date), ended(end: Date), due }
    private let read: () -> (start: Date, end: Date?, planned: Date?)?
    private let write: (Saved?) -> Void
    private let add: (Date, Date) async throws -> Void
    private var inFlight: Task<Bool, Never>?
    /// True while the last attempt to bank an ended block failed, so the app can say so.
    public private(set) var failed = false

    public init(read: @escaping () -> (start: Date, end: Date?, planned: Date?)?, write: @escaping (Saved?) -> Void,
                add: @escaping (Date, Date) async throws -> Void) {
        self.read = read
        self.write = write
        self.add = add
    }

    public func saved(length: TimeInterval) -> Saved? {
        guard let s = read() else { return nil }
        return (s.start, s.end ?? s.start.addingTimeInterval(length), s.planned)
    }

    public func phase(length: TimeInterval, now: Date = Date()) -> Phase {
        guard let end = saved(length: length)?.end else { return .idle }
        if now < end { return .running(end: end) }
        return now < end.addingTimeInterval(Self.window) ? .ended(end: end) : .due
    }

    /// Moves the saved end; refused while banking, or the extension would be lost.
    @discardableResult
    public func extend(length: TimeInterval, now: Date = Date()) -> Bool {
        guard inFlight == nil, let (start, end, planned) = saved(length: length),
              now < end.addingTimeInterval(Self.window) else { return false }
        write((start, end.addingTimeInterval(Self.extra), planned ?? end))
        return true
    }

    /// True when no ended block is left unbanked. The start is cleared only if it is still the
    /// banked one (compare-and-clear); concurrent callers share one add.
    public func bankEnded(length: TimeInterval, now: Date = Date()) async -> Bool {
        if let t = inFlight { return await t.value }
        guard let (start, end, _) = saved(length: length), now >= end else { failed = false; return true }
        return await bank(start: start, end: end)
    }

    private func bank(start: Date, end: Date) async -> Bool {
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
        write((now, now.addingTimeInterval(length), nil))
        return .started
    }

    /// Stops the block: one that has already ended is banked, not thrown away (false if that
    /// failed, and the start is kept for a retry); one still running is dropped, unless it was
    /// extended and its original end has passed: then the time up to now is banked.
    public func stop(length: TimeInterval, now: Date = Date()) async -> Bool {
        guard await bankEnded(length: length, now: now) else { return false }
        if let s = saved(length: length), now < s.end {
            if let planned = s.planned, now >= planned { return await bank(start: s.start, end: now) }
            write(nil)
        }
        return true
    }
}

/// Follows the bank's phase on every tick: what the UI shows, reporting an ended block,
/// and banking once the block is due.
@MainActor
public final class LampFocusPhases {
    public struct State: Equatable {
        public var isFocusing = false
        public var isEnded = false
        public var remaining: TimeInterval?
        /// Whether the one-second timer should be running.
        public var ticking = false
    }

    public private(set) var state = State()
    private let bank: LampFocusBank
    private let now: () -> Date
    private let length: () -> TimeInterval
    private let publish: (State) -> Void
    private let banked: (Bool) async -> Void
    private let ended: (Date, Date) -> Void
    /// The block last reported as ended; an extension moves its end, so it is reported again.
    private var reported: (start: Date, end: Date)?

    public init(bank: LampFocusBank, now: @escaping () -> Date, length: @escaping () -> TimeInterval,
                publish: @escaping (State) -> Void,
                banked: @escaping (Bool) async -> Void,
                ended: @escaping (Date, Date) -> Void = { _, _ in }) {
        self.bank = bank
        self.now = now
        self.length = length
        self.publish = publish
        self.banked = banked
        self.ended = ended
    }

    /// Called before banking, which clears the saved start.
    private func report(length: TimeInterval) {
        guard let (start, end, _) = bank.saved(length: length),
              reported?.start != start || reported?.end != end else { return }
        reported = (start, end)
        ended(start, end)
    }

    /// Stops the block and reports it, unless its end already was. True when it was banked.
    public func stop() async -> Bool {
        let now = now(), length = length()
        // Read before bank.stop, which forgets the start. `state`, not the bank's phase: the
        // end may have passed since the last tick, and then no later tick would see the block.
        let running = state.isFocusing ? bank.saved(length: length) : nil
        if let running, now >= running.end { reported = (running.start, running.end) }
        let banked = await bank.stop(length: length, now: now)
        if let running { ended(running.start, min(now, running.end)) }
        return banked
    }

    /// Returns the effect it started, if any, so tests can wait for it.
    @discardableResult
    public func tick() -> Task<Void, Never>? {
        let now = now(), length = length()
        var next = State()
        var effect: Task<Void, Never>?
        switch bank.phase(length: length, now: now) {
        case .idle: break
        case .running(let end):
            next = State(isFocusing: true, remaining: end.timeIntervalSince(now), ticking: true)
        case .ended:
            report(length: length)
            next = State(isEnded: true, ticking: true)
        case .due:
            report(length: length)
            // The bank adds to the outbox before forgetting the start, so a failed disk write
            // leaves the block to be banked again at the next launch instead of losing it.
            effect = Task { await self.banked(await self.bank.bankEnded(length: length, now: now)) }
        }
        state = next
        publish(next)
        return effect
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

/// Picking the current focus task again clears it (nil).
public func lampFocusChoice(tapped: Int, current: Int?) -> Int? {
    tapped == current ? nil : tapped
}

/// The tabs to show: Shelf only when it is shown, or while it is the current view.
public func lampVisibleTabs<V: Equatable>(_ all: [V], shelf: V, showsShelf: Bool, current: V) -> [V] {
    all.filter { showsShelf || $0 != shelf || current == shelf }
}
