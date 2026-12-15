import SwiftUI

struct Reports: View {
    @EnvironmentObject var state: Island
    let source: Provider?
    @State private var period = 2
    @State private var mode = 0

    var body: some View {
        let snap = state.snapshot
        let updated = snap.updated.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let note = snap.indexing ? "正在校正历史用量…" : "更新于 " + updated
        let detail = source.map { snap.sources[$0] ?? SourceStats() }
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                tab(nil)
                ForEach(Provider.allCases) { tab($0) }
            }.frame(height: 25).padding(.top, 7).padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 9) {
                    if let source, let detail {
                        Detail(source: source, info: detail).frame(height: 265)
                    } else {
                        Overview(period: $period).frame(height: 355)
                    }
                    Heatmap(days: detail?.days ?? snap.combined, today: snap.today, mode: $mode).frame(height: 131)
                }
            }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            Footer(label: source == nil ? "\(snap.online) 个来源 · " + note : note)
        }
    }

    private func tab(_ provider: Provider?) -> some View {
        Button { state.show(.stats(provider)) } label: {
            HStack(spacing: 4) {
                if let provider {
                    Badge(provider: provider, size: 15)
                } else {
                    Image(systemName: "line.3.horizontal.circle.fill").font(.system(size: 13))
                }
                Text(provider?.name ?? "总览").font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.horizontal, 8).frame(height: 25)
        }.buttonStyle(GlassButton(selected: source == provider))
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
    var size: CGFloat = 17
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).foregroundStyle(Color.muted).font(.system(size: 10.5, weight: .medium))
            Text(value.compact).font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).help("\(value.formatted()) Tokens")
    }
}

private struct Slice: Identifiable {
    let id: Provider
    let stats: SourceStats
    let today: Int
    let usage: Int
    let portion: Double
    var percent: String {
        if portion > 0 && portion < 0.005 { return "<1%" }
        return "\(Int((portion * 100).rounded()))%"
    }
}

private struct Overview: View {
    @EnvironmentObject var state: Island
    @Binding var period: Int
    let windows = [1, 7, 30, 365]
    let titles = ["近 1 日", "近 1 周", "近 1 月", "近 1 年"]
    var body: some View {
        let snap = state.snapshot
        let days = snap.combined
        let amounts = windows.map { days.recent($0, through: snap.today).total }
        let total = amounts[period]
        let slices = Provider.allCases.map { provider in
            let stats = snap.sources[provider] ?? SourceStats()
            let count = stats.days.recent(windows[period], through: snap.today).total
            return Slice(id: provider, stats: stats, today: stats.days[snap.today]?.total ?? 0,
                         usage: count, portion: total == 0 ? 0 : Double(count) / Double(total))
        }
        let sorted = slices.filter { $0.usage > 0 }.sorted { $0.usage > $1.usage }
        VStack(alignment: .leading, spacing: 0) {
            Grid(horizontalSpacing: 7, verticalSpacing: 7) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { col in
                            let item = slices[row * 2 + col]
                            SourceCard(item: item, primary: sorted.first?.id == item.id, window: windows[period])
                        }
                    }
                }
            }
            Text("Token 总览").padding(.top, 10)
            HStack(spacing: 0) {
                ForEach(windows.indices, id: \.self) { i in Metric(name: titles[i], value: amounts[i]) }
            }.padding(.top, 6)
            Spacer(minLength: 4)
            HStack {
                Text("有记录的来源占比").foregroundStyle(Color.muted).font(.system(size: 11, weight: .semibold))
                Spacer()
                Options(items: ["日", "周", "月", "年"], value: $period)
            }
            ShareBar(items: sorted).frame(height: 30).padding(.top, 6)
            HStack(spacing: 9) {
                ForEach(sorted) { item in
                    HStack(spacing: 4) {
                        Circle().fill(item.id.color).frame(width: 6, height: 6)
                        Text(item.id.name + " " + item.percent)
                    }
                }
                Spacer(minLength: 0)
                Text(total.compact + " Tokens").foregroundStyle(Color.muted).monospacedDigit()
            }
            .font(.system(size: 10.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.top, 6).padding(.bottom, 2)
        }
    }
}

private struct SourceCard: View {
    @EnvironmentObject var state: Island
    let item: Slice
    let primary: Bool
    let window: Int
    @State private var hovering = false
    var body: some View {
        Button { state.show(.stats(item.id)) } label: {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Badge(provider: item.id)
                    Text(item.id.name).font(.system(size: 13, weight: .bold))
                    Spacer()
                    if primary {
                        Text("首要").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.live)
                            .padding(.horizontal, 6).frame(height: 16).background(Color.live.opacity(0.18), in: Capsule())
                    } else {
                        Circle().fill(item.stats.detected ? Color.live : Color.dim).frame(width: 6, height: 6)
                    }
                }.frame(height: 16)
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.12), lineWidth: 4.5)
                        if item.portion > 0 {
                            Circle().trim(from: 0, to: item.portion)
                                .stroke(item.id.color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Text(item.percent).font(.system(size: 13, weight: .bold, design: .rounded))
                    }.frame(width: 51, height: 51).padding(2.5)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.stats.detected ? item.usage.compact : "—").font(.system(size: 17, weight: .bold, design: .rounded))
                        Text("近 \(window) 天 Tokens").foregroundStyle(Color.muted)
                        Text(item.stats.detected ? "今日 \(item.today.compact) · \(item.stats.sessions.formatted()) 会话" : "未检测到本地记录")
                            .foregroundStyle(Color.dim).lineLimit(1).minimumScaleFactor(0.8)
                    }.font(.system(size: 10.5, weight: .medium))
                    Spacer(minLength: 0)
                }
            }.padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 96)
                .background(.white.opacity(hovering ? 0.105 : 0.06), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.12), lineWidth: 0.8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help("查看 \(item.id.fullName) · \(item.usage.formatted()) Tokens")
    }
}

private struct ShareBar: View {
    let items: [Slice]
    var body: some View {
        GeometryReader { geo in
            if items.isEmpty {
                Text("所选时段暂无用量").font(.system(size: 11)).foregroundStyle(Color.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            } else {
                let width = geo.size.width - CGFloat(items.count - 1) * 4
                HStack(spacing: 4) {
                    ForEach(items) { item in
                        let w = width * item.portion
                        RoundedRectangle(cornerRadius: 8).fill(item.id.color.opacity(0.41))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(item.id.color.opacity(0.65), lineWidth: 0.8))
                            .frame(width: w)
                            .overlay {
                                if w > 48 {
                                    Text(w > 92 ? item.id.name + " " + item.percent : item.percent)
                                        .font(.system(size: 11, weight: .bold)).minimumScaleFactor(0.75).lineLimit(1)
                                }
                            }.help("\(item.id.name) · \(item.usage.formatted()) Tokens")
                    }
                }
            }
        }
    }
}

private struct Detail: View {
    @EnvironmentObject var state: Island
    let source: Provider
    let info: SourceStats

    private func dollars(_ amount: Double?) -> String {
        guard let amount else { return "—" }
        return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(amount >= 1000 ? 0 : 2)))
    }

    private func row(_ name: String, _ value: String, color: Color = .white) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(Color.muted)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(color).monospacedDigit()
        }.font(.system(size: 11, weight: .semibold))
    }

    private var reset: String {
        guard let date = info.weekly?.reset, date > Date() else { return "" }
        return date.formatted(.dateTime.month(.defaultDigits).day().hour().minute()) + " 重置"
    }

    var body: some View {
        let today = state.snapshot.today
        let recent = info.days.recent(30, through: today)
        let day = info.days[today] ?? Usage()
        let active = state.activeSessions.filter { $0.provider == source }.count
        let weekly = info.weekly?.remaining
        let five = info.fiveHour?.remaining
        let rates = CostRates(UserDefaults.standard.stringArray(forKey: source.priceKey) ?? [])
        let bars = (0..<18).reversed().map { n in
            let date = Calendar.current.date(byAdding: .day, value: -n, to: today)!
            return (date, info.days[date] ?? Usage())
        }
        let high = max(1, bars.map { $0.1.total }.max() ?? 0)
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Badge(provider: source, size: 22)
                Text(source.fullName).font(.system(size: 15, weight: .bold))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(info.detected ? Color.live : Color.dim).frame(width: 6, height: 6)
                    Text(info.detected ? "本地监听 · \(active) 活跃" : "未检测到记录")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                }.padding(.horizontal, 8).frame(height: 20).background(.white.opacity(0.07), in: Capsule())
            }.frame(height: 24)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("每周额度")
                        Spacer()
                        Text(reset).foregroundStyle(Color.dim).font(.system(size: 10.5))
                    }
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        Text(weekly.map { "\($0)%" } ?? "—").font(.system(size: 27, weight: .bold, design: .rounded))
                        Text(weekly == nil ? "暂无额度数据" : "剩余").foregroundStyle(Color.muted)
                        Spacer()
                        if let weekly { Text("已用 \(100 - weekly)%").foregroundStyle(Color.muted) }
                    }
                    GeometryReader { proxy in
                        Capsule().fill(.white.opacity(0.16))
                            .overlay(alignment: .leading) {
                                if let weekly {
                                    Capsule().fill(weekly > 25 ? Color.live : .red)
                                        .frame(width: proxy.size.width * CGFloat(weekly) / 100)
                                }
                            }
                    }.frame(height: 6)
                    HStack(spacing: 0) {
                        Metric(name: "近 1 天 Tokens", value: day.total, size: 15)
                        Metric(name: "30 天 Tokens", value: recent.total, size: 15)
                        Metric(name: "累计 Tokens", value: info.total, size: 15)
                    }.padding(.top, 4)
                }.frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 7) {
                    Text("本地档案").foregroundStyle(Color.muted).font(.system(size: 10.5))
                    Text(info.model.isEmpty ? "暂无模型记录" : info.model.replacingOccurrences(of: "gpt-", with: "GPT-"))
                        .font(.system(size: 14.5, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                    Divider()
                    row("5 小时剩余", five.map { "\($0)%" } ?? "—", color: (five ?? 100) < 25 ? .red : .white)
                    row("记录会话", "\(info.sessions.formatted()) 个")
                    row("活跃天数", "\(info.days.count) 天")
                }.padding(9).frame(width: 158, height: 131)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.14)))
                    .help("\(info.missingUsage) 个会话缺少用量 · \(info.estimatedDates) 个会话的每日用量包含估算 · \(info.errors) 项读取失败")
            }.frame(height: 131)
            HStack(spacing: 12) {
                Text("7 天 " + info.days.recent(7, through: today).total.compact)
                Text("365 天 " + info.days.recent(365, through: today).total.compact)
                Spacer(minLength: 4)
                Text("今日输入 " + day.input.compact)
                Text("缓存 " + day.cached.compact)
                Text("输出 " + day.output.compact)
            }
            .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.muted)
            .lineLimit(1).minimumScaleFactor(0.78)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("成本估算").foregroundStyle(Color.muted)
                    Text(dollars(recent.cost(rates))).font(.system(size: 17, weight: .bold, design: .rounded))
                    Text("近 30 天").foregroundStyle(Color.dim)
                }.frame(width: 89, alignment: .leading)
                HStack(alignment: .bottom, spacing: 3.5) {
                    ForEach(bars.indices, id: \.self) { i in
                        let value = bars[i].1.total
                        let ratio = CGFloat(value) / CGFloat(high)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.white.opacity(value == 0 ? 0.12 : 0.48 + ratio * 0.48))
                            .frame(height: max(3, ratio * 50))
                            .help(bars[i].0.formatted(.dateTime.month().day()) + " · \(value.formatted()) Tokens")
                    }
                }
                VStack(alignment: .trailing, spacing: 3) {
                    Text("近 1 天").foregroundStyle(Color.muted)
                    Text(dollars(day.cost(rates))).font(.system(size: 15.5, weight: .bold, design: .rounded))
                    if rates == nil {
                        Button("设置单价") { state.show(.settings) }.buttonStyle(.plain).foregroundStyle(Color.live)
                    } else {
                        Text(recent.unknown > 0 ? "部分估算" : "估算值").foregroundStyle(Color.dim)
                    }
                }.frame(width: 78, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .frame(height: 62, alignment: .bottom)
            .help("柱形图为近 18 天 Token 用量。成本只计算可区分输入、缓存和输出的记录。")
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
