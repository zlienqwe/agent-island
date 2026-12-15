import Foundation

enum Codex {
    static let roots: [URL] = {
        let base = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return ["sessions", "archived_sessions"].map { base.appendingPathComponent($0) }
    }()
    static let writerLocks = roots[0].deletingLastPathComponent().appendingPathComponent("thread-writer-locks")
}

enum Provider: String, CaseIterable, Identifiable, Codable {
    case claude, deepseek, codex, gravity
    var id: Self { self }

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .deepseek: return "DeepSeek"
        case .codex: return "Codex"
        case .gravity: return "Antigravity"
        }
    }

    var fullName: String {
        switch self {
        case .claude: return "Claude Code"
        case .deepseek: return "DeepSeek Harness"
        default: return name
        }
    }

    var roots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .claude: return [home.appendingPathComponent(".claude/projects")]
        case .deepseek: return [home.appendingPathComponent(".dsh/sessions")]
        case .gravity: return ["antigravity-cli", "antigravity", "antigravity-ide"].map {
            home.appendingPathComponent(".gemini/\($0)")
        }
        case .codex: return Codex.roots
        }
    }

    var priceKey: String { "prices." + rawValue }
}

enum Phase: String, Codable {
    case waiting = "待确认", thinking = "思考中", working = "工作中", quiet = "等待更新", completed = "已完成", idle = "已结束"

    var isActive: Bool { self != .completed && self != .idle }
}

struct CostRates {
    var input: Double
    var cache: Double
    var output: Double

    init?(_ values: [String]) {
        let numbers = values.compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard numbers.count == 3, numbers.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1_000_000 }) else { return nil }
        (input, cache, output) = (numbers[0], numbers[1], numbers[2])
    }
}

struct Usage: Codable, Equatable {
    var input = 0
    var cached = 0
    var output = 0
    var total = 0
    var unknown = 0

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(input: lhs.input + rhs.input, cached: lhs.cached + rhs.cached,
             output: lhs.output + rhs.output, total: lhs.total + rhs.total, unknown: lhs.unknown + rhs.unknown)
    }

    func limited(to count: Int) -> Usage {
        let limit = max(0, min(count, total))
        let billable = input + cached + output
        guard billable <= limit else { return Usage(total: limit, unknown: limit) }
        return Usage(input: input, cached: cached, output: output, total: limit, unknown: limit - billable)
    }

    func cost(_ rates: CostRates?) -> Double? {
        guard let rates, total > 0, unknown < total else { return nil }
        return (Double(input) * rates.input + Double(cached) * rates.cache + Double(output) * rates.output) / 1_000_000
    }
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

struct Quota: Codable, Equatable {
    let used: Double
    let reset: Date?
    let recorded: Date

    var remaining: Int? {
        guard (reset ?? recorded.addingTimeInterval(3600)) > Date() else { return nil }
        return max(0, min(100, Int((100 - used).rounded())))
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
    var source: Provider?
    var provider: Provider { source ?? .codex }
    var id: String { provider.rawValue + ":" + key }
    var archiveKey: String { provider == .codex ? key : id }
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
        return provider.fullName
    }

    var displayModel: String {
        let name = model.isEmpty ? provider.fullName : model.replacingOccurrences(of: "gpt-", with: "GPT-")
        return effort.isEmpty ? name : name + " · " + effort.capitalized
    }

    var summary: String {
        if !action.isEmpty { return action }
        switch phase {
        case .waiting: return "请在原会话中确认"
        case .thinking: return "\(provider.fullName) 正在思考与规划…"
        case .working: return "\(provider.fullName) 正在处理任务"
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
    var weekly: Quota?
    var fiveHour: Quota?
    var estimatedDates = 0
    var missingUsage = 0
    var errors = 0

    var total: Int { days.values.reduce(0) { $0 + $1.total } }

    mutating func add(_ usage: Days) {
        days.merge(usage, uniquingKeysWith: +)
    }
}

struct Snapshot {
    var sources: [Provider: SourceStats] = [:]
    var storageError = false
    var tasks: [Session] = []
    var updated = Date()
    var indexing = false
    var newlyFinished: [Session] = []

    var today: Date { Calendar.current.startOfDay(for: updated) }
    var online: Int { sources.values.filter(\.detected).count }
    var combined: Days {
        sources.values.reduce(into: Days()) { $0.merge($1.days, uniquingKeysWith: +) }
    }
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
