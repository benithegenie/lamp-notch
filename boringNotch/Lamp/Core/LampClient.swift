import Foundation

public enum LampError: Error {
    case unauthorized
    case server(status: Int, message: String?)
    case offline(underlying: Error)
    case decoding(underlying: Error)
}

public enum LampOp: Encodable, Equatable {
    case togglePractice(id: Int)
    case addTask(title: String)
    case toggleTask(id: Int)
    case bankFocusBlock(start: Date, end: Date)
    case setFocusTask(id: Int?)
    case deleteTask(id: Int)
    case addTaskItem(taskId: Int, text: String, blockStart: Date)

    /// Matches JS Date.toISOString(): UTC, milliseconds, Z.
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    enum Keys: String, CodingKey { case op, id, title, startedAt, endedAt, minutes, taskId, text, clientKey }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .togglePractice(let id):
            try c.encode("togglePractice", forKey: .op)
            try c.encode(id, forKey: .id)
        case .addTask(let title):
            try c.encode("addTask", forKey: .op)
            try c.encode(title, forKey: .title)
        case .toggleTask(let id):
            try c.encode("toggleTask", forKey: .op)
            try c.encode(id, forKey: .id)
        case .bankFocusBlock(let start, let end):
            try c.encode("bankFocusBlock", forKey: .op)
            try c.encode(LampOp.iso(start), forKey: .startedAt)
            try c.encode(LampOp.iso(end), forKey: .endedAt)
            try c.encode(Int((end.timeIntervalSince(start) / 60).rounded()), forKey: .minutes)
        case .setFocusTask(let id):
            try c.encode("setFocusTask", forKey: .op)
            try c.encode(id, forKey: .id)  // nil must go as null: it clears the task
        case .deleteTask(let id):
            try c.encode("deleteTask", forKey: .op)
            try c.encode(id, forKey: .id)
        case .addTaskItem(let taskId, let text, let blockStart):
            try c.encode("addTaskItem", forKey: .op)
            try c.encode(taskId, forKey: .taskId)
            try c.encode(text, forKey: .text)
            try c.encode(LampOp.iso(blockStart), forKey: .clientKey)
        }
    }
}

public struct LampClient {
    let baseURL: URL
    let token: String
    let session: URLSession

    public init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    public func today() async throws -> LampDay { try await run(nil) }

    public func send(_ op: LampOp) async throws -> LampDay {
        try await run(try JSONEncoder().encode(op))
    }

    private func run(_ body: Data?) async throws -> LampDay {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/companion"))
        req.timeoutInterval = 10  // requests run one at a time, so a dead server must not hold the queue for 60 s
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw LampError.offline(underlying: error) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 401 { throw LampError.unauthorized }
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw LampError.server(status: status, message: msg)
        }
        do { return try JSONDecoder().decode(LampDay.self, from: data) } catch { throw LampError.decoding(underlying: error) }
    }
}
