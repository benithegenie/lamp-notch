import Foundation

// The rules of the hedgehog's card, the same as the Motivation Widget's.

public struct LampLists: Equatable {
    public let current: LampTask?
    public let pad: [LampTask]
    public let inbox: [LampTask]
}

/// Inbox lines are captured, not placed: never the current task, listed apart. With a focus
/// task set it is shown on its own, so there is no current task and it is in neither list.
public func lampLists(_ tasks: [LampTask], focusTaskId: Int?) -> LampLists {
    let shown = tasks.filter { $0.id != focusTaskId }
    let placed = shown.filter { $0.horizon != "inbox" }
    let current = focusTaskId == nil ? placed.first { !$0.done } : nil
    return LampLists(current: current, pad: placed.filter { $0.id != current?.id },
                     inbox: shown.filter { $0.horizon == "inbox" })
}

/// The line under a task: who it waits on, else its first open checklist item.
public func lampSubLine(_ task: LampTask) -> String? {
    if task.done { return nil }
    if task.horizon == "waiting", let who = task.waitingOn, !who.isEmpty { return "follow up with \(who)" }
    return task.items.first { !$0.done }.map { "next: \($0.text)" }
}

public enum LampDueState { case late, today, tomorrow, later }

private func lampDayFormatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = timeZone
    f.dateFormat = format
    return f
}

/// Both arguments are local `yyyy-MM-dd` days; the arithmetic is in UTC so DST cannot shift it.
public func lampDue(_ iso: String, today: String) -> (text: String, state: LampDueState) {
    let utc = TimeZone(secondsFromGMT: 0)!
    let days = lampDayFormatter("yyyy-MM-dd", utc)
    guard let due = days.date(from: iso), let now = days.date(from: today) else { return (iso, .later) }
    if due < now { return ("late", .late) }
    if due == now { return ("today", .today) }
    if due == now.addingTimeInterval(86_400) { return ("tomorrow", .tomorrow) }
    return (lampDayFormatter("MMM d", utc).string(from: due), .later)
}

public func lampISODate(_ date: Date = Date()) -> String {
    lampDayFormatter("yyyy-MM-dd", .current).string(from: date)
}

/// The first http(s) link in the text.
public func lampLink(_ text: String?) -> URL? {
    guard let text, let range = text.range(of: #"https?://\S+"#, options: .regularExpression) else { return nil }
    var link = String(text[range])
    while let last = link.last, ".,;:)!?".contains(last) { link.removeLast() }
    guard let url = URL(string: link), url.scheme == "http" || url.scheme == "https",
          url.host?.isEmpty == false else { return nil }
    return url
}

/// Trimmed and cut on a whole character to the server's limit, which counts UTF-16 units.
public func lampNoteText(_ text: String) -> String {
    var cut = "", units = 0
    for character in text.trimmingCharacters(in: .whitespacesAndNewlines) {
        units += character.utf16.count
        if units > 200 { break }
        cut.append(character)
    }
    return cut
}

public func lampFaceLine(isFocusing: Bool, blocksToday: Int?, blockPending: Bool) -> String? {
    if isFocusing { return "Don't half-ass it." }
    return !blockPending && blocksToday == 0 ? "If my life was a movie, what would the audience be screaming right now?" : nil
}

/// The "Next time start with…" offer after a block of at least a minute on a task. A block is
/// identified by its start, which is the note's `clientKey`: once sent, it is not offered again.
public struct LampRestartOffer: Equatable {
    public struct Offer: Equatable {
        public let taskId: Int
        public let blockStart: Date
    }

    public private(set) var offer: Offer?
    /// Outlives `offer`: a send can answer after the block was extended.
    private var lastOffered: Date?
    private var sentStart: Date?

    public init() {}

    public mutating func running() { offer = nil }

    public mutating func taskDeleted(_ id: Int) {
        if offer?.taskId == id { offer = nil }
    }

    public mutating func ended(start: Date, end: Date, taskId: Int?) {
        guard start != sentStart, start != offer?.blockStart else { return }
        offer = nil
        guard let taskId, end.timeIntervalSince(start) >= 60 else { return }
        offer = Offer(taskId: taskId, blockStart: start)
        lastOffered = start
    }

    public mutating func sent() {
        sentStart = lastOffered
        offer = nil
    }
}
