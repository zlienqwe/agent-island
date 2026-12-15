import AppKit

enum NavigationResult {
    case focused, cancelled, copy, unavailable, permissionDenied, unsupported, failed
}

private struct TerminalTarget {
    let pid: pid_t
    let tty: String
    let app: NSRunningApplication
    let started: Date
    let directory: String

    init?(_ pid: pid_t) {
        var info = proc_bsdinfo()
        var name = [CChar](repeating: 0, count: 64)
        guard codexTerminal(pid, &info, &name, Int32(name.count)) != 0 else { return nil }
        let device = String(cString: name)
        guard device.range(of: #"^tty[a-zA-Z0-9]+$"#, options: .regularExpression) != nil,
              let host = Self.parentApplication(of: pid_t(info.pbi_ppid)),
              host.bundleIdentifier != "com.openai.codex" else { return nil }
        self.pid = pid
        tty = "/dev/" + device
        app = host
        started = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        directory = codexDirectory(pid, &path, path.count) == 0 ? "" : String(cString: path)
    }

    private static func parentApplication(of parent: pid_t) -> NSRunningApplication? {
        var pid = parent
        for _ in 0..<16 where pid > 1 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { break }
            pid = pid_t(info.pbsi_ppid)
        }
        return nil
    }

    var signature: String {
        "\(pid):\(started.timeIntervalSince1970):\(app.processIdentifier):\(tty)"
    }

    func matches(_ other: Self) -> Bool {
        pid == other.pid && started == other.started && tty == other.tty &&
            app.processIdentifier == other.app.processIdentifier
    }

    private static func launchMatch(_ session: Session, among targets: [Self], cwd: String) -> Self? {
        // With the shared app server, the daemon holds every rollout. A resume creates a new writer lock.
        guard UUID(uuidString: session.key) != nil,
              let files = try? FileManager.default.contentsOfDirectory(at: Codex.writerLocks,
                  includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) else { return nil }
        let dates = files.compactMap { url -> (String, Date)? in
            let key = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "lock", UUID(uuidString: key) != nil,
                  let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
            return (key, date)
        }
        guard let opened = dates.first(where: { $0.0 == session.key })?.1 else { return nil }
        let launches = targets.filter { (0...60).contains(opened.timeIntervalSince($0.started)) }
        guard launches.count == 1, let target = launches.first,
              !dates.contains(where: { $0.0 != session.key && (0...60).contains($0.1.timeIntervalSince(target.started)) })
        else { return nil }
        if !cwd.isEmpty && target.directory == cwd { return target }
        // A resumed TUI can run outside the original project directory.
        let marker = Codex.writerLocks.deletingLastPathComponent()
            .appendingPathComponent("tui-thread-reference-capabilities").appendingPathComponent(session.key)
        guard let attached = try? marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              abs(opened.timeIntervalSince(attached)) < 2 else { return nil }
        return target
    }

    static func matching(_ session: Session) -> (candidates: [Self], exact: Bool, launch: Self?) {
        let scope = UInt32(PROC_UID_ONLY)
        let capacity = Int(proc_listpids(scope, getuid(), nil, 0)) / MemoryLayout<pid_t>.stride + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = pids.withUnsafeMutableBytes { proc_listpids(scope, getuid(), $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return ([], false, nil) }
        let all = pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride).compactMap(Self.init)
        guard !all.isEmpty else { return ([], false, nil) }
        if let file = session.file {
            let n = pids.withUnsafeMutableBytes { proc_listpidspath(scope, getuid(), file.path, 0, $0.baseAddress, Int32($0.count)) }
            if n > 0 {
                let writers = Set(pids.prefix(Int(n) / MemoryLayout<pid_t>.stride))
                let exact = all.filter { writers.contains($0.pid) }
                if !exact.isEmpty { return (exact, true, nil) }
            }
        }
        let cwd = session.cwd.isEmpty ? "" : URL(fileURLWithPath: session.cwd).resolvingSymlinksInPath().path
        let candidates = all.sorted {
            if ($0.directory == cwd) != ($1.directory == cwd) { return $0.directory == cwd }
            return abs(session.created.timeIntervalSince($0.started)) < abs(session.created.timeIntervalSince($1.started))
        }
        return (candidates, false, launchMatch(session, among: all, cwd: cwd))
    }

    func focus() -> NavigationResult {
        guard let current = TerminalTarget(pid), matches(current) else { return .unavailable }
        let script: String
        switch app.bundleIdentifier {
        case "com.googlecode.iterm2":
            script = """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with pane in sessions of t
                                if (tty of pane) is "\(tty)" then
                                    set miniaturized of w to false
                                    select w
                                    select t
                                    select pane
                                    activate
                                    repeat 10 times
                                        if (tty of current session of current window) is "\(tty)" then return true
                                        delay 0.05
                                    end repeat
                                    return false
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return false
                """
        case "com.apple.Terminal":
            script = """
                tell application id "com.apple.Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (tty of t) is "\(tty)" then
                                set selected of t to true
                                set miniaturized of w to false
                                set index of w to 1
                                activate
                                repeat 10 times
                                    if (tty of selected tab of front window) is "\(tty)" then return true
                                    delay 0.05
                                end repeat
                                return false
                            end if
                        end repeat
                    end repeat
                end tell
                return false
                """
        default: return .unsupported
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "with timeout of 5 seconds\n\(script)\nend timeout"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return .failed }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let response = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0 && response == "true" { return .focused }
        return response.contains("-1743") ? .permissionDenied : .failed
    }
}

final class TerminalNavigation: NSObject {
    private let queue = DispatchQueue(label: "local.agentisland.terminal", qos: .userInitiated)
    private var bindings = UserDefaults.standard.dictionary(forKey: "terminalBindings") as? [String: String] ?? [:]
    private var selection: TerminalTarget?
    private weak var activeMenu: NSMenu?
    private(set) var busy = false

    func cancelMenu() { activeMenu?.cancelTracking() }

    func open(_ session: Session, choose: Bool = false, completion: @escaping (NavigationResult) -> Void) {
        guard !busy else { return }
        busy = true
        queue.async { [self] in
            let result = TerminalTarget.matching(session)
            DispatchQueue.main.async { [self] in
                let targets = result.candidates
                let remembered = targets.first { $0.signature == bindings[session.key] }
                let target: TerminalTarget
                if !choose, result.exact, targets.count == 1 {
                    target = targets[0]
                } else if !choose, let remembered {
                    target = remembered
                } else if !choose, let launch = result.launch, !bindings.values.contains(launch.signature) {
                    target = launch
                } else {
                    guard !targets.isEmpty, offer(targets, for: session, suggested: result.launch), let selection else {
                        busy = false
                        completion(targets.isEmpty ? .unavailable : (copyRequested ? .copy : .cancelled))
                        return
                    }
                    target = selection
                }
                queue.async { [self] in
                    let outcome = target.focus()
                    DispatchQueue.main.async { [self] in
                        busy = false
                        if outcome == .focused {
                            bindings = bindings.filter { $0.value != target.signature }
                            bindings[session.key] = target.signature
                        } else if outcome == .unavailable, bindings[session.key] == target.signature {
                            bindings[session.key] = nil
                        }
                        UserDefaults.standard.set(bindings, forKey: "terminalBindings")
                        completion(outcome)
                    }
                }
            }
        }
    }

    func retainBindings(for tasks: [Session]) {
        guard !bindings.isEmpty else { return }
        let keys = Set(tasks.map(\.key))
        let kept = bindings.filter { keys.contains($0.key) }
        if kept.count != bindings.count {
            bindings = kept
            UserDefaults.standard.set(kept, forKey: "terminalBindings")
        }
    }

    private var copyRequested = false

    private func offer(_ targets: [TerminalTarget], for session: Session, suggested: TerminalTarget?) -> Bool {
        let menu = NSMenu()
        activeMenu = menu
        defer { activeMenu = nil }
        menu.addItem(withTitle: "选择此会话所在的终端", action: nil, keyEquivalent: "")
        for target in targets {
            let time = target.started.formatted(.dateTime.month().day().hour().minute().second())
            let hint = suggested?.pid == target.pid ? "（启动时间接近）" : (target.directory == session.cwd ? "（同目录）" : "")
            let label = "\(target.app.localizedName ?? "终端") · \(target.tty) · \(time)" + hint
            let entry = menu.addItem(withTitle: label, action: #selector(selectTarget(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = target
            if bindings[session.key] == target.signature { entry.state = .on }
        }
        menu.addItem(.separator())
        let copy = menu.addItem(withTitle: "复制 codex resume 命令", action: #selector(selectTarget(_:)), keyEquivalent: "")
        copy.target = self
        selection = nil
        copyRequested = false
        return menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func selectTarget(_ item: NSMenuItem) {
        selection = item.representedObject as? TerminalTarget
        copyRequested = selection == nil
    }
}
