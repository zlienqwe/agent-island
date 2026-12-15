import SwiftUI

struct Reports: View {
    @EnvironmentObject var state: Island
    @State private var mode = 0

    var body: some View {
        let snap = state.snapshot
        let updated = snap.updated.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let note = snap.indexing ? "正在校正历史用量…" : "更新于 " + updated
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    Detail(info: snap.stats)
                    Heatmap(days: snap.stats.days, today: snap.today, mode: $mode).frame(height: 131)
                }.padding(.top, 8)
            }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            Footer(label: note)
        }
    }
}

private struct Options: View {
    var items: [String]
    @Binding var value: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(items.indices, id: \.self) { i in
                Button { value = i } label: {
                    Text(items[i]).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(value == i ? .white : Color.muted)
                        .padding(.horizontal, items[i].count == 1 ? 6 : 8).frame(height: 19)
                        .background(.white.opacity(value == i ? 0.2 : 0.06), in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }
    }
}

private struct Metric: View {
    let name: String
    let value: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).foregroundStyle(Color.muted).font(.system(size: 10.5, weight: .medium))
            Text(value.compact).font(.system(size: 16, weight: .bold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).help("\(value.formatted()) Tokens")
    }
}

private struct Detail: View {
    @EnvironmentObject var state: Island
    let info: SourceStats

    var body: some View {
        let today = state.snapshot.today
        let active = state.activeSessions.count
        let bars = (0..<18).reversed().map { n in
            let date = Calendar.current.date(byAdding: .day, value: -n, to: today)!
            return (date, info.days[date]?.total ?? 0)
        }
        let high = max(1, bars.map { $0.1 }.max() ?? 0)
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                CodexBadge(size: 22)
                Text("Codex 用量").font(.system(size: 15, weight: .bold))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(info.detected ? Color.live : Color.dim).frame(width: 6, height: 6)
                    Text(info.detected ? "本地监听 · \(active) 活跃" : "未检测到记录")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                }.padding(.horizontal, 8).frame(height: 20).background(.white.opacity(0.07), in: Capsule())
            }.frame(height: 24)
            HStack(spacing: 0) {
                Metric(name: "今日 Tokens", value: info.days[today]?.total ?? 0)
                Metric(name: "7 天 Tokens", value: info.days.recent(7, through: today).total)
                Metric(name: "30 天 Tokens", value: info.days.recent(30, through: today).total)
                Metric(name: "365 天 Tokens", value: info.days.recent(365, through: today).total)
                Metric(name: "累计 Tokens", value: info.total)
            }
            .padding(.horizontal, 10).frame(height: 50)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                Label(info.model.isEmpty ? "暂无模型记录" : info.model.replacingOccurrences(of: "gpt-", with: "GPT-"),
                      systemImage: "cpu")
                Spacer(minLength: 0)
                Label("\(info.sessions.formatted()) 个会话", systemImage: "bubble.left.and.bubble.right")
                Label("活跃 \(info.days.count) 天", systemImage: "calendar")
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Color.muted)
            .lineLimit(1).padding(.horizontal, 10).frame(height: 24)
            .help("\(info.missingUsage) 个会话缺少用量 · \(info.estimatedDates) 个会话的每日用量包含估算 · \(info.errors) 项读取失败")
            VStack(spacing: 6) {
                HStack {
                    Text("每日用量")
                    Spacer()
                    Text("近 18 天").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                }.frame(height: 16)
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(bars.indices, id: \.self) { i in
                        let (date, value) = bars[i]
                        let ratio = CGFloat(value) / CGFloat(high)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.white.opacity(value == 0 ? 0.12 : 0.48 + ratio * 0.48))
                            .frame(height: max(3, ratio * 40))
                            .frame(height: 40, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help(date.formatted(.dateTime.month().day()) + " · \(value.formatted()) Tokens")
                    }
                }
            }
        }
    }
}

private struct Heatmap: View {
    let days: Days
    let today: Date
    @Binding var mode: Int
    @State private var hovered: Int?

    private struct Cell {
        let date: Date
        let amount: Int
        let month: Int
    }

    private var cells: [Cell] {
        let calendar = Calendar.current
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7
        let start = calendar.date(byAdding: .day, value: -203 - weekday, to: today)!
        var sum = days.reduce(0) { $0 + ($1.key < start ? $1.value.total : 0) }
        var result = [Cell]()
        var week = (1...6).map { days[calendar.date(byAdding: .day, value: -$0, to: start)!]?.total ?? 0 }.reversed().map { $0 }
        for n in 0...(203 + weekday) {
            let date = calendar.date(byAdding: .day, value: n, to: start)!
            let value = days[date]?.total ?? 0
            sum += value
            week.append(value)
            let amount = mode == 0 ? value : (mode == 1 ? week.reduce(0, +) : sum)
            week.removeFirst()
            result.append(Cell(date: date, amount: amount, month: calendar.component(.month, from: date)))
        }
        return result
    }

    var body: some View {
        let data = cells
        let peak = max(1, data.map(\.amount).max() ?? 0)
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                Text("Token 活动")
                if let i = hovered, data.indices.contains(i) {
                    let cell = data[i]
                    Text(cell.date.formatted(.dateTime.month().day()) + " · " + cell.amount.formatted() + " tok")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Color.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Options(items: ["每天", "每周", "累计"], value: $mode)
                    .help("每周显示截至该日的近 7 天，累计显示截至该日的总用量")
            }.frame(height: 19)
            GeometryReader { proxy in
                let size: CGFloat = 9.7
                let dx = (proxy.size.width - size) / 29
                let dy: CGFloat = 12.7
                Canvas { ctx, _ in
                    var lastMonth = 0
                    var lastX: CGFloat = -28
                    for (i, cell) in data.enumerated() {
                        let x = CGFloat(i / 7) * dx
                        let y = CGFloat(i % 7) * dy
                        let strength = pow(Double(cell.amount) / Double(peak), 0.48)
                        let path = Path(roundedRect: CGRect(x: x, y: y, width: size, height: size), cornerRadius: 2)
                        ctx.fill(path, with: .color(.white.opacity(cell.amount == 0 ? 0.085 : 0.16 + 0.84 * strength)))
                        if hovered == i { ctx.stroke(path, with: .color(.cyan), lineWidth: 1.3) }
                        if cell.month != lastMonth, x - lastX > 27 {
                            let title = Text("\(cell.month)月").font(.system(size: 10, weight: .medium)).foregroundColor(Color.dim)
                            ctx.draw(title, at: CGPoint(x: min(x + 1, proxy.size.width - 24), y: 91), anchor: .topLeading)
                            lastMonth = cell.month
                            lastX = x
                        }
                    }
                }
                .onContinuousHover { event in
                    switch event {
                    case .active(let point):
                        let row = Int(point.y / dy), col = Int((point.x + 3) / dx)
                        hovered = row < 7 && col < 30 ? col * 7 + row : nil
                    case .ended: hovered = nil
                    }
                }
            }
        }
    }
}
