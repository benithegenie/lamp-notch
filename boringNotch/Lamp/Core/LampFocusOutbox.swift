import Foundation

public actor LampFocusOutbox {
    public struct Block: Codable, Equatable {
        public let start: Date
        public let end: Date
    }

    private let fileURL: URL
    private var blocks: [Block]

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LampNotch/focus-outbox.json")
    }

    public init(fileURL: URL = LampFocusOutbox.defaultURL) {
        self.fileURL = fileURL
        guard let data = try? Data(contentsOf: fileURL) else { self.blocks = []; return }
        if let decoded = try? JSONDecoder().decode([Block].self, from: data) {
            self.blocks = decoded
        } else {
            // Keep the unreadable file for the owner instead of overwriting it on the next add.
            let aside = fileURL.deletingLastPathComponent()
                .appendingPathComponent("focus-outbox.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            self.blocks = []
        }
    }

    public var pending: [Block] { blocks }

    /// Persists before returning, so a block survives a failed or never-attempted send.
    public func add(start: Date, end: Date) throws {
        blocks.append(Block(start: start, end: end))
        do { try save() } catch { blocks.removeLast(); throw error }  // a failed add must not linger in memory
    }

    private var inFlight: Task<Bool, Never>?

    /// Tries every queued block and drops one only after the server accepts it. A failed block
    /// stays queued and the rest are still tried: resends are harmless (the server dedupes on
    /// start time), and The Lamp answers 400 for transient database failures too, so no status
    /// can mean "bad for good". Any other failure (offline, refused token, 404, 5xx) stops the pass. A second caller while
    /// one is running waits for it instead of sending the same block again.
    /// True when the pass delivered any block.
    @discardableResult
    public func flush(using send: @escaping @Sendable (LampOp) async throws -> Void) async -> Bool {
        if let t = inFlight { return await t.value }
        let t = Task { await self.drain(send) }
        inFlight = t
        let delivered = await t.value
        inFlight = nil
        return delivered
    }

    private func drain(_ send: @Sendable (LampOp) async throws -> Void) async -> Bool {
        var delivered = false
        for b in blocks {
            do {
                try await send(.bankFocusBlock(start: b.start, end: b.end))
            } catch LampError.server(let status, _) where status == 400 {
                continue  // may be this block's own (transient) failure: keep it, try the rest
            } catch LampError.decoding {
                // the server answered 2xx: the block is banked, so fall through to the removal
            } catch { return delivered }  // offline, refused token, 404/5xx: the next block would fail too
            blocks.removeAll { $0 == b }  // by value: add() may have appended during the await
            try? save()
            delivered = true
        }
        return delivered
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(blocks).write(to: fileURL, options: .atomic)
    }
}
