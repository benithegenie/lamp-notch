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
        try save()
    }

    private var inFlight: Task<Void, Never>?

    /// Sends in order; a block is dropped only after its send succeeds or is rejected for good
    /// (then it is kept in focus-rejected.json). Other failures stop the flush. A second caller
    /// while one is running waits for it instead of sending the same block again.
    public func flush(using send: @escaping @Sendable (LampOp) async throws -> Void) async {
        if let t = inFlight { await t.value; return }
        let t = Task { await self.drain(send) }
        inFlight = t
        await t.value
        inFlight = nil
    }

    private func drain(_ send: @Sendable (LampOp) async throws -> Void) async {
        while let b = blocks.first {
            do {
                try await send(.bankFocusBlock(start: b.start, end: b.end))
            } catch LampError.server(let status, _) where status == 400 {  // the only status bankFocusBlock returns for a bad block; others may be a wrong URL or old server
                guard (try? reject(b)) != nil else { return }  // can't keep it safely: keep it queued
            } catch { return }
            blocks.removeFirst()
            try? save()
        }
    }

    private func reject(_ b: Block) throws {
        let url = fileURL.deletingLastPathComponent().appendingPathComponent("focus-rejected.json")
        var all = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Block].self, from: $0) } ?? []
        all.append(b)
        try JSONEncoder().encode(all).write(to: url, options: .atomic)
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(blocks).write(to: fileURL, options: .atomic)
    }
}
