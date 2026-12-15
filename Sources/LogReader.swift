import Foundation

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func object(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func int(_ key: String) -> Int { Swift.max(0, self[key] as? Int ?? 0) }
}

struct History: Codable {
    var days: Days = [:]
    var model = ""

    var total: Int { days.values.reduce(0) { $0 + $1.total } }

    mutating func add(_ amount: Int, on date: Date) {
        guard amount > 0, date != .distantPast else { return }
        days[Calendar.current.startOfDay(for: date), default: Usage()].total += amount
    }

    mutating func reconcile(to expected: Int, on date: Date) -> Bool {
        guard expected > 0 else { return false }
        var excess = total - expected
        if excess == 0 { return false }
        if excess < 0 {
            add(-excess, on: date)
        } else {
            for day in days.keys.sorted(by: >) where excess > 0 {
                let amount = days[day]?.total ?? 0
                days[day] = amount > excess ? Usage(total: amount - excess) : nil
                excess -= min(excess, amount)
            }
        }
        return true
    }
}

private enum StreamError: Error { case invalid, tooLarge }

private func readLines(_ url: URL, offset: Int, consume: (Data) -> Void) throws -> Int {
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    if offset > 0 { try input.seek(toOffset: UInt64(offset)) }
    var position = offset
    var tail = Data()

    func emit(_ chunk: Data) {
        position += chunk.count
        var start = chunk.startIndex
        while start < chunk.endIndex, let end = chunk[start...].firstIndex(of: 10) {
            let line = chunk[start..<end]
            if tail.isEmpty {
                consume(line)
            } else {
                tail.append(line)
                consume(tail)
                tail = Data()
            }
            start = end + 1
        }
        if start < chunk.endIndex { tail.append(chunk[start...]) }
    }

    if ["zst", "zstd"].contains(url.pathExtension) {
        guard let stream = ZSTD_createDStream() else { throw StreamError.invalid }
        defer { ZSTD_freeDStream(stream) }
        ZSTD_initDStream(stream)
        var output = Data(count: 256 * 1024)
        var remaining = 0
        while let block = try input.read(upToCount: 256 * 1024), !block.isEmpty {
            try block.withUnsafeBytes { bytes in
                var source = ZSTD_inBuffer(src: bytes.baseAddress, size: bytes.count, pos: 0)
                while source.pos < source.size {
                    let count = try output.withUnsafeMutableBytes { buffer -> Int in
                        var dest = ZSTD_outBuffer(dst: buffer.baseAddress, size: buffer.count, pos: 0)
                        remaining = ZSTD_decompressStream(stream, &dest, &source)
                        guard ZSTD_isError(remaining) == 0 else { throw StreamError.invalid }
                        return dest.pos
                    }
                    emit(output.prefix(count))
                    if tail.count > 64 * 1024 * 1024 { throw StreamError.tooLarge }
                }
            }
        }
        if remaining != 0 && url.pathExtension == "zst" { throw StreamError.invalid }
    } else {
        while let block = try input.read(upToCount: 512 * 1024), !block.isEmpty {
            emit(block)
            if tail.count > 64 * 1024 * 1024 { throw StreamError.tooLarge }
        }
    }
    if !tail.isEmpty, (try? JSONSerialization.jsonObject(with: tail)) != nil {
        consume(tail)
        return position
    }
    return position - tail.count
}

final class LogReader {
    private let iso = ISO8601DateFormatter()
    private let fraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions.insert(.withFractionalSeconds)
        return f
    }()

    var session: Session
    private(set) var hasState = false
    private var turnID = ""
    private var history = History()
    private var checkpoint = 0
    private var pending = History()
    private var seen = Set<String>()
    private var offset = 0
    private let historic: Bool
    private static let markers = ["token_usage_record", "token_count", "turn_context"].map { Data($0.utf8) }
    private static let thinkingMarkers = ["function_call_output", "custom_tool_call_output", "reasoning"].map {
        Data("\"type\":\"response_item\",\"payload\":{\"type\":\"\($0)\"".utf8)
    }

    init(_ session: Session, historic: Bool = false) {
        self.session = session
        self.historic = historic
    }

    private func time(_ raw: String) -> Date {
        fraction.date(from: raw) ?? iso.date(from: raw) ?? session.updated
    }

    private func phase(_ value: Phase, _ description: String = "", at date: Date? = nil, starting: Bool = false) {
        if !starting && value.isActive && hasState && !session.phase.isActive { return }
        hasState = true
        session.phase = value
        session.action = description.singleLine
        session.finishedAt = value == .completed ? date : nil
    }

    func read(_ url: URL) throws {
        offset = try readLines(url, offset: offset) { line in
            guard !line.isEmpty else { return }
            let head = line.prefix(180)
            if historic {
                guard Self.markers.contains(where: { head.range(of: $0) != nil }) else { return }
            } else if line.count > 4096 && Self.thinkingMarkers.contains(where: { head.range(of: $0) != nil }) {
                phase(.thinking)
                return
            }
            guard let row = (try? JSONSerialization.jsonObject(with: line)) as? JSON else { return }
            codex(row)
        }
        history.model = session.model
        session.tokens = result.total
    }

    var result: History {
        var copy = history
        copy.days.merge(pending.days, uniquingKeysWith: +)
        return copy
    }

    private func tokens(_ data: JSON) -> Int {
        let total = data.int("total_tokens")
        return total > 0 ? total : data.int("input_tokens") + data.int("output_tokens")
    }

    // Both log formats can report the same cumulative thread total.
    private func account(_ total: Int, at stamp: Date) {
        guard total > checkpoint else { return }
        var delta = total - checkpoint
        for day in pending.days.keys.sorted() {
            let used = min(delta, pending.days[day]?.total ?? 0)
            history.add(used, on: day)
            delta -= used
        }
        pending.days.removeAll()
        history.add(delta, on: stamp)
        checkpoint = total
    }

    private func codex(_ row: JSON) {
        let p = row.object("payload")
        let type = p.string("type")
        switch row.string("type") {
        case "session_meta":
            let source = p.object("source").string("custom")
            let origin = CodexOrigin(source: source.isEmpty ? p.string("source") : source,
                                     originator: p.string("originator"))
            if origin != .unknown { session.origin = origin }
            session.created = time(p.string("timestamp").isEmpty ? row.string("timestamp") : p.string("timestamp"))
            if !p.string("cwd").isEmpty { session.cwd = p.string("cwd") }
        case "turn_context":
            if !p.string("model").isEmpty { session.model = p.string("model") }
            session.effort = p.string("effort")
        case "token_usage_record":
            let stamp = time(row.string("timestamp"))
            let running = tokens(p.object("thread_token_usage"))
            let response = p.string("response_id")
            let unique = response.isEmpty || seen.insert(response).inserted
            if running > 0 {
                account(running, at: stamp)
            } else if unique {
                pending.add(tokens(p.object("usage")), on: stamp)
            }
            if !p.string("model").isEmpty { session.model = p.string("model") }
        case "event_msg":
            let id = p.string("turn_id")
            if (type == "task_complete" || type == "turn_aborted") && !turnID.isEmpty && !id.isEmpty && id != turnID {
                return
            }
            switch type {
            case "task_started":
                turnID = id
                session.started = time(row.string("timestamp"))
                phase(.thinking, starting: true)
            case "user_message":
                if session.title.isEmpty { session.title = p.string("message").singleLine }
                if !session.phase.isActive {
                    turnID = id
                    session.started = time(row.string("timestamp"))
                }
                phase(.thinking, starting: true)
            case "agent_message":
                phase(.working)
            case "task_complete":
                phase(.completed, at: time(row.string("timestamp")))
            case "turn_aborted":
                phase(.idle)
            case "shutdown_complete" where session.phase != .completed:
                phase(.idle)
            case "token_count":
                let total = tokens(p.object("info").object("total_token_usage"))
                account(total, at: time(row.string("timestamp")))
            default: break
            }
        case "response_item":
            switch type {
            case "reasoning", "function_call_output", "custom_tool_call_output": phase(.thinking)
            case "function_call", "custom_tool_call", "tool_search_call":
                let tool = p.string("name")
                let actions = ["exec_command": "执行终端命令", "apply_patch": "编辑文件", "write_stdin": "等待命令完成"]
                phase(.working, actions[tool] ?? tool)
            case "message" where p.string("role") == "assistant": phase(.working)
            default: break
            }
        default: break
        }
    }
}
