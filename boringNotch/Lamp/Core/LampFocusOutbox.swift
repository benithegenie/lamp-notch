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
        self.blocks = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([Block].self, from: $0) } ?? []
    }

    public var pending: [Block] { blocks }

    /// Persists before returning, so a block survives a failed or never-attempted send.
    public func add(start: Date, end: Date) throws {
        blocks.append(Block(start: start, end: end))
        try save()
    }

    /// Sends in order; a block is dropped only after its send succeeds; stops at first failure.
    public func flush(using send: (LampOp) async throws -> Void) async {
        while let b = blocks.first {
            do { try await send(.bankFocusBlock(start: b.start, end: b.end)) } catch { return }
            blocks.removeFirst()
            try? save()
        }
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(blocks).write(to: fileURL, options: .atomic)
    }
}
