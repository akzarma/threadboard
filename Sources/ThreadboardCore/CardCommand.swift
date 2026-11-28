import Foundation

public enum CardCommand: String, CaseIterable, Sendable {
    case open, find, done, backlog, canceled, followApp, toDo, inProgress, review

    public var key: String {
        switch self {
        case .open: "o"
        case .find: "f"
        case .done: "c"
        case .backlog: "b"
        case .canceled: "x"
        case .followApp: "a"
        case .toDo: "t"
        case .inProgress: "p"
        case .review: "r"
        }
    }

    public var title: String {
        switch self {
        case .open: "Open Chat"
        case .find: "Find in Claude Code"
        case .done: "Mark Done"
        case .backlog: "Backlog"
        case .canceled: "Cancel on board"
        case .followApp: "Follow app status"
        case .toDo: "To Do"
        case .inProgress: "In Progress"
        case .review: "In Review"
        }
    }

    public var lane: Lane? {
        switch self {
        case .done: .done
        case .backlog: .backlog
        case .canceled: .canceled
        case .toDo: .toDo
        case .inProgress: .inProgress
        case .review: .review
        case .open, .find, .followApp: nil
        }
    }

    public static func shortcut(_ characters: String) -> Self? {
        if characters == "\r" || characters == "\u{3}" { return .open }
        return allCases.first { $0.key == characters.lowercased() }
    }

    public static func move(to lane: Lane) -> Self {
        allCases.first { $0.lane == lane }!
    }

    public func isAvailable(source: ChatSource, lane: Lane, isManual: Bool) -> Bool {
        if let target = self.lane { return target != lane }
        switch self {
        case .find: return source == .claude
        case .followApp: return isManual
        default: return true
        }
    }
}

public enum ChatRecency {
    public static func label(since date: Date, now: Date = Date()) -> String {
        guard date > .distantPast else { return "Unknown" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        if seconds < 365 * 86_400 { return "\(Int(seconds / 86_400))d ago" }
        return "\(Int(seconds / (365 * 86_400)))y ago"
    }
}
