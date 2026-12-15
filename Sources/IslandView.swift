import SwiftUI

extension Phase {
    var color: Color {
        switch self {
        case .thinking: return Color(red: 0.71, green: 0.54, blue: 1)
        case .working: return Color(red: 0.37, green: 0.9, blue: 0.92)
        case .quiet: return .orange
        case .completed: return .live
        case .idle: return .secondary
        }
    }
}

extension Color {
    static let muted = Color.white.opacity(0.68)
    static let dim = Color.white.opacity(0.51)
    static let live = Color(red: 0.28, green: 0.85, blue: 0.48)
}

struct CodexBadge: View {
    var size: CGFloat = 16
    private static let icon = Bundle.main.url(forResource: "codex", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        (Self.icon.map { Image(nsImage: $0) } ?? Image(systemName: "terminal"))
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityLabel("Codex")
    }
}

struct Orb: View {
    let phase: Phase
    var size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var glowing = false

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [phase.color, phase.color.opacity(0.53), .black.opacity(0.84)],
                                 center: .center, startRadius: 0, endRadius: size * 0.54))
            .overlay(Circle().stroke(AngularGradient(colors: [phase.color.opacity(0.25), phase.color, .white,
                                                              phase.color.opacity(0.25)], center: .center), lineWidth: size * 0.09))
            .overlay(Ellipse().fill(.white.opacity(glowing ? 0.5 : 0.21)).frame(width: size * 0.57, height: size * 0.24)
                .blur(radius: size * 0.09))
            .frame(width: size, height: size)
            .shadow(color: phase.color.opacity(glowing ? 0.4 : 0.15), radius: 4)
            .onAppear {
                if !reduceMotion && (phase == .thinking || phase == .working) {
                    withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { glowing = true }
                }
            }
    }
}

struct GlassButton: ButtonStyle {
    var selected = false
    var round: CGFloat = 20
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? .white : Color.muted)
            .background(.white.opacity(configuration.isPressed ? 0.27 : (selected ? 0.2 : 0.075)),
                        in: RoundedRectangle(cornerRadius: round))
            .overlay(RoundedRectangle(cornerRadius: round).strokeBorder(.white.opacity(selected ? 0.22 : 0.12), lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: round))
    }
}

struct RoundButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26)
        }.buttonStyle(GlassButton(selected: active)).help(help).accessibilityLabel(help)
    }
}

private struct Shell: Shape {
    let compact: Bool
    func path(in rect: CGRect) -> Path {
        let l: CGFloat = 12, r = rect.width - l, b = rect.height
        let radius: CGFloat = compact ? 15 : 24
        let ear: CGFloat = 12
        var p = Path()
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: l, y: ear), control: CGPoint(x: l, y: 0))
        p.addLine(to: CGPoint(x: l, y: b - radius))
        p.addQuadCurve(to: CGPoint(x: l + radius, y: b), control: CGPoint(x: l, y: b))
        p.addLine(to: CGPoint(x: r - radius, y: b))
        p.addQuadCurve(to: CGPoint(x: r, y: b - radius), control: CGPoint(x: r, y: b))
        p.addLine(to: CGPoint(x: r, y: ear))
        p.addQuadCurve(to: CGPoint(x: rect.width, y: 0), control: CGPoint(x: r, y: 0))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @EnvironmentObject var state: Island
    private var compact: Bool { state.page == .compact }
    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: compact ? 1 : 0.05),
                .init(color: compact ? .black : Color(red: 0.05, green: 0.055, blue: 0.1).opacity(0.89), location: compact ? 1 : 0.3),
                .init(color: compact ? .black : Color(red: 0.075, green: 0.084, blue: 0.105).opacity(0.88), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            if compact {
                VStack(spacing: 0) {
                    CompactView()
                    if !state.recent.isEmpty {
                        Button {
                            state.completedCollapsed = false
                            state.show(.tasks)
                        } label: {
                            CompletionLabel().padding(.horizontal, 26).padding(.bottom, 8)
                                .frame(maxWidth: .infinity).frame(height: 36).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    Header().frame(height: state.top)
                    switch state.page {
                    case .tasks: TaskList().id(state.listRevision)
                    case .stats: Reports()
                    case .settings: Preferences()
                    case .compact: EmptyView()
                    }
                }
                .padding(.horizontal, 25)
            }
        }
        .frame(width: state.windowSize.width, height: state.windowSize.height, alignment: .top)
        .clipShape(Shell(compact: compact))
        .overlay(Shell(compact: compact).stroke(.white.opacity(0.22), lineWidth: 1))
        .overlay(alignment: .bottom) {
            if !state.notice.isEmpty && !compact {
                Text(state.notice).padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.95), in: Capsule()).padding(.bottom, 8)
                    .allowsHitTesting(false)
            } else if !compact && !state.recent.isEmpty {
                CompletionLabel().padding(.horizontal, 14).padding(.vertical, 7)
                    .frame(maxWidth: 330)
                    .background(.black.opacity(0.96), in: Capsule()).padding(.bottom, 8)
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .font(.system(size: 12, weight: .semibold))
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }
}

private struct CompletionLabel: View {
    @EnvironmentObject var state: Island
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.live)
            Text(state.reminderLabel).lineLimit(1).truncationMode(.tail)
        }
    }
}

private struct CompactView: View {
    @EnvironmentObject var state: Island
    var body: some View {
        let tasks = state.activeSessions
        let phase = tasks.first?.phase ?? .idle
        Button { state.show(.tasks) } label: {
            HStack(spacing: 0) {
                Orb(phase: phase, size: 17).id(phase)
                    .frame(width: state.camera > 0 ? 65 : 36)
                if state.camera > 0 {
                    Color.clear.frame(width: state.camera)
                } else {
                    Capsule().fill(.white.opacity(0.18)).frame(width: 1, height: 14)
                }
                HStack(spacing: 5) {
                    CodexBadge(size: 18)
                    Text("\(tasks.count)").foregroundStyle(phase.color).font(.system(size: 14, weight: .bold, design: .rounded))
                }.frame(width: state.camera > 0 ? 65 : 80)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开 \(tasks.count) 个活跃会话")
    }
}

private struct Header: View {
    @EnvironmentObject var state: Island
    var body: some View {
        HStack(spacing: 8) {
            if state.page == .tasks {
                Button { state.show(.stats) } label: {
                    HStack(spacing: 6) {
                        CodexBadge()
                        Text("Codex · \(state.activeSessions.count) 活跃")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.dim)
                    }.frame(height: 25).padding(.horizontal, 10)
                }
                .buttonStyle(GlassButton())
                .help("查看 Codex 用量")
            } else {
                Button { state.show(state.page == .settings ? state.lastPage : .tasks) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                        Text(state.page == .settings ? "返回" : "返回任务")
                    }.frame(height: 25).padding(.horizontal, 10)
                }.buttonStyle(GlassButton())
            }
            Spacer()
            if state.page == .tasks {
                RoundButton(symbol: "capsule", help: "收起为紧凑状态") { state.show(.compact) }
            }
            RoundButton(symbol: state.pinned ? "pin.fill" : "pin", help: state.pinned ? "取消固定" : "固定展开",
                        active: state.pinned) { state.pinned.toggle() }
            RoundButton(symbol: "chevron.up", help: "收起") { state.show(.compact) }
        }
    }
}

struct Footer: View {
    @EnvironmentObject var state: Island
    let label: String
    var completed: [Session] = []
    @State private var spin = 0.0
    var body: some View {
        HStack(spacing: 9) {
            Button {
                withAnimation(.easeOut(duration: 0.55)) { spin += 360 }
                state.monitor.refresh()
            } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium))
                    .rotationEffect(.degrees(spin)).frame(width: 26, height: 26)
            }.buttonStyle(GlassButton()).help("刷新本地记录")
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.muted).lineLimit(1)
            Spacer()
            if !completed.isEmpty {
                Button("清除已完成") { state.dismiss(completed) }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                    .fixedSize().help("从列表移除已完成的任务，保留原会话和用量记录")
            }
            RoundButton(symbol: "gearshape", help: "设置") { state.show(.settings) }
        }.frame(height: 48)
    }
}

private struct TaskList: View {
    @EnvironmentObject var state: Island
    var body: some View {
        let items = state.sessions
        let active = state.activeSessions
        let finished = state.completedSessions
        let waiting = active.filter { $0.phase == .quiet }.count
        let summary = "\(items.count) 个会话 · \(active.count) 进行中 · \(finished.count) 已完成"
        VStack(spacing: 0) {
            if items.isEmpty {
                Button { state.show(.stats) } label: {
                    HStack(spacing: 12) {
                        CodexBadge(size: 28)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(state.ready ? "当前没有活跃的 Codex 会话" : "正在读取 Codex 会话…").font(.system(size: 14, weight: .bold))
                            Text("打开用量总览").font(.system(size: 11)).foregroundStyle(Color.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color.dim)
                    }
                    .padding(.horizontal, 14).frame(height: 84)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if !active.isEmpty {
                            HStack(spacing: 6) {
                                Circle().fill(Phase.working.color).frame(width: 6, height: 6)
                                Text("进行中 \(active.count)")
                                Spacer()
                                if waiting > 0 {
                                    Text("\(waiting) 个等待更新").foregroundStyle(Phase.quiet.color)
                                }
                            }.frame(height: 22).padding(.horizontal, 10)
                            ForEach(active) { SessionButton(item: $0) }
                        }
                        if !finished.isEmpty {
                            Button { state.completedCollapsed.toggle() } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(Color.live).frame(width: 6, height: 6)
                                    Text("已完成 \(finished.count)")
                                    Spacer()
                                    Image(systemName: state.completedCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Color.muted)
                                }.frame(height: 22).padding(.horizontal, 10).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(state.completedCollapsed ? "展开已完成任务" : "折叠已完成任务")
                            if !state.completedCollapsed {
                                ForEach(finished) { SessionButton(item: $0) }
                            }
                        }
                    }
                    .id(active.map(\.key))
                }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                    .frame(height: state.listHeight)
            }
            Footer(label: items.isEmpty ? "0 个会话" : summary, completed: finished)
        }.padding(.top, 8)
    }
}

private struct SessionButton: View {
    @EnvironmentObject var state: Island
    let item: Session
    @State private var hovering = false

    private var clickHint: String {
        switch item.origin {
        case .cli: return "回到 Codex 所在终端"
        case .desktop: return "在桌面端打开对话"
        case .unknown: return "复制恢复会话命令"
        }
    }
    var body: some View {
        let accent = item.phase.color
        let highlighted = item.phase == .thinking
        let removable = item.phase == .completed || item.phase == .quiet
        Button { state.open(item) } label: {
            HStack(spacing: 10) {
                CodexBadge(size: 28)
                VStack(spacing: 3) {
                    HStack(spacing: 8) {
                        if let label = item.origin.badge {
                            Text(label).font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                                .layoutPriority(2)
                        }
                        Text(state.privateTitles ? "Codex" : item.label)
                            .font(.system(size: 13.5, weight: .bold))
                        Spacer(minLength: 0)
                        Text(item.displayModel + "  | " + item.elapsed).foregroundStyle(Color.muted)
                            .font(.system(size: 11, weight: .medium)).frame(maxWidth: 204, alignment: .trailing).layoutPriority(1)
                    }
                    HStack(spacing: 6) {
                        if item.phase == .completed {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(accent).frame(width: 12)
                        } else {
                            Orb(phase: item.phase, size: 12).id(item.phase)
                        }
                        Text(item.phase.rawValue).foregroundStyle(accent).layoutPriority(1)
                        Text("·").foregroundStyle(Color.dim)
                        Text(state.privateTitles && item.phase.isActive && item.phase != .quiet ? "Codex" : item.summary)
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.muted)
                        Spacer(minLength: 0)
                        if item.tokens > 0 {
                            Text("\(item.tokens.compact) tok").font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.muted).layoutPriority(1)
                        }
                    }
                }
            }
            .lineLimit(1).padding(.leading, 10).padding(.trailing, removable ? 35 : 10).frame(height: 50)
            .background(LinearGradient(colors: [highlighted ? accent.opacity(0.24) : .white.opacity(0.065),
                                               .white.opacity(highlighted ? 0.01 : 0.04)], startPoint: .leading, endPoint: .trailing))
            .background(.white.opacity(hovering ? 0.09 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(highlighted ? accent.opacity(0.48) : .white.opacity(0.14)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(clickHint)
        .overlay(alignment: .trailing) {
            if removable {
                Button { state.dismiss([item]) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                        .foregroundStyle(Color.dim).frame(width: 32, height: 42).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("从列表移除，保留原会话").accessibilityLabel("从列表移除")
            }
        }
        .contextMenu {
            if item.origin == .cli {
                Button("重新选择终端…") { state.open(item, choose: true) }
            }
            Button("复制恢复会话命令") { state.resume(item.key) }
            Button("查看用量") { state.show(.stats) }
            if let url = item.file, FileManager.default.fileExists(atPath: url.path) {
                Button("在访达中显示记录") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }
}
