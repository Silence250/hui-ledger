import SwiftUI
import SwiftData
import Charts

struct AssistantView: View {
    @Query(sort: \Exchange.date) private var exchanges: [Exchange]
    @Query(filter: #Predicate<Loan> { !$0.isClosed }) private var loans: [Loan]
    @Query(sort: \CreditCard.dueDate) private var creditCards: [CreditCard]

    @AppStorage("targetRate") private var targetRate: Double = 0
    @AppStorage("rateAlertEnabled") private var alertEnabled = false
    @AppStorage("dueReminderDaysBefore") private var daysBefore = 3
    /// 用户自己挑的监控清单（逗号分隔的 WatchSymbol.id）
    @AppStorage("watchSymbols") private var watchIDs = "cnyJpy"

    @State private var series: [String: [MarketPoint]] = [:]
    @State private var loading = false
    @State private var error: String?
    @State private var range = 90
    @State private var showPicker = false
    /// 走势图画的是哪一项（点上面的列表切换，默认人民币/日元）
    @AppStorage("chartSymbolID") private var chartSymbolID = "cnyJpy"

    private var selected: [WatchSymbol] {
        let ids = watchIDs.split(separator: ",").map(String.init)
        let picked = MarketService.all.filter { ids.contains($0.id) }
        return picked.isEmpty ? MarketService.all.filter { $0.id == "cnyJpy" } : picked
    }

    /// 走势图当前显示的标的：没在监控清单里就退回第一项（默认人民币/日元）
    private var chartSymbol: WatchSymbol {
        if let s = selected.first(where: { $0.id == chartSymbolID }) { return s }
        return selected.first ?? MarketService.all.first { $0.id == "cnyJpy" }!
    }

    private var yearStart: Date { Calendar.current.dateInterval(of: .year, for: Date())!.start }
    private var myAvg: Double { Stats.avgRate(exchanges, since: yearStart) }
    private var upcoming: [(Loan, Date)] { loans.compactMap { l in l.nextDueDate().map { (l, $0) } } }

    /// 人民币/日元的曲线（助手的老逻辑还用它）
    private var cnyHistory: [RatePoint] {
        (series["cnyJpy"] ?? []).map { RatePoint(date: $0.date, rate: $0.value) }
    }
    private var history: [RatePoint] { cnyHistory.isEmpty ? RateService.cached() : cnyHistory }
    private var advice: RateAdvice {
        RateAdvice.make(history: history, myAvgRate: myAvg, revolutSpreadPct: revolutSpread, target: targetRate, upcoming: upcoming)
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    ForEach(selected) { sym in
                        Button { chartSymbolID = sym.id } label: {                            MarketCard(symbol: sym,
                                       points: series[sym.id] ?? MarketService.cached(sym.id),
                                       range: range,
                                       extra: sym.id == "cnyJpy" ? cnyExtras : [],
                                       selected: sym.id == chartSymbol.id)
                        }
                        .buttonStyle(.plain)
                    }
                    Button { showPicker = true } label: {
                        Label("管理监控清单（\(selected.count) 个）", systemImage: "slider.horizontal.3")
                    }
                } header: {
                    Text("我监控的")
                } footer: {
                    Text("点某一项，下面的走势图就换成那一项。换汇汇率来自欧洲央行（每个工作日更新一次），黄金来自交易所的公开行情。数字越小越划算（用日元买外币、买黄金）。助理只是帮你看数据、做提醒，没法预测汇率。")
                }

                Section("走势范围") {
                    Picker("范围", selection: $range) {
                        Text("30天").tag(30); Text("90天").tag(90); Text("半年").tag(180); Text("一年").tag(365)
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(chartSymbol.title).font(.callout.weight(.medium))
                        if let last = symbolPoints.last {
                            Text(L("%@ %@（最近更新 %@）", valueText(last.value, symbol: chartSymbol), chartSymbol.unit,
                                   last.date.formatted(.dateTime.month().day())))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if symbolPoints.count >= 2 {
                        SymbolChart(points: symbolPoints,
                                    exchanges: chartSymbol.id == "cnyJpy" ? exchanges.filter { $0.date >= chartStart } : [],
                                    target: chartSymbol.id == "cnyJpy" ? targetRate : 0)
                            .frame(height: 200)
                    } else {
                        Text("这一项还没有足够的数据，点右上角的刷新试试")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if chartSymbol.id == "cnyJpy" {
                        Text("橙色点是你在 Revolut 实际兑换的那天；绿色虚线是你的目标汇率")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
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
                        DecimalTextField(value: $targetRate, prompt: "23.5")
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
            .sheet(isPresented: $showPicker) { WatchlistPicker(ids: $watchIDs) }
            .task { if isStale || series.isEmpty { await refresh() } }
            .refreshable { await refresh() }
            .alert("刷新失败", isPresented: .constant(error != nil)) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    /// 人民币/日元卡片上额外显示的那几条（Revolut 成本、目标、还款临近、周末）——
    /// 走势区间、百分位、一周涨跌这几条和上面每张卡都会算的重复了，这里去掉
    private var cnyExtras: [String] { advice.extras }

    private var isStale: Bool {
        guard let last = (series["cnyJpy"] ?? MarketService.cached("cnyJpy")).last else { return true }
        return Date().timeIntervalSince(last.date) > 86400
    }

    private var chartStart: Date { Calendar.current.date(byAdding: .day, value: -range, to: Date())! }
    private var chartPoints: [RatePoint] { history.filter { $0.date >= chartStart } }

    /// 走势图当前那一项在所选范围内的点
    private var symbolPoints: [MarketPoint] {
        let all = series[chartSymbol.id] ?? MarketService.cached(chartSymbol.id)
        return all.filter { $0.date >= chartStart }
    }

    private func valueText(_ v: Double, symbol: WatchSymbol) -> String {
        if symbol.id.hasPrefix("goldGram") { return v.formatted(.number.precision(.fractionLength(0))) }
        if symbol.id.hasPrefix("gold") { return v.formatted(.number.precision(.fractionLength(1))) }
        return v.formatted(.number.precision(.fractionLength(2)))
    }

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

    private func refresh() async {
        loading = true
        defer { loading = false }
        let ids = selected.map(\.id)
        var failed = 0
        await withTaskGroup(of: (String, [MarketPoint]?).self) { group in
            for id in ids {
                group.addTask { (id, try? await MarketService.fetch(id)) }
            }
            for await (id, pts) in group {
                if let pts, !pts.isEmpty { series[id] = pts } else { failed += 1 }
            }
        }
        // 顺带把「美元/日元」留给股票页用
        if let usd = series["usdJpy"]?.last {
            UserDefaults.standard.set(usd.value, forKey: "usdJpyRate.v1")
            UserDefaults.standard.set(usd.date.timeIntervalSince1970, forKey: "usdJpyRateDate.v1")
        } else {
            _ = await FxRate.refresh()
        }
        // 目标汇率的提醒还是走老的那条路（后台任务也用它）
        _ = await RateChecker.check()
        if failed == ids.count && ids.allSatisfy({ (series[$0] ?? MarketService.cached($0)).isEmpty }) {
            error = L("无法获取汇率，请检查网络")
        }
    }
}

// MARK: - 一个标的的卡片

private struct MarketCard: View {
    let symbol: WatchSymbol
    let points: [MarketPoint]
    let range: Int
    let extra: [String]
    var selected: Bool = false

    private var current: Double { points.last?.value ?? 0 }
    private var verdict: MarketVerdict { MarketVerdict.make(points: points, lowerIsBetter: symbol.lowerIsBetter) }
    private var chartPoints: [MarketPoint] {
        let start = Calendar.current.date(byAdding: .day, value: -range, to: Date())!
        return points.filter { $0.date >= start }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(symbol.title).font(.headline)
                Spacer()
                if selected {
                    Label("看走势", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.caption2).foregroundStyle(.tint)
                }
                if let d = points.last?.date {
                    Text(d.formatted(.dateTime.month().day())).font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(valueText(current)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                Text(L(" %@", symbol.unit)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.6)

            Text(verdict.headline).font(.callout.weight(.medium)).foregroundStyle(color(verdict.level))
            // 一次画成一整块（每行一个「•」）：之前拆成多个 Text 时中间那条会莫名其妙不显示
            Text(verbatim: bulletText).font(.caption).foregroundStyle(.secondary)

            if chartPoints.count >= 2 {
                Chart {
                    ForEach(chartPoints) { p in
                        LineMark(x: .value("日期", p.date), y: .value("汇率", p.value))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: domain)
                .frame(height: 90)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            // 选中的那一项左边加一条竖线，一眼能看出走势图画的是谁
            if selected {
                RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 3).padding(.vertical, 4)
            }
        }
    }

    private var domain: ClosedRange<Double> {
        let vs = chartPoints.map(\.value)
        guard let lo = vs.min(), let hi = vs.max(), hi > lo else { return 0...1 }
        let pad = (hi - lo) * 0.15
        return (lo - pad)...(hi + pad)
    }

    private var bulletText: String {
        (verdict.details + extra).filter { !$0.isEmpty }.map { "• " + $0 }.joined(separator: "\n")
    }

    private func valueText(_ v: Double) -> String {
        if symbol.id.hasPrefix("goldGram") { return v.formatted(.number.precision(.fractionLength(0))) }
        if symbol.id.hasPrefix("gold") { return v.formatted(.number.precision(.fractionLength(1))) }
        return v.formatted(.number.precision(.fractionLength(2)))
    }

    private func color(_ l: MarketVerdict.Level) -> Color {
        switch l { case .good: .green; case .bad: .orange; default: .primary }
    }
}

// MARK: - 给一个标的出建议（和换汇助理同一套算法：看现在排在近 90 天的什么位置）

struct MarketVerdict {
    enum Level { case good, normal, bad, unknown }

    let level: Level
    let headline: String
    /// 近 90 天的最高 / 最低
    let rangeText: String
    /// 「近 30 天里比现在更划算的日子占…」
    let percentText: String
    /// 最近一周的涨跌（太平就不说）
    let trendText: String
    /// 现在正好是近 90 天最低
    let isLowest: Bool
    /// 详情（range / percent / trend 合起来，调试和别处用）
    var details: [String] {
        var out = [rangeText, percentText]
        if !trendText.isEmpty { out.append(trendText) }
        if isLowest { out.append(L("现在是近 90 天最便宜的时候")) }
        return out.filter { !$0.isEmpty }
    }

    static func make(points: [MarketPoint], lowerIsBetter: Bool, now: Date = Date()) -> MarketVerdict {
        guard let last = points.last, points.count >= 5 else {
            return MarketVerdict(level: .unknown, headline: L("数据还不够，联网刷新一次再来看"),
                                 rangeText: "", percentText: "", trendText: "", isLowest: false)
        }
        let cal = Calendar.current
        let cur = last.value
        let d90 = points.filter { $0.date >= cal.date(byAdding: .day, value: -90, to: now)! }
        let d30 = points.filter { $0.date >= cal.date(byAdding: .day, value: -30, to: now)! }
        let base90 = d90.isEmpty ? points : d90
        let base30 = d30.isEmpty ? points : d30

        // 「比现在更好」的日子占比：越小越好时，「更好」= 比现在更大（别的时候更贵）
        func better(_ p: MarketPoint) -> Bool { lowerIsBetter ? p.value > cur : p.value < cur }
        let p90 = Double(base90.filter(better).count) / Double(base90.count)
        let p30 = Double(base30.filter(better).count) / Double(base30.count)

        var level: Level = .normal
        var headline: String
        if p90 >= 0.75 {
            level = .good
            headline = lowerIsBetter
                ? L("现在比近 90 天里 %lld%% 的日子都便宜，适合买", Int(p90 * 100))
                : L("现在比近 90 天里 %lld%% 的日子都贵，适合卖", Int(p90 * 100))
        } else if p90 <= 0.25 {
            level = .bad
            headline = lowerIsBetter
                ? L("现在偏贵（近 90 天里只有 %lld%% 的日子比现在更贵），不急可以等等", Int(p90 * 100))
                : L("现在偏低（近 90 天里只有 %lld%% 的日子比现在更便宜），不急可以等等", Int(p90 * 100))
        } else {
            headline = L("现在处于近 90 天的中间水平")
        }

        let lo = base90.map(\.value).min() ?? cur
        let hi = base90.map(\.value).max() ?? cur
        let rangeText = L("近 90 天：最低 %@，最高 %@", num(lo), num(hi))
        let percentText = L("近 30 天里比现在更划算的日子占 %lld%%", Int(p30 * 100))

        var trendText = ""
        if points.count >= 10 {
            let a = points.suffix(5).map(\.value).reduce(0, +) / 5
            let b = points.dropLast(5).suffix(5).map(\.value).reduce(0, +) / 5
            if b > 0 {
                let ch = (a - b) / b * 100
                if abs(ch) >= 0.3 {
                    trendText = ch < 0 ? L("最近一周在跌 %@%%", String(format: "%.1f", -ch))
                                       : L("最近一周在涨 %@%%", String(format: "%.1f", ch))
                }
            }
        }
        let isLowest = abs(cur - lo) < 0.0001
        return MarketVerdict(level: level, headline: headline, rangeText: rangeText,
                             percentText: percentText, trendText: trendText, isLowest: isLowest)
    }

    private static func num(_ v: Double) -> String {
        if abs(v) >= 1000 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }
}

// MARK: - 选择监控哪些

private struct WatchlistPicker: View {
    @Binding var ids: String
    @Environment(\.dismiss) private var dismiss

    private var picked: Set<String> { Set(ids.split(separator: ",").map(String.init)) }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    ForEach(MarketService.all) { sym in
                        Toggle(isOn: binding(sym.id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sym.title)
                                Text(sym.hint).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("选几个就显示几个，每个都会单独给建议。黄金用的是纽约商品交易所的期货价格；「日元/克」那个是按黄金美元价和美元汇率折算出来的。")
                }
            }
            .navigationTitle("监控清单")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheetForm(minHeight: 520)
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { picked.contains(id) },
            set: { on in
                var s = picked
                if on { s.insert(id) } else { s.remove(id) }
                // 按 all 里的顺序存，界面上不会乱跳
                ids = MarketService.all.map(\.id).filter { s.contains($0) }.joined(separator: ",")
            }
        )
    }
}

// MARK: - 任意标的的走势图（点上面哪一项就画哪一项）

struct SymbolChart: View {
    let points: [MarketPoint]
    /// 只有人民币/日元才叠这两样
    var exchanges: [Exchange] = []
    var target: Double = 0

    var body: some View {
        let ys = points.map(\.value) + exchanges.map(\.effectiveRate) + (target > 0 ? [target] : [])
        let lo = ys.min() ?? 0, hi = ys.max() ?? 1
        let pad = max((hi - lo) * 0.1, hi * 0.002)
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("日期", p.date), y: .value("值", p.value))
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
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .overlay(alignment: .topTrailing) {
            if !exchanges.isEmpty {
                Label("你的兑换", systemImage: "circle.fill").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - 人民币/日元的曲线（带 Revolut 实际兑换点）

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
