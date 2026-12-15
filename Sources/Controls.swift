import SwiftUI

struct ReviewView: View {
    @EnvironmentObject var state: Island
    let request: Review

    private var caller: NSRunningApplication? {
        request.caller > 1 ? NSRunningApplication(processIdentifier: request.caller) : nil
    }

    private func action(_ name: String, shortcut: String, color: Color, choice: Decision) -> some View {
        Button { state.choose(request, choice) } label: {
            HStack(alignment: .top, spacing: 4) {
                Text(name).font(.system(size: 13, weight: .bold))
                Text(shortcut).font(.system(size: 8.5, weight: .semibold))
                    .padding(.horizontal, 3).frame(height: 14)
                    .background((choice == .allow ? Color.black : .white).opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            }
            .frame(maxWidth: .infinity).frame(height: 36)
            .foregroundStyle(choice == .allow ? .black : .white)
            .background(color, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.15)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        let item = state.sessions.first { $0.provider == .claude && $0.key == request.sessionID }
        let path = (request.cwd as NSString).abbreviatingWithTildeInPath
        VStack(alignment: .leading, spacing: 9) {
            VStack(spacing: 6) {
                HStack {
                    Text(state.privateTitles ? "Claude Code" : item?.label ?? "Claude Code")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                    Text(item?.displayModel ?? "Claude Code").foregroundStyle(Color.muted).font(.system(size: 11))
                    Badge(provider: .claude, size: 18)
                }
                HStack(spacing: 6) {
                    Text("待确认").foregroundStyle(Phase.waiting.color)
                    Text("·").foregroundStyle(.secondary)
                    Text(request.reason.isEmpty ? "Bash 命令" : request.reason.singleLine).foregroundStyle(Color.muted)
                    Spacer(minLength: 0)
                    Button {
                        if let caller { caller.activate() }
                        else { state.resume(.claude, request.sessionID) }
                    } label: {
                        Text(caller == nil ? "复制恢复命令" : "前往对话 ↗")
                    }.buttonStyle(.plain).foregroundStyle(Color.muted).layoutPriority(1)
                }.font(.system(size: 11, weight: .medium))
            }.lineLimit(1).padding(.horizontal, 10).frame(height: 54)
                .background(LinearGradient(colors: [Phase.waiting.color.opacity(0.25), .clear], startPoint: .leading, endPoint: .trailing))
                .clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Phase.waiting.color.opacity(0.55)))
            HStack {
                Text("允许执行这条命令？").font(.system(size: 14, weight: .bold))
                Spacer()
                Text(request.deadline, style: .timer).monospacedDigit().foregroundStyle(Color.dim).frame(width: 55, alignment: .trailing)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(Color.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text("请求原因").foregroundStyle(Color.dim)
                    ScrollView {
                        Text(request.reason.isEmpty ? "Claude Code 请求本次执行权限" : request.reason)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }.frame(height: 29).scrollBounceBehavior(.basedOnSize)
                }
            }.font(.system(size: 11.5, weight: .medium))
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                    Text("执行命令")
                    Spacer()
                    Button {
                        state.copy(request.command, message: "命令已复制")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }.buttonStyle(.plain)
                }.foregroundStyle(Color.muted).frame(height: 28).padding(.horizontal, 11).background(.white.opacity(0.06))
                Divider()
                ScrollView {
                    Text(request.command).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.scrollBounceBehavior(.basedOnSize)
                Divider()
                HStack {
                    Image(systemName: "folder")
                    Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }.font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.muted).padding(.horizontal, 11).frame(height: 27).help(path)
            }.background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 13))
                .clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.16)))
            HStack(spacing: 7) {
                action("暂挂", shortcut: "⌘D", color: .white.opacity(0.1), choice: .deferToClient)
                action("拒绝", shortcut: "esc", color: Color(red: 0.69, green: 0.2, blue: 0.23), choice: .deny)
                action("允许一次", shortcut: "⌘↩", color: .white, choice: .allow)
            }
        }.padding(.top, 6).padding(.bottom, 13)
        .contentShape(Rectangle())
        .help("点击审批面板使快捷键生效。暂挂或超时后交回 Claude 处理。")
    }
}

struct Preferences: View {
    @EnvironmentObject var state: Island
    @State private var prices = Dictionary(uniqueKeysWithValues: Provider.allCases.map {
        let saved = UserDefaults.standard.stringArray(forKey: $0.priceKey) ?? []
        return ($0, saved.count == 3 ? saved : ["", "", ""])
    })

    private func field(_ provider: Provider, _ index: Int) -> some View {
        TextField("—", text: Binding(get: { prices[provider]?[index] ?? "" }, set: { value in
            prices[provider]?[index] = String(value.prefix(10))
            if let values = prices[provider] { UserDefaults.standard.set(values, forKey: provider.priceKey) }
        }))
        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 75)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Agent Island").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Toggle("完成提醒", isOn: $state.reminders)
                    Toggle("悬停展开", isOn: $state.hoverEnabled)
                    Toggle("隐藏任务标题", isOn: $state.privateTitles)
                }.toggleStyle(.switch).controlSize(.small)
                Text("完成提醒显示 4 秒。一般任务 10 分钟没有新日志时显示等待更新，已完成任务保留至手动移除。")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    Text("本地用量与估价").font(.system(size: 13, weight: .bold))
                    Spacer()
                    Text("美元 / 百万 Tokens").foregroundStyle(Color.muted)
                }
                HStack {
                    Text("来源").frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(["输入", "缓存命中", "输出"], id: \.self) { Text($0).frame(width: 75, alignment: .trailing) }
                }.foregroundStyle(Color.muted).font(.system(size: 11))
                ForEach(Provider.allCases) { provider in
                    let info = state.snapshot.sources[provider] ?? SourceStats()
                    let values = prices[provider] ?? []
                    HStack {
                        Badge(provider: provider)
                        Text(provider.fullName)
                        if info.errors > 0 {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                .help("\(info.errors) 项读取失败")
                        }
                        Spacer()
                        if values.contains(where: { !$0.isEmpty }) && CostRates(values) == nil {
                            Text("待补全").foregroundStyle(.orange).font(.system(size: 10))
                        }
                        ForEach(0..<3, id: \.self) { field(provider, $0) }
                    }
                    .help(info.detected ? "有记录的会话 \(info.sessions) · 缺少用量 \(info.missingUsage) · 按更新日归计 \(info.estimatedDates)" : "未检测到记录")
                }
                Text("每个来源使用一组单价，缓存写入按输入计算。填完整后显示估价，未分类的 Token 不参与估算。")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    Text("Claude Code 命令审批").font(.system(size: 13, weight: .bold))
                    Spacer()
                    Button {
                        state.copy(PermissionChannel.launchCommand, message: "启动命令已复制")
                    } label: {
                        Text(state.channel.ready ? "复制启动命令" : "本地通道不可用")
                            .padding(.horizontal, 10).frame(height: 25)
                    }.buttonStyle(GlassButton(selected: true)).disabled(!state.channel.ready)
                }
                Text("在终端使用复制的命令启动 Claude，仅本次会话的 Bash 权限请求会发送到浮窗。暂挂或 100 秒未处理时，由 Claude 接管。应用不会执行命令。")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if state.snapshot.storageError {
                        Label("无法保存任务", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Text("仅在本机读取会话与统计，设置自动保存").foregroundStyle(Color.dim)
                    Spacer()
                    Button("退出应用") { NSApp.terminate(nil) }.buttonStyle(.plain)
                }.font(.system(size: 11))
            }.padding(.vertical, 10)
        }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).padding(.bottom, 8)
    }
}
