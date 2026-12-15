import Foundation

enum Codex {
    static let roots: [URL] = {
        let base = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return ["sessions", "archived_sessions"].map { base.appendingPathComponent($0) }
    }()
}

enum Phase: String, Codable {
    case thinking = "思考中", working = "工作中", quiet = "等待更新", completed = "已完成", idle = "已结束"

    var isActive: Bool { self != .completed && self != .idle }

    var rank: Int {
        switch self {
        case .thinking: return 0
        case .working: return 1
        case .quiet: return 2
        case .completed: return 3
        case .idle: return 4
        }
    }
}

struct Usage: Codable, Equatable {
    var total = 0

    static func + (lhs: Self, rhs: Self) -> Self { Self(total: lhs.total + rhs.total) }
}

typealias Days = [Date: Usage]

extension Dictionary where Key == Date, Value == Usage {
    func recent(_ count: Int, through today: Date) -> Usage {
        let start = Calendar.current.date(byAdding: .day, value: 1 - count, to: today)!
        return reduce(into: Usage()) { result, pair in
            if pair.key >= start && pair.key <= today { result = result + pair.value }
        }
    }
}

enum CodexOrigin: String, Codable {
    case cli, desktop, unknown

    init(source: String, originator: String) {
        let client = originator.lowercased().replacingOccurrences(of: "_", with: "-")
        if ["codex-tui", "codex-cli", "codex-exec"].contains(client) || ["cli", "exec"].contains(source) {
            self = .cli
        } else if ["codex desktop", "codex-desktop", "codex-work-desktop", "orca-desktop"].contains(client)
                    || ["desktop", "chatgpt", "atlas"].contains(source) {
            self = .desktop
        } else {
            self = .unknown
        }
    }

    var badge: String? {
        switch self {
        case .cli: return "CLI"
        case .desktop: return "桌面"
        case .unknown: return nil
        }
    }
}

struct Session: Identifiable, Codable, Equatable {
    static func id(for key: String) -> String { "codex:" + key }
    var id: String { Self.id(for: key) }
    var key: String
    var title = ""
    var model = ""
    var effort = ""
    var cwd = ""
    var phase = Phase.idle
    var action = ""
    var started = Date.distantPast
    var updated = Date.distantPast
    var tokens = 0
    var file: URL?
    var origin = CodexOrigin.unknown
    var created = Date.distantPast
    var finishedAt: Date?

    var label: String {
        if !title.isEmpty { return title }
        if !cwd.isEmpty { return URL(fileURLWithPath: cwd).lastPathComponent }
        return "Codex"
    }

    var displayModel: String {
        let name = model.isEmpty ? "Codex" : model.replacingOccurrences(of: "gpt-", with: "GPT-")
        return effort.isEmpty ? name : name + " · " + effort.capitalized
    }

    var summary: String {
        if !action.isEmpty { return action }
        switch phase {
        case .thinking: return "Codex 正在思考与规划…"
        case .working: return "Codex 正在处理任务"
        case .quiet: return "暂未收到新日志，仍在监听"
        case .completed:
            let date = finishedAt ?? updated
            let format: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(date) ? .omitted : .numeric
            return date.formatted(date: format, time: .shortened) + " 完成"
        case .idle: return "会话已结束"
        }
    }

    var elapsed: String {
        let end = finishedAt ?? Date()
        let minutes = Int(max(0, end.timeIntervalSince(started == .distantPast ? updated : started))) / 60
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }
}

struct SourceStats: Equatable {
    var detected = false
    var sessions = 0
    var days: Days = [:]
    var model = ""
    var modelDate = Date.distantPast
    var estimatedDates = 0
    var missingUsage = 0
    var errors = 0
    var storageError = false

    var total: Int { days.values.reduce(0) { $0 + $1.total } }

    mutating func add(_ usage: Days) {
        days.merge(usage, uniquingKeysWith: +)
    }
}

struct Snapshot {
    var stats = SourceStats()
    var tasks: [Session] = []
    var updated = Date()
    var indexing = false
    var newlyFinished: [Session] = []

    var today: Date { Calendar.current.startOfDay(for: updated) }
}

extension Int {
    var compact: String {
        for (base, suffix) in [(1_000_000_000, "B"), (1_000_000, "M"), (1_000, "K")] where self >= base {
            return String(format: "%.1f", Double(self) / Double(base)) + suffix
        }
        return String(self)
    }
}

extension String {
    var singleLine: String {
        prefix(256).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
