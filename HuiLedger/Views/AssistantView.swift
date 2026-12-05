import SwiftUI
import SwiftData
import Charts

struct AssistantView: View {
    @Query(sort: \Exchange.date) private var exchanges: [Exchange]
    @Query(filter: #Predicate<Loan> { !$0.isClosed }) private var loans: [Loan]

    @AppStorage("targetRate") private var targetRate: Double = 0
    @AppStorage("rateAlertEnabled") private var alertEnabled = false
    @AppStorage("dueReminderDaysBefore") private var daysBefore = 3

    @State private var history: [RatePoint] = RateService.cached()
    @State private var loading = false
    @State private var error: String?
    @State private var range = 90

    private var yearStart: Date { Calendar.current.dateInterval(of: .year, for: Date())!.start }
    private var myAvg: Double { Stats.avgRate(exchanges, since: yearStart) }
    private var upcoming: [(Loan, Date)] { loans.compactMap { l in l.nextDueDate().map { (l, $0) } } }
    private var advice: RateAdvice {
        RateAdvice.make(history: history, myAvgRate: myAvg, revolutSpreadPct: revolutSpread, target: targetRate, upcoming: upcoming)
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("1 元 =").foregroundStyle(.secondary)
                            Text(Fmt.rate(advice.current)).font(.largeTitle.bold()).monospacedDigit()
                            Text("円").foregroundStyle(.secondary)
                            Spacer()
                            if let d = history.last?.date {
                                Text(d.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(advice.headline)
                            .font(.headline)
                            .foregroundStyle(color(advice.level))
                        ForEach(advice.details, id: \.self) { Text("• " + $0).font(.callout) }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("参考汇率来自欧洲央行（每个工作日更新一次），数字越小越划算。Revolut 实际给你的汇率会比它略高一点。助理只是帮你看数据、做提醒，没法预测汇率。")
                }

                Section("走势") {
                    Picker("范围", selection: $range) {
                        Text("30天").tag(30); Text("90天").tag(90); Text("半年").tag(180); Text("一年").tag(365)
                    }
                    .pickerStyle(.segmented)
                    RateChart(points: chartPoints, exchanges: exchanges.filter { $0.date >= chartStart }, target: targetRate)
                        .frame(height: 220)
                }

                if let spread = revolutSpread {
                    Section("你的 Revolut 实际成本") {
                        LabeledContent("今年平均兑换汇率", value: Fmt.rate(myAvg))
                        LabeledContent("比同日参考汇率平均高", value: String(format: "%.2f%%", spread))
                    }
                }

                Section {
                    Toggle("汇率到目标时提醒我", isOn: $alertEnabled)
                        .onChange(of: alertEnabled) { _, on in
                            if on { Task { _ = await NotificationService.requestPermission() } }
                        }
                    HStack {
                        Text("目标：1 元 ≤")
                        TextField("例如 23.5", value: $targetRate, format: .number.precision(.fractionLength(0...4)))
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                        Text("円")
                    }
                    if let lo = history.suffix(90).map(\.rate).min(), let cur = history.last?.rate {
                        Button("用近 90 天较好水平作为目标（\(Fmt.rate(suggestedTarget(lo: lo, cur: cur)))）") {
                            targetRate = (suggestedTarget(lo: lo, cur: cur) * 10000).rounded() / 10000
                        }
                        .font(.callout)
                    }
                    Stepper("还款日前 \(daysBefore) 天提醒", value: $daysBefore, in: 0...10)
                        .onChange(of: daysBefore) { _, _ in
                            Task { _ = await NotificationService.requestPermission() }
                            NotificationService.rescheduleRepaymentReminders(loans: loans, daysBefore: daysBefore)
                        }
                } header: {
                    Text("提醒")
                } footer: {
                    Text("App 在后台时，iPhone 会不定时（一般一天几次）自动查汇率；打开 App 时也会立即检查。还款日提醒需要在「还款」里给借款设好每月还款日。")
                }
            }
            .navigationTitle("换汇助理")
            .toolbar {
                ToolbarItem {
                    Button { Task { await refresh() } } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                }
            }
            .task { if history.isEmpty || isStale { await refresh() } }
            .refreshable { await refresh() }
            .alert("刷新失败", isPresented: .constant(error != nil)) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private var isStale: Bool {
        guard let last = history.last?.date else { return true }
        return Date().timeIntervalSince(last) > 86400
    }

    private var chartStart: Date { Calendar.current.date(byAdding: .day, value: -range, to: Date())! }
    private var chartPoints: [RatePoint] { history.filter { $0.date >= chartStart } }

    /// 近 90 天最低点和当前之间偏低的 1/3 处
    private func suggestedTarget(lo: Double, cur: Double) -> Double {
        let hi = history.suffix(90).map(\.rate).max() ?? cur
        return lo + (hi - lo) * 0.3
    }

    /// 你在 Revolut 的实际汇率比当天参考汇率高多少（%）
    private var revolutSpread: Double? {
        let cal = Calendar.current
        let pairs = exchanges.compactMap { e -> Double? in
            guard let ref = history.last(where: { cal.startOfDay(for: $0.date) <= cal.startOfDay(for: e.date) }),
                  e.date.timeIntervalSince(ref.date) < 4 * 86400, e.effectiveRate > 0 else { return nil }
            return (e.effectiveRate - ref.rate) / ref.rate * 100
        }
        guard !pairs.isEmpty else { return nil }
        return pairs.reduce(0, +) / Double(pairs.count)
    }

    private func color(_ l: RateAdvice.Level) -> Color {
        switch l { case .good: .green; case .bad: .orange; default: .primary }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        if let pts = await RateChecker.check() {
            history = pts
        } else if history.isEmpty {
            error = L("无法获取汇率，请检查网络")
        }
    }
}

struct RateChart: View {
    let points: [RatePoint]
    let exchanges: [Exchange]
    let target: Double

    var body: some View {
        let ys = points.map(\.rate) + exchanges.map(\.effectiveRate) + (target > 0 ? [target] : [])
        let lo = (ys.min() ?? 0) - 0.1, hi = (ys.max() ?? 1) + 0.1
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("日期", p.date), y: .value("汇率", p.rate))
                    .interpolationMethod(.monotone)
            }
            ForEach(exchanges) { e in
                PointMark(x: .value("日期", e.date), y: .value("汇率", e.effectiveRate))
                    .foregroundStyle(.orange)
                    .symbolSize(30)
            }
            if target > 0 {
                RuleMark(y: .value("目标", target))
                    .foregroundStyle(.green)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                    .annotation(position: .top, alignment: .leading) { Text("目标").font(.caption2).foregroundStyle(.green) }
            }
        }
        .chartYScale(domain: lo...hi)
        .overlay(alignment: .topTrailing) {
            if !exchanges.isEmpty {
                Label("你的兑换", systemImage: "circle.fill").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}
