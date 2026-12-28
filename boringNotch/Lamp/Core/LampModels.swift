import Foundation

public struct LampQuote: Decodable, Equatable {
    public let text: String
    public let author: String?
}

public struct LampPractice: Decodable, Equatable {
    public let id: Int
    public let name: String
    public let done: Bool
    public let streak: Int
}

public struct LampTaskItem: Decodable, Equatable {
    public let id: Int
    public let text: String
    public let done: Bool
}

public struct LampTask: Decodable, Equatable {
    public let id: Int
    public let title: String
    public let done: Bool
    public let goalId: Int?
    public let goal: String?
    public let dueDate: String?
    public let repeatRule: String?
    public let remindAt: String?
    public let starred: Bool
    public let horizon: String?
    public let notes: String?
    public let waitingOn: String?
    public let areaId: Int?
    public let area: String?
    public let items: [LampTaskItem]

    enum CodingKeys: String, CodingKey {
        case id, title, done, goalId, goal, dueDate, remindAt, starred, horizon
        case notes, waitingOn, areaId, area, items
        case repeatRule = "repeat"
    }
}

public struct LampFocusTask: Decodable, Equatable {
    public let id: Int
    public let title: String
    public let next: String?
    public let links: [String]
}

public struct LampFocusStats: Decodable, Equatable {
    public let today: Int
    public let streak: Int
}

public struct LampDay: Decodable, Equatable {
    public let date: String
    public let quote: LampQuote?
    public let practices: [LampPractice]
    public let practiceDone: Int
    public let practiceTotal: Int
    public let tasks: [LampTask]
    public let focusTask: LampFocusTask?
    public let createdId: Int?
    public let focus: LampFocusStats?

    enum CodingKeys: String, CodingKey {
        case date, quote, practices, practiceDone, practiceTotal, tasks, focusTask, createdId, focus
    }
}

extension LampDay {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        quote = try c.decodeIfPresent(LampQuote.self, forKey: .quote)
        practices = try c.decode([LampPractice].self, forKey: .practices)
        practiceDone = try c.decode(Int.self, forKey: .practiceDone)
        practiceTotal = try c.decode(Int.self, forKey: .practiceTotal)
        tasks = try c.decode([LampTask].self, forKey: .tasks)
        focusTask = try c.decodeIfPresent(LampFocusTask.self, forKey: .focusTask)
        createdId = try c.decodeIfPresent(Int.self, forKey: .createdId)
        // Only the streak line depends on it, so a missing or odd shape must not lose the day.
        focus = try? c.decode(LampFocusStats.self, forKey: .focus)
    }
}
