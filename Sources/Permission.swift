import AppKit

enum Decision { case allow, deny, deferToClient }

final class Review: Identifiable {
    let id = UUID()
    let sessionID: String
    let caller: pid_t
    let command: String
    let reason: String
    let cwd: String
    let deadline = Date().addingTimeInterval(100)
    let signal = DispatchSemaphore(value: 0)
    private(set) var answer: Decision?

    init?(_ input: JSON) {
        guard input.string("hook_event_name") == "PermissionRequest", input.string("tool_name") == "Bash" else { return nil }
        let tool = input.object("tool_input")
        command = tool.string("command")
        caller = input["islandCaller"] as? pid_t ?? 0
        sessionID = input.string("session_id")
        guard !command.isEmpty, !sessionID.isEmpty else { return nil }
        reason = tool.string("description")
        cwd = input.string("cwd")
    }

    func decide(_ choice: Decision) {
        guard answer == nil else { return }
        answer = Date() < deadline ? choice : .deferToClient
        signal.signal()
    }
}

private func jsonText(_ object: JSON) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
}

private func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func socketURL(_ pid: pid_t) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("agent-island-\(pid).sock")
}

private func endpoint(_ socket: Int32, _ path: String, bind: Bool) -> Bool {
    var address = sockaddr_un()
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    address.sun_len = UInt8(size)
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            (bind ? Darwin.bind(socket, $0, size) : Darwin.connect(socket, $0, size)) == 0
        }
    }
}

private func configure(_ fd: Int32, seconds: Int, expectedPeer: pid_t? = nil) -> Bool {
    var peer: pid_t = 0
    var length = socklen_t(MemoryLayout.size(ofValue: peer))
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0, peer > 1 else { return false }
    if let expectedPeer {
        guard peer == expectedPeer else { return false }
    } else {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(peer, &path, UInt32(path.count)) > 0,
              URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath() ==
                Bundle.main.executableURL?.resolvingSymlinksInPath() else { return false }
    }
    var user: uid_t = 0
    var group: gid_t = 0
    guard getpeereid(fd, &user, &group) == 0, user == getuid() else { return false }
    var flag: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag)))
    var timeout = timeval(tv_sec: seconds, tv_usec: 0)
    let size = socklen_t(MemoryLayout.size(ofValue: timeout))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
    return true
}

private func receive(_ fd: Int32) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while data.count <= 256 * 1024 {
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n == 0 { return data }
        guard n > 0 else { return nil }
        data.append(contentsOf: buffer.prefix(n))
    }
    return nil
}

private func sendData(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
            let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
            if n <= 0 { return false }
            sent += n
        }
        return shutdown(fd, SHUT_WR) == 0
    }
}

final class PermissionChannel {
    static let flag = "--claude-permission"
    private let path = socketURL(getpid()).path
    private let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    private let slots = DispatchSemaphore(value: 8)
    var onRequest: ((Review) -> Void)?
    var onFinish: ((UUID) -> Void)?
    private(set) var ready = false

    static var launchCommand: String {
        let executable = Bundle.main.executableURL!.path
        let hook: JSON = ["type": "command", "command": "\(quoted(executable)) \(flag)", "timeout": 115]
        let config: JSON = ["hooks": ["PermissionRequest": [["matcher": "Bash", "hooks": [hook]]]]]
        return "claude --settings " + quoted(jsonText(config))
    }

    static func parentApplication(of parent: pid_t) -> NSRunningApplication? {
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

    static func respond() -> String {
        guard let bundle = Bundle.main.bundleIdentifier,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                .first(where: { $0.processIdentifier != getpid() && $0.bundleURL == Bundle.main.bundleURL }),
              let raw = receive(STDIN_FILENO),
              let event = (try? JSONSerialization.jsonObject(with: raw)) as? JSON,
              let request = Review(event) else { return "{}" }
        var input: JSON = ["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                           "session_id": request.sessionID, "cwd": request.cwd,
                           "tool_input": ["command": request.command, "description": request.reason]]
        input["islandCaller"] = parentApplication(of: getppid())?.processIdentifier ?? 0
        let data = Data(jsonText(input).utf8)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return "{}" }
        defer { Darwin.close(fd) }
        guard endpoint(fd, socketURL(app.processIdentifier).path, bind: false),
              configure(fd, seconds: 105, expectedPeer: app.processIdentifier), sendData(fd, data), let response = receive(fd) else { return "{}" }
        var decision: JSON
        switch String(decoding: response, as: UTF8.self) {
        case "allow": decision = ["behavior": "allow"]
        case "deny": decision = ["behavior": "deny", "message": "用户拒绝了这次命令请求。"]
        default: return "{}"
        }
        return jsonText(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
    }

    func start() {
        guard listener >= 0, endpoint(listener, path, bind: true) else { return }
        guard chmod(path, 0o600) == 0, listen(listener, 8) == 0 else { unlink(path); return }
        ready = true
        DispatchQueue.global(qos: .utility).async { [self] in
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 && errno == EINTR { continue }
                guard fd >= 0 else { break }
                guard slots.wait(timeout: .now()) == .success else { Darwin.close(fd); continue }
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    defer { Darwin.close(fd); slots.signal() }
                    guard configure(fd, seconds: 3), let data = receive(fd),
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
                          let request = Review(json) else { return }
                    DispatchQueue.main.async { self.onRequest?(request) }
                    let signalled = request.signal.wait(timeout: .now() + 100) == .success
                    var response = "defer"
                    if signalled, Date() < request.deadline {
                        if request.answer == .allow { response = "allow" }
                        if request.answer == .deny { response = "deny" }
                    }
                    _ = sendData(fd, Data(response.utf8))
                    DispatchQueue.main.async { self.onFinish?(request.id) }
                }
            }
        }
    }

    func close() {
        if ready { unlink(path) }
        if listener >= 0 { Darwin.close(listener) }
    }
}
