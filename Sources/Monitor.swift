import Foundation
import SQLite3

private let fm = FileManager.default

private struct Row {
    let statement: OpaquePointer
    func text(_ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
    func number(_ index: Int32) -> Int { Int(sqlite3_column_int64(statement, index)) }
    func date(_ index: Int32) -> Date { Date(timeIntervalSince1970: Double(number(index))) }
}

private func query(_ url: URL, _ sql: String, _ visit: (Row) -> Void) -> Bool {
    var connection: OpaquePointer?
    defer { sqlite3_close(connection) }
    guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
    sqlite3_busy_timeout(connection, 200)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
    defer { sqlite3_finalize(statement) }
    while true {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: visit(Row(statement: statement))
        case SQLITE_DONE: return true
        default: return false
        }
    }
}

private func files(_ root: URL, matching: (URL) -> Bool) -> [URL] {
    guard let all = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    var result = [URL]()
    for case let url as URL in all where matching(url) { result.append(url) }
    return result
}

private func modified(_ file: URL) -> Date {
    (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
}

private struct FileState {
    let reader: LogReader
    let size: Int
    let date: Date
    let inode: Int
}

private struct Cached: Codable {
    var tokenCount: Int
    var updated: Date
    var history: History
    var error: Bool
}

private struct Record {
    var key: String
    var file: URL
    var date: Date
    var tokens: Int
    var model: String
    var title: String
    var archived: Bool
    var origin = CodexOrigin.unknown
    var cwd = ""
    var created = Date.distantPast
}

private struct TaskArchive: Codable, Equatable {
    var rows = [String: Session]()
    var dismissed = [String: Date]()
    var legacy = Set<String>()
}

private struct LatestTurn {
    let status: String
    let start: Date
    let end: Date
    let offset: Int

    func reconcile(_ task: inout Session) {
        guard task.started.timeIntervalSince(start) < 1 else { return }
        switch status {
        case "completed" where end >= start:
            task.phase = .completed
            if task.finishedAt.map({ !(0..<1).contains($0.timeIntervalSince(end)) }) ?? true {
                task.finishedAt = end
            }
            task.action = ""
        case "inProgress":
            if !task.phase.isActive || task.started < start {
                task.phase = .thinking
                task.action = ""
            }
            task.finishedAt = nil
        case "interrupted", "failed":
            task.phase = .idle
            task.finishedAt = nil
        default: return
        }
        task.started = max(task.started, start)
    }
}

final class Monitor {
    private let queue = DispatchQueue(label: "local.agentisland.index", qos: .utility)
    private let started = Date()
    private let lookback: TimeInterval = 3600
    private let quietAfter: TimeInterval = 600
    private let taskFile = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Agent Island/tasks-v2.plist")
    private let cacheFile = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.agentisland.monitor/history-v3-\(TimeZone.current.secondsFromGMT()).plist")
    private var archive = TaskArchive()
    private var archiveDirty = false
    private var storageError = false
    private var nextTaskSave = Date.distantPast
    private var archiveReadable = true
    private var liveFiles = Set<URL>()
    private var readers = [URL: FileState]()
    private var cache = [String: Cached]()
    private var records = [String: Record]()
    private var watched = Set<String>()
    private var locked = Set<String>()
    private var backgroundStats = SourceStats()
    private var rebuild = true
    private var recordCount = 0
    private var refreshDate = Date.distantPast
    private var lastQuery = Date.distantPast
    private var lastDirectoryChange = Date.distantPast
    private let dayFolder: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter
    }()
    private var nextSave = Date.distantPast
    private var loaded = false
    private var dirty = false
    private var next: DispatchWorkItem?
    private var lastPublished: Snapshot?
    var publish: ((Snapshot) -> Void)?

    private func load() {
        let decoder = PropertyListDecoder()
        let legacy = taskFile.deletingLastPathComponent().appendingPathComponent("tasks-v1.plist")
        let file = fm.fileExists(atPath: taskFile.path) ? taskFile : legacy
        if fm.fileExists(atPath: file.path) {
            do {
                archive = try decoder.decode(TaskArchive.self, from: Data(contentsOf: file))
                archiveDirty = file == legacy
            } catch {
                storageError = true
                archiveReadable = false
            }
            if !archive.rows.isEmpty {
                let restored = Snapshot(tasks: tasks(at: Date()), indexing: true)
                DispatchQueue.main.async { [weak self] in self?.publish?(restored) }
            }
        } else {
            let defaults = UserDefaults.standard
            for id in defaults.stringArray(forKey: "completedIDs") ?? [] {
                archive.legacy.insert(id.hasPrefix("codex:") ? String(id.dropFirst(6)) : id)
            }
            let removed = defaults.dictionary(forKey: "dismissedCompletions") as? [String: Date] ?? [:]
            for (id, date) in removed {
                archive.dismissed[id.hasPrefix("codex:") ? String(id.dropFirst(6)) : id] = date
            }
            archiveDirty = true
        }
        if let data = try? Data(contentsOf: cacheFile),
           let values = try? decoder.decode([String: Cached].self, from: data) {
            cache = values
        }
        loaded = true
    }

    private func save<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }

    func dismiss(_ items: [Session]) {
        queue.async { [self] in
            for item in items where item.phase == .completed || item.phase == .quiet {
                let stamp = item.finishedAt ?? item.updated
                if let current = archive.rows[item.archiveKey], (current.finishedAt ?? current.updated) > stamp { continue }
                archive.dismissed[item.archiveKey] = stamp
                archive.legacy.remove(item.archiveKey)
                archive.rows[item.archiveKey] = nil
                archiveDirty = true
            }
            saveTasks()
            next?.cancel()
            scan(force: true)
        }
    }

    func refresh() {
        queue.async { [self] in
            next?.cancel()
            refreshDate = .distantPast
            scan(force: true)
        }
    }

    private func saveTasks() {
        guard archiveDirty, archiveReadable else { return }
        storageError = !save(archive, to: taskFile)
        archiveDirty = storageError
        nextTaskSave = Date().addingTimeInterval(30)
    }

    private func tasks(at now: Date) -> [Session] {
        archive.rows.values.map { item in
            var task = item
            if task.phase.isActive && now.timeIntervalSince(task.updated) >= (task.phase == .waiting ? 1800 : quietAfter) {
                task.phase = .quiet
                task.action = ""
            }
            return task
        }.sorted {
            if ($0.phase == .waiting) != ($1.phase == .waiting) { return $0.phase == .waiting }
            if $0.phase.isActive != $1.phase.isActive { return $0.phase.isActive }
            let left = $0.phase.isActive ? $0.started : $0.updated
            let right = $1.phase.isActive ? $1.started : $1.updated
            return left == right ? $0.id < $1.id : left > right
        }
    }

    private func scan(force: Bool = false) {
        autoreleasepool {
            if !loaded { load() }
            let now = Date()
            let before = archive
            var snapshot = Snapshot(updated: now)
            for provider in Provider.allCases where provider.roots.contains(where: { fm.isReadableFile(atPath: $0.path) }) {
                if provider == .codex {
                    scanCodex(&snapshot)
                } else {
                    scanLocal(provider, &snapshot)
                }
            }
            readers = readers.filter { liveFiles.contains($0.key) }
            liveFiles.removeAll(keepingCapacity: true)
            if before != archive { archiveDirty = true }
            if force || now >= nextTaskSave || before.rows.count != archive.rows.count ||
                before.legacy != archive.legacy || !snapshot.newlyFinished.isEmpty ||
                before.rows.contains(where: { $0.value.finishedAt != archive.rows[$0.key]?.finishedAt }) {
                saveTasks()
            }
            snapshot.storageError = storageError
            snapshot.tasks = tasks(at: now)

            if dirty && now >= nextSave {
                dirty = !save(cache, to: cacheFile)
                nextSave = now.addingTimeInterval(30)
            }
            if force || lastPublished?.tasks != snapshot.tasks || lastPublished?.sources != snapshot.sources
                || lastPublished?.storageError != snapshot.storageError
                || lastPublished?.indexing != snapshot.indexing || !snapshot.newlyFinished.isEmpty
                || now.timeIntervalSince(lastPublished?.updated ?? .distantPast) >= 60
                || lastPublished?.today != snapshot.today {
                lastPublished = snapshot
                let finished = snapshot
                DispatchQueue.main.async { [weak self] in self?.publish?(finished) }
            }
            let item = DispatchWorkItem { [weak self] in self?.scan() }
            next = item
            let busy = snapshot.tasks.contains { $0.phase == .thinking || $0.phase == .working }
            queue.asyncAfter(deadline: .now() + (snapshot.indexing ? 0.5 : (busy ? 3 : 7)), execute: item)
        }
    }

    private func read(_ session: Session) -> LogReader? {
        guard let url = session.file, let attr = try? fm.attributesOfItem(atPath: url.path),
              let size = attr[.size] as? Int, let date = attr[.modificationDate] as? Date else { return nil }
        let inode = attr[.systemFileNumber] as? Int ?? 0
        let reader: LogReader
        if let last = readers[url], inode == last.inode, size == last.size, date == last.date {
            return last.reader
        } else if let last = readers[url], inode == last.inode, size > last.size, url.pathExtension == "jsonl" {
            reader = last.reader
        } else {
            reader = LogReader(session)
        }
        do { try reader.read(url) } catch {
            readers[url] = nil
            return nil
        }
        readers[url] = FileState(reader: reader, size: size, date: date, inode: inode)
        return reader
    }

    private func accumulate(_ history: History, date: Date, into info: inout SourceStats) {
        info.add(history.days)
        if let quota = history.weekly, quota.recorded > (info.weekly?.recorded ?? .distantPast) { info.weekly = quota }
        if let quota = history.fiveHour, quota.recorded > (info.fiveHour?.recorded ?? .distantPast) { info.fiveHour = quota }
        if history.days.isEmpty { info.missingUsage += 1 }
        if date >= info.modelDate, !history.model.isEmpty {
            info.model = history.model
            info.modelDate = date
        }
    }

    private func collect(_ session: Session, _ snapshot: inout Snapshot) {
        let key = session.archiveKey
        let old = archive.rows[key]
        let retained = archive.legacy.remove(key) != nil || old != nil
        let stamp = session.finishedAt ?? session.updated
        guard stamp > (archive.dismissed[key] ?? .distantPast) else { return }
        if session.phase == .completed {
            guard retained || snapshot.updated.timeIntervalSince(stamp) <= lookback else { return }
            if let old, old.phase.isActive && old.started > stamp && old.started > session.started { return }
            if let last = old?.finishedAt, last > stamp { return }
            var task = session
            task.updated = stamp
            task.finishedAt = stamp
            task.action = ""
            archive.rows[key] = task
            archive.dismissed[key] = nil
            if stamp >= started && old?.finishedAt != stamp {
                snapshot.newlyFinished.append(task)
            }
        } else if session.phase.isActive {
            if let finished = old?.finishedAt, session.started <= finished { return }
            guard retained || (session.provider == .codex && locked.contains(key))
                || snapshot.updated.timeIntervalSince(session.updated) < (session.phase == .waiting ? 1800 : quietAfter) else { return }
            archive.rows[key] = session
            archive.dismissed[key] = nil
        } else {
            archive.rows[key] = nil
        }
    }

    private func fileSessions(_ provider: Provider) -> [Session] {
        var paths: [String: URL] = [:]
        let root = provider.roots[0]
        if provider == .claude {
            for url in files(root, matching: { $0.pathExtension == "jsonl" }) {
                let key = url.deletingPathExtension().lastPathComponent
                if let other = paths[key], modified(other) > modified(url) { continue }
                paths[key] = url
            }
        } else {
            var versions = [String: Int]()
            for url in files(root, matching: { $0.lastPathComponent.hasPrefix("session.") }) {
                let file = url.pathExtension == "zstd" ? url.deletingPathExtension() : url
                guard file.pathExtension == "jsonl" else { continue }
                let name = file.deletingPathExtension().lastPathComponent
                let version: Int
                if name == "session" {
                    version = 0
                } else if name.hasPrefix("session.v"), let n = Int(name.dropFirst(9)), n > 0 {
                    version = n
                } else { continue }
                let key = url.deletingLastPathComponent().lastPathComponent
                if let prior = versions[key], let previous = paths[key] {
                    if prior > version || (prior == version && modified(previous) >= modified(url)) { continue }
                }
                versions[key] = version
                paths[key] = url
            }
        }
        return paths.map { Session(source: provider, key: $0.key, updated: modified($0.value), file: $0.value) }
    }

    private func gravitySessions(_ info: inout SourceStats, killed: inout Set<String>) -> [Session] {
        var sessions = [String: Session]()
        var logs = [String: URL]()
        for root in Provider.gravity.roots {
            let db = root.appendingPathComponent("conversation_summaries.db")
            let sql = """
                SELECT conversation_id,title,status,strftime('%s',last_modified_time),
                       strftime('%s',last_user_input_time),not_fully_idle,killed FROM conversation_summaries
                """
            if fm.fileExists(atPath: db.path), !query(db, sql, { row in
                let key = row.text(0)
                let date = row.date(3)
                if let last = sessions[key], last.updated >= date { return }
                let running = row.text(2).contains("RUNNING") || row.number(5) == 1
                if row.number(6) != 0 { killed.insert(key) } else { killed.remove(key) }
                let phase: Phase = killed.contains(key) ? .idle : (running ? .working : .completed)
                sessions[key] = Session(source: .gravity, key: key, title: row.text(1).singleLine,
                                        phase: phase,
                                        started: row.number(4) > 0 ? row.date(4) : date, updated: date)
            }) { info.errors += 1 }
            let brain = root.appendingPathComponent("brain")
            for dir in (try? fm.contentsOfDirectory(at: brain, includingPropertiesForKeys: nil)) ?? [] {
                let folder = dir.appendingPathComponent(".system_generated/logs")
                let key = dir.lastPathComponent
                for name in ["transcript_full.jsonl", "transcript.jsonl"] {
                    let file = folder.appendingPathComponent(name)
                    if fm.fileExists(atPath: file.path) {
                        if let previous = logs[key], modified(previous) >= modified(file) { break }
                        logs[key] = file
                        break
                    }
                }
            }
        }
        for (key, url) in logs where sessions[key] == nil {
            sessions[key] = Session(source: .gravity, key: key, updated: modified(url))
        }
        return sessions.map { key, row in
            var session = row
            session.file = logs[key]
            return session
        }
    }

    private func scanLocal(_ provider: Provider, _ snapshot: inout Snapshot) {
        var info = SourceStats(detected: true)
        var killed = Set<String>()
        let items = provider == .gravity ? gravitySessions(&info, killed: &killed) : fileSessions(provider)
        info.sessions = items.count
        var deadline: Date?
        for var task in items.sorted(by: { $0.updated > $1.updated }) {
            let fileDate = task.file.map(modified) ?? task.updated
            let stamp = max(fileDate, task.updated)
            let tracked = archive.rows[task.archiveKey]?.phase.isActive == true ||
                archive.legacy.contains(task.archiveKey) || snapshot.updated.timeIntervalSince(stamp) <= lookback
            if let file = task.file {
                if !tracked, let saved = cache[task.id], saved.updated == fileDate, !saved.error {
                    accumulate(saved.history, date: stamp, into: &info)
                    continue
                }
                if !tracked {
                    if let deadline, Date() >= deadline {
                        snapshot.indexing = true
                        continue
                    }
                    if deadline == nil { deadline = Date().addingTimeInterval(0.12) }
                }
                guard let reader = read(task) else {
                    info.errors += 1
                    info.missingUsage += 1
                    if provider == .gravity && task.phase != .idle { collect(task, &snapshot) }
                    continue
                }
                let history = reader.result
                accumulate(history, date: stamp, into: &info)
                if tracked {
                    liveFiles.insert(file)
                } else {
                    cache[task.id] = Cached(tokenCount: history.total, updated: fileDate, history: history, error: false)
                    dirty = true
                    readers[file] = nil
                }
                let detail = reader.session
                if provider != .gravity {
                    guard reader.hasState else { continue }
                    task = detail
                    task.updated = fileDate
                } else {
                    task.model = detail.model
                    task.tokens = detail.tokens
                    if !killed.contains(task.key) && reader.hasState && (task.phase == .idle || fileDate > task.updated.addingTimeInterval(2)
                        || (task.phase.isActive && detail.phase.isActive)) {
                        task.phase = detail.phase
                        task.action = detail.action
                        task.updated = stamp
                        task.finishedAt = detail.finishedAt
                        task.started = detail.started
                    }
                }
            } else {
                info.missingUsage += 1
            }
            collect(task, &snapshot)
        }
        snapshot.sources[provider] = info
    }

    private func codexRecords(_ now: Date) -> Bool {
        let roots = Codex.roots
        let base = roots[0].deletingLastPathComponent()
        let db = base.appendingPathComponent("state_5.sqlite")
        let names = (try? fm.contentsOfDirectory(atPath: Codex.writerLocks.path)) ?? []
        let current = Set(names.filter { $0.hasSuffix(".lock") }.map { String($0.dropLast(5)) }
            .filter { UUID(uuidString: $0) != nil })
        let full = now.timeIntervalSince(refreshDate) >= 180 || now < refreshDate
        var requested = current.subtracting(locked)
        if full {
            requested = current.union(archive.legacy.filter { !$0.contains(":") })
            requested.formUnion(archive.rows.values.filter { $0.provider == .codex && $0.phase.isActive }.map(\.key))
        }
        let since = Int((full ? now.addingTimeInterval(-lookback) : lastQuery.addingTimeInterval(-5)).timeIntervalSince1970)
        let ids = requested.compactMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        let include = ids.isEmpty ? "" : " OR id IN ('" + ids.joined(separator: "','") + "')"
        var found: [String: Record] = [:]
        let sql = """
            SELECT id,rollout_path,updated_at,tokens_used,model,
                   substr(coalesce(nullif(name,''),title),1,200),archived,
                   source,originator,cwd,created_at
            FROM threads WHERE \(full ? "tokens_used>0 OR " : "")updated_at >= \(since)\(include)
            """
        let queried = query(db, sql, { row in
            let key = row.text(0)
            let url = URL(fileURLWithPath: row.text(1)).standardizedFileURL
            guard roots.contains(where: { url.path.hasPrefix($0.path + "/") }) else { return }
            found[key] = Record(key: key, file: url, date: row.date(2), tokens: row.number(3),
                                model: row.text(4), title: row.text(5).singleLine, archived: row.number(6) == 1,
                                origin: CodexOrigin(source: row.text(7), originator: row.text(8)),
                                cwd: row.text(9), created: row.date(10))
        })
        if queried {
            lastQuery = now
            if full || found.keys.contains(where: { records[$0] == nil }) {
                _ = query(db, "SELECT count(*) FROM threads") { recordCount = $0.number(0) }
            }
        } else if full {
            found.removeAll()
            for root in roots {
                for url in files(root, matching: { $0.pathExtension == "jsonl" || $0.lastPathComponent.hasSuffix(".jsonl.zst") }) {
                    let key = String(url.lastPathComponent.components(separatedBy: ".jsonl")[0].suffix(36))
                    found[key] = Record(key: key, file: url, date: modified(url), tokens: 0,
                                        model: "", title: "", archived: root == roots[1])
                }
            }
            if found.isEmpty && !records.isEmpty { return false }
            recordCount = found.count
            lastQuery = now
        } else {
            found.removeAll()
        }
        locked = current

        let dir = roots[0].appendingPathComponent(dayFolder.string(from: now))
        let change = modified(dir)
        if full || change != lastDirectoryChange || !queried {
            lastDirectoryChange = change
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                where url.pathExtension == "jsonl" {
                let date = modified(url)
                guard now.timeIntervalSince(date) <= lookback else { continue }
                let key = String(url.deletingPathExtension().lastPathComponent.suffix(36))
                if var known = found[key] ?? records[key] {
                    known.date = max(known.date, date)
                    known.file = url
                    found[key] = known
                } else {
                    found[key] = Record(key: key, file: url, date: date, tokens: 0, model: "", title: "", archived: false)
                }
            }
        }

        if full {
            records = found
            refreshDate = now
            cache = cache.filter { ($0.key.contains(":") || records[$0.key] != nil) && !$0.value.error }
            watched.removeAll()
            rebuild = true
        } else {
            records.merge(found, uniquingKeysWith: { _, new in new })
        }
        for row in found.values {
            if row.archived && !archive.legacy.contains(row.key) && archive.rows[row.key]?.phase.isActive != true {
                requested.remove(row.key)
                watched.remove(row.key)
                rebuild = true
                continue
            }
            let lastSeen = archive.rows[row.key]?.updated ?? archive.dismissed[row.key] ?? .distantPast
            if !full || now.timeIntervalSince(row.date) < quietAfter ||
                (now.timeIntervalSince(row.date) <= lookback && row.date > lastSeen) {
                requested.insert(row.key)
            }
        }
        for key in requested where records[key] != nil {
            if watched.insert(key).inserted { rebuild = true }
        }
        return queried || !fm.fileExists(atPath: db.path)
    }

    private func item(for record: Record) -> Session {
        var file = record.file
        if file.pathExtension == "jsonl", !fm.fileExists(atPath: file.path) {
            file = file.appendingPathExtension("zst")
        }
        return Session(key: record.key, title: record.title, model: record.model, cwd: record.cwd,
                       updated: record.date, file: file, origin: record.origin, created: record.created)
    }

    private func indexHistory(_ snapshot: inout Snapshot) {
        var incomplete = false
        var info = SourceStats()
        let deadline = Date().addingTimeInterval(0.15)
        for record in records.values where !watched.contains(record.key) {
            var history = History()
            if let saved = cache[record.key], saved.tokenCount == record.tokens, saved.updated == record.date {
                history = saved.history
                if saved.error { info.errors += 1 }
            } else if Date() < deadline {
                var failed = false
                let session = item(for: record)
                if let path = session.file {
                    autoreleasepool {
                        let reader = LogReader(session, historic: true)
                        do {
                            try reader.read(path)
                            history = reader.result
                        } catch {
                            failed = true
                            info.errors += 1
                        }
                    }
                }
                cache[record.key] = Cached(tokenCount: record.tokens, updated: record.date, history: history, error: failed)
                dirty = true
            } else {
                incomplete = true
            }
            if history.model.isEmpty { history.model = record.model }
            if history.reconcile(to: record.tokens, on: record.date) { info.estimatedDates += 1 }
            accumulate(history, date: record.date, into: &info)
        }
        backgroundStats = info
        rebuild = incomplete
        if incomplete { snapshot.indexing = true }
    }

    private func latestTurns() -> [String: LatestTurn] {
        let keys = watched.compactMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        guard !keys.isEmpty else { return [:] }
        let db = Codex.roots[0].deletingLastPathComponent().appendingPathComponent("thread_history_1.sqlite")
        let sql = """
            SELECT p.thread_id, t.status, t.started_at, t.completed_at, p.next_rollout_byte_offset
            FROM thread_history_projection_state p
            JOIN thread_turns t ON t.rowid = (
                SELECT rowid FROM thread_turns WHERE thread_id = p.thread_id ORDER BY rollout_ordinal DESC LIMIT 1
            )
            WHERE p.thread_id IN ('\(keys.joined(separator: "','"))') AND t.started_at > 0
            """
        var turns = [String: LatestTurn]()
        let ok = query(db, sql) { row in
            turns[row.text(0)] = LatestTurn(status: row.text(1), start: row.date(2),
                                            end: row.date(3), offset: row.number(4))
        }
        return ok ? turns : [:]
    }

    private func scanCodex(_ snapshot: inout Snapshot) {
        let now = snapshot.updated
        let success = codexRecords(now)
        if rebuild { indexHistory(&snapshot) }
        var info = backgroundStats
        info.detected = true
        if !success { info.errors += 1 }
        info.sessions = max(records.count, recordCount)
        info.missingUsage += info.sessions - records.count
        let turns = latestTurns()
        for key in watched {
            guard let record = records[key] else { continue }
            let session = item(for: record)
            var history = History()
            if let file = session.file, let reader = read(session) {
                liveFiles.insert(file)
                var task = reader.session
                if !record.title.isEmpty { task.title = record.title }
                if record.origin != .unknown { task.origin = record.origin }
                if !record.cwd.isEmpty { task.cwd = record.cwd }
                if task.created == .distantPast { task.created = record.created }
                task.updated = max(record.date, readers[file]?.date ?? record.date)
                // The projection can lag a growing rollout. Only reconcile the same file revision.
                if file.pathExtension == "jsonl", let turn = turns[key], turn.offset == readers[file]?.size {
                    turn.reconcile(&task)
                }
                history = reader.result
                if history.days.isEmpty || (!task.phase.isActive && task.updated.timeIntervalSince(record.date) < 1) {
                    if history.reconcile(to: record.tokens, on: record.date) { info.estimatedDates += 1 }
                }
                task.tokens = history.total
                if reader.hasState || task.phase != .idle {
                    if record.archived && task.phase.isActive { task.phase = .idle }
                    collect(task, &snapshot)
                }
            } else {
                info.errors += 1
                if history.reconcile(to: record.tokens, on: record.date) { info.estimatedDates += 1 }
            }
            if history.model.isEmpty { history.model = record.model }
            accumulate(history, date: record.date, into: &info)
        }
        snapshot.sources[.codex] = info
    }
}
