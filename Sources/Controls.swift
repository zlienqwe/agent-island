import SwiftUI

struct Preferences: View {
    @EnvironmentObject var state: Island

    var body: some View {
        let info = state.snapshot.stats
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    CodexBadge(size: 20)
                    Text("Agent Island").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Toggle("完成提醒", isOn: $state.reminders)
                    Toggle("悬停展开", isOn: $state.hoverEnabled)
                    Toggle("隐藏任务标题", isOn: $state.privateTitles)
                }.toggleStyle(.switch).controlSize(.small)
                Text("完成提醒显示 4 秒。已完成任务保留至手动移除，不计入活跃数。\n任务摘要保存在本机。超过 10 分钟没有新日志时显示为等待更新。")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    if info.storageError {
                        Label("无法保存任务", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if info.errors > 0 {
                        Label("\(info.errors) 项读取失败", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Text(info.detected ? "仅在本机读取 Codex 会话与统计，设置自动保存" : "未检测到 Codex 本地记录")
                        .foregroundStyle(Color.dim)
                        .help("记录会话 \(info.sessions) · 缺少用量 \(info.missingUsage) · 日期估算 \(info.estimatedDates)")
                    Spacer()
                    Button("退出应用") { NSApp.terminate(nil) }.buttonStyle(.plain)
                }.font(.system(size: 11))
            }.padding(.vertical, 10)
        }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).padding(.bottom, 8)
    }
}
