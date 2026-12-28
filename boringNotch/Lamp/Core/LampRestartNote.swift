import Foundation

/// The restart note: the offer after a block, the text typed for it, and its send.
@MainActor
public final class LampRestartNote {
    public var offer: LampRestartOffer.Offer? { state.offer }
    /// Kept here because the notch closes when the pointer leaves.
    public var draft = ""
    /// Fires when this class changes `offer` or `draft`, not when the user types.
    public var onChange: (() -> Void)?

    private var state = LampRestartOffer()
    /// The block the draft was typed for.
    private var draftBlock: Date?
    /// Deleted tasks get no offer; The Lamp never reuses a task id.
    private var deleted = Set<Int>()
    private let refresh: @MainActor () async -> Void
    private let focusTaskId: @MainActor () -> Int?
    private let isFocusing: @MainActor () -> Bool
    private let send: @MainActor (LampOp) async -> Bool?

    public init(refresh: @escaping @MainActor () async -> Void, focusTaskId: @escaping @MainActor () -> Int?,
                isFocusing: @escaping @MainActor () -> Bool, send: @escaping @MainActor (LampOp) async -> Bool?) {
        self.refresh = refresh
        self.focusTaskId = focusTaskId
        self.isFocusing = isFocusing
        self.send = send
    }

    public func blockEnded(start: Date, end: Date) async {
        await refresh()
        guard !isFocusing() else { return }  // extended, or the next block started, during the refresh
        state.ended(start: start, end: end, taskId: focusTaskId().flatMap { deleted.contains($0) ? nil : $0 })
        publish()
    }

    /// A block is running: nothing is offered.
    public func running() {
        state.running()
        publish()
    }

    public func taskDeleted(_ id: Int) {
        deleted.insert(id)
        state.taskDeleted(id)
        publish()
    }

    private func publish() {
        if let offer, offer.blockStart != draftBlock {
            draftBlock = offer.blockStart
            draft = ""
        }
        onChange?()
    }

    /// A failed send keeps the offer and the text.
    public func sendDraft() async {
        let text = lampNoteText(draft)
        guard let offer, !text.isEmpty else { return }
        let op = LampOp.addTaskItem(taskId: offer.taskId, text: text, blockStart: offer.blockStart)
        guard await send(op) == true else { return }
        // A newer block's offer may have arrived while this was in flight.
        guard state.offer == nil || state.offer == offer else { return }
        state.sent()
        if draftBlock == offer.blockStart { draft = "" }
        publish()
    }
}
