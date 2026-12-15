import AppKit
import SwiftUI

enum Page: Equatable {
    case compact, tasks, stats, settings
}

final class Island: ObservableObject {
    @Published var page = Page.compact { didSet { layout?() } }
    @Published var pinned = false { didSet { layout?() } }
    @Published var snapshot = Snapshot() { didSet { layout?() } }
    @Published var listRevision = 0
    @Published var notice = ""
    @Published var camera: CGFloat = 0
    @Published var top: CGFloat = 38
    @Published var windowSize = CGSize(width: 126, height: 36)
    @Published var hoverEnabled = !UserDefaults.standard.bool(forKey: "clickOnly") {
        didSet { UserDefaults.standard.set(!hoverEnabled, forKey: "clickOnly") }
    }
    @Published var privateTitles = UserDefaults.standard.bool(forKey: "privateTitles") {
        didSet { UserDefaults.standard.set(privateTitles, forKey: "privateTitles") }
    }
    @Published var completedCollapsed = UserDefaults.standard.bool(forKey: "completedCollapsed") {
        didSet {
            UserDefaults.standard.set(completedCollapsed, forKey: "completedCollapsed")
            layout?()
        }
    }
    @Published var reminders = !UserDefaults.standard.bool(forKey: "disableReminders") {
        didSet {
            UserDefaults.standard.set(!reminders, forKey: "disableReminders")
            if !reminders { recent.removeAll() }
        }
    }
    @Published private(set) var recent = [Session]() { didSet { layout?() } }
    private var hideReminder: DispatchWorkItem?
    var layout: (() -> Void)?
    let navigation = TerminalNavigation()
    let monitor = Monitor()
    var lastPage = Page.tasks
    var hold = Date.distantPast
    var suppressHover = false
    var ready = false

    var sessions: [Session] { snapshot.tasks }
    var activeSessions: [Session] { sessions.filter { $0.phase.isActive } }

    var completedSessions: [Session] { sessions.filter { $0.phase == .completed } }
    var listHeight: CGFloat {
        if sessions.isEmpty { return 84 }
        let active = activeSessions.count
        let finished = sessions.count - active
        let headers = (active > 0 ? 1 : 0) + (finished > 0 ? 1 : 0)
        let visible = active + (completedCollapsed ? 0 : finished)
        return CGFloat(28 * headers + 56 * min(visible, 6) - 6)
    }

    var reminderLabel: String {
        guard let first = recent.first else { return "" }
        if recent.count > 1 { return "\(recent.count) 个任务已完成" }
        return privateTitles ? "Codex 任务已完成" : "已完成 · " + first.label
    }

    func dismiss(_ items: [Session]) {
        let ids = Set(items.map(\.id))
        snapshot.tasks.removeAll { ($0.phase == .completed || $0.phase == .quiet) && ids.contains($0.id) }
        recent.removeAll { ids.contains($0.id) }
        monitor.dismiss(items)
    }

    func start() {
        monitor.publish = { [weak self] snap in
            guard let self else { return }
            ready = true
            snapshot = snap
            if !snap.indexing { navigation.retainBindings(for: snap.tasks) }
            if !recent.isEmpty {
                recent.removeAll { task in !snap.tasks.contains { $0.id == task.id && $0.finishedAt == task.finishedAt } }
            }
            guard reminders && !snap.newlyFinished.isEmpty else { return }
            recent.append(contentsOf: snap.newlyFinished)
            hideReminder?.cancel()
            let hide = DispatchWorkItem { [weak self] in self?.recent.removeAll() }
            hideReminder = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: hide)
        }
        monitor.refresh()
    }

    func show(_ target: Page) {
        hold = Date().addingTimeInterval(1.1)
        if target == .settings && page != .settings { lastPage = page }
        if target == .compact {
            pinned = false
            suppressHover = true
        }
        if page != target { page = target }
    }

    func copy(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = message
        hold = Date().addingTimeInterval(2)
        layout?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.notice == message { self?.notice = "" }
        }
    }

    func open(_ item: Session, choose: Bool = false) {
        if item.origin == .cli {
            navigation.open(item, choose: choose) { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .focused:
                    if !pinned && page == .tasks { show(.compact) }
                case .cancelled: break
                case .unavailable: resume(item.key, message: "未定位到终端，已复制 codex resume 命令")
                case .copy: resume(item.key)
                case .permissionDenied: resume(item.key, message: "请在系统设置中允许自动化控制终端，已复制恢复命令")
                case .unsupported: resume(item.key, message: "该终端暂不支持定位标签页，已复制恢复命令")
                case .failed: resume(item.key, message: "未能选中终端标签页，已复制恢复命令")
                }
                layout?()
            }
            return
        }
        if item.origin == .desktop, UUID(uuidString: item.key) != nil,
           let url = URL(string: "codex://threads/\(item.key)"), NSWorkspace.shared.open(url) {
            if !pinned { show(.compact) }
            return
        }
        resume(item.key)
    }

    func resume(_ id: String, message: String = "已复制恢复会话命令") {
        guard !id.isEmpty, id.range(of: #"^[a-zA-Z0-9_\-]+$"#, options: .regularExpression) != nil else { return }
        copy("codex resume " + id, message: message)
    }
}

private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.18 }
}

private final class IslandHost<Content: View>: NSHostingView<Content> {
    var pointerChanged: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let rect = bounds.insetBy(dx: 10, dy: 0)
        guard tracking?.rect != rect else { return }
        DispatchQueue.main.async { [weak self] in self?.syncPointerArea() }
    }

    func syncPointerArea(force: Bool = false) {
        let rect = bounds.insetBy(dx: 10, dy: 0)
        guard force || tracking?.rect != rect else { return }
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard bounds.width > 20, bounds.height > 0 else { return }
        let area = NSTrackingArea(rect: rect,
                                  options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === tracking { pointerChanged?() }
        else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === tracking { pointerChanged?() }
        else { super.mouseExited(with: event) }
    }
}

private final class Delegate: NSObject, NSApplicationDelegate {
    private let state = Island()
    private let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
    private var status: NSStatusItem?
    private var hoverWork: DispatchWorkItem?
    private var restoreWork: DispatchWorkItem?
    private var restorePointer: (() -> Void)?
    private var layoutPending = false
    private var target = NSRect.zero
    private var previousPage = Page.compact

    func applicationDidFinishLaunching(_ notification: Notification) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        let launched = NSRunningApplication.current.launchDate ?? Date()
        if running.contains(where: { $0.processIdentifier != getpid() && ($0.launchDate ?? launched) < launched }) {
            NSApp.terminate(nil)
            return
        }
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        panel.isMovable = false
        panel.appearance = NSAppearance(named: .darkAqua)
        reposition()
        let hosting = IslandHost(rootView: IslandView().environmentObject(state))
        hosting.sizingOptions = []
        hosting.pointerChanged = { [weak self] in self?.hover() }
        restorePointer = { [weak hosting] in hosting?.syncPointerArea(force: true) }
        panel.contentView = hosting
        state.layout = { [weak self] in self?.scheduleLayout() }
        panel.orderFrontRegardless()
        createMenu()
        state.start()
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resumeSession(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(resumeSession(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, panel.isKeyWindow else { return event }
            if event.keyCode == 53 { state.show(.compact); return nil }
            return event
        }
    }

    @objc private func displayChanged(_ notification: Notification) { scheduleLayout() }

    private func scheduleLayout() {
        guard !layoutPending else { return }
        layoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            layoutPending = false
            reposition()
        }
    }

    @objc private func resumeSession(_ notification: Notification) {
        restoreWork?.cancel()
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            state.navigation.cancelMenu()
            state.suppressHover = false
            state.listRevision += 1
            state.monitor.refresh()
            reposition(restoring: true)
            restorePointer?()
            panel.orderFrontRegardless()
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func reposition(restoring: Bool = false) {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
        let notch = screen.safeAreaInsets.top
        let left = screen.auxiliaryTopLeftArea?.maxX
        let right = screen.auxiliaryTopRightArea?.minX
        let camera = notch > 0 ? max(160, (right ?? 0) - (left ?? 0)) : 0
        let top = max(38, notch + 6)
        let width: CGFloat
        let height: CGFloat
        switch state.page {
        case .compact:
            width = max((camera > 0 ? camera + 130 : 126) + 24, state.recent.isEmpty ? 0 : 380)
            height = max(36, notch + 3) + (state.recent.isEmpty ? 0 : 36)
        case .tasks:
            width = 550
            height = top + 8 + state.listHeight + 48
        case .stats:
            width = 550
            height = top + 390
        case .settings:
            width = 550
            height = top + 146
        }
        let size = CGSize(width: min(width, screen.frame.width), height: min(height, screen.frame.height - 40))
        let rect = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
                          width: size.width, height: size.height)
        if state.camera != camera { state.camera = camera }
        if state.top != top { state.top = top }
        if state.windowSize != size { state.windowSize = size }
        let changed = previousPage != state.page
        previousPage = state.page
        if restoring || rect != target || panel.frame != rect {
            target = rect
            let animate = !restoring && panel.isVisible && (changed || state.page == .compact)
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.setFrame(rect, display: animate, animate: animate)
            panel.contentView?.needsDisplay = true
            panel.invalidateShadow()
        }
        if changed {
            switch state.page {
            case .settings: panel.makeKeyAndOrderFront(nil)
            case .compact: panel.resignKey()
            default: break
            }
        }
        hover()
    }

    private func hover() {
        hoverWork?.cancel()
        let inside = target.insetBy(dx: 10, dy: 0).contains(NSEvent.mouseLocation)
        if !inside { state.suppressHover = false }
        let delay: TimeInterval
        if inside {
            guard state.page == .compact, state.hoverEnabled, !state.suppressHover else { return }
            delay = 0.16
        } else {
            guard !state.pinned, !state.navigation.busy, state.page == .tasks || state.page == .stats else { return }
            delay = max(0.5, state.hold.timeIntervalSinceNow)
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard inside == target.insetBy(dx: 10, dy: 0).contains(NSEvent.mouseLocation) else { hover(); return }
            guard !state.navigation.busy else { return }
            if !inside && state.hold > Date() { hover(); return }
            state.show(inside ? .tasks : .compact)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func createMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Agent Island")
        let menu = NSMenu()
        for (name, action) in [("会话", #selector(tasks)), ("用量总览", #selector(stats)),
                               ("设置…", #selector(settings)), ("退出 Agent Island", #selector(quit))] {
            if action == #selector(quit) { menu.addItem(.separator()) }
            let entry = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
            entry.target = self
        }
        item.menu = menu
        status = item
    }

    @objc private func tasks() { state.show(.tasks) }
    @objc private func stats() { state.show(.stats) }
    @objc private func settings() { state.show(.settings) }
    @objc private func quit() { NSApp.terminate(nil) }
}

@main
struct AgentIsland {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--claude-permission" {
            print("{}")
            return
        }
        let app = NSApplication.shared
        let delegate = Delegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
