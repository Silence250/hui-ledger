import SwiftUI
import SwiftData
import Charts

struct DashboardView: View {
    @Query(sort: \Exchange.date, order: .reverse) private var exchanges: [Exchange]
    @Query private var repayments: [Repayment]
    @Query private var entries: [LedgerEntry]
    @Query private var stocks: [Stock]
    @Query private var realized: [RealizedPL]
    @Query private var dividends: [Dividend]
    @State private var showSettings = false
    @State private var autoExport = false
    @State private var export = ExportCenter.shared
    @Environment(\.modelContext) private var context

    @State private var period = 0               // 0 按月，1 按年
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var unit = 0                 // 0 人民币，1 日元

    struct StockCard {
        var totalValue, profit, profitPct, today: Double      // 日元部分（日股 + 基金）
        var usdValue, usdProfit, usdToday: Double             // 美元部分（美股）
        var hasUSD: Bool
        var count: Int
        var dateText: String
    }

    /// 首页顶部的股票合计（没持仓时不显示）
    private var stockCards: [StockCard] {
        // 同一只有多条旧记录时先合成一条，概览的总额/盈亏才不会翻倍
        let active = StockDedupe.merged(stocks.filter { !$0.isClosed && $0.shares > 0 })
        guard !active.isEmpty else { return [] }
        // 日元、美元分开合计
        let jp = active.filter { $0.currency != "USD" }
        let us = active.filter { $0.currency == "USD" }
        let value = jp.reduce(0) { $0 + $1.marketValueNative }
        let profit = jp.reduce(0) { $0 + $1.profitNative }
        let cost = jp.reduce(0) { $0 + $1.costNative }
        let today = jp.reduce(0) { $0 + $1.dayChangeNative }
        let latest = active.map(\.snapshotDate).max() ?? Date()
        return [StockCard(totalValue: value, profit: profit, profitPct: cost > 0 ? profit / cost : 0,
                          today: today,
                          usdValue: us.reduce(0) { $0 + $1.marketValueNative },
                          usdProfit: us.reduce(0) { $0 + $1.profitNative },
                          usdToday: us.reduce(0) { $0 + $1.dayChangeNative },
                          hasUSD: !us.isEmpty,
                          count: active.count, dateText: Fmt.monthDay(latest))]
    }

    /// 日元 + 美元分开合计的显示（概览页那种小格子，用「/」隔开）
    private func money(_ jpy: Double, _ currency: String, _ usd: Double, _ hasUSD: Bool) -> String {
        let base = Fmt.jpy(jpy)
        return hasUSD ? base + " / " + Fmt.usd(usd) : base
    }
    private func signedMoney(_ jpy: Double, _ usd: Double, _ hasUSD: Bool) -> String {
        let base = Fmt.signedYen(jpy)
        return hasUSD ? base + " / " + Fmt.signedUSD(usd) : base
    }

    /// 卖出成交的合计（从券商 CSV 导入的）
    private var realizedSummary: (profit: Double, count: Int)? {
        let sells = realized.filter(\.isSell)
        guard !sells.isEmpty else { return nil }
        return (sells.reduce(0) { $0 + $1.profitJPY }, sells.count)
    }
    /// 今年配当（税后到手）
    private var dividendYear: Double {
        let y = Calendar.current.component(.year, from: Date())
        return dividends.filter { Calendar.current.component(.year, from: $0.payDate) == y }
            .reduce(0) { $0 + $1.afterTaxJPY }
    }

    private var months: [MonthSummary] {
        Stats.monthly(exchanges: exchanges, repayments: repayments, entries: entries)
    }

    var body: some View {
        NavigationStack {
            let all = months
            let thisMonth = Stats.monthStart(Date())
            AppList {
                if let s = stockCards.first {
                    Section("股票资产") {
                        NavigationLink { StockHomeView() } label: {
                            VStack(spacing: 10) {
                                // 两列对齐：下面一格和上面一格的左边缘对得上
                                HStack(alignment: .top, spacing: 10) {
                                    StatCell(title: "持仓总额", value: money(s.totalValue, "JPY", s.usdValue, s.hasUSD),
                                             sub: L("%lld 只 · %@", s.count, s.dateText))
                                    StatCell(title: "累计盈亏", value: signedMoney(s.profit, s.usdProfit, s.hasUSD),
                                             sub: Fmt.pct(s.profitPct))
                                }
                                HStack(alignment: .top, spacing: 10) {
                                    StatCell(title: "今日", value: signedMoney(s.today, s.usdToday, s.hasUSD), sub: nil)
                                    // 今年配当和「累计盈亏」同一列
                                    StatCell(title: "今年配当", value: dividendYear > 0 ? Fmt.jpy(dividendYear) : "—",
                                             sub: dividendYear > 0 ? L("税后") : L("还没有记录"))
                                }
                                if let r = realizedSummary {
                                    HStack(alignment: .top, spacing: 10) {
                                        StatCell(title: "已实现损益", value: Fmt.signedYen(r.profit),
                                                 sub: L("%lld 笔", r.count))
                                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("本月（\(Fmt.month(thisMonth))）") {
                    let cur = all.first { $0.month == thisMonth } ?? MonthSummary(month: thisMonth)
                    NavigationLink {
                        AppList { MonthCard(s: cur) }.navigationTitle(Fmt.month(thisMonth))
                    } label: {
                        HStack(alignment: .top) {
                            StatCell(title: "兑换得到", value: Fmt.cny(cur.exchangeCNY), sub: cur.exchangeCNY > 0 ? L("平均 %@", Fmt.rate(cur.avgRate)) : nil)
                            StatCell(title: "还款", value: Fmt.cny(cur.repaidCNY))
                            StatCell(title: "支出", value: Fmt.yen(cur.expenseJPY))
                        }
                    }
                }

                Section {
                    Picker("统计周期", selection: $period) {
                        Text("按月").tag(0)
                        Text("按年").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if period == 0 {
                        Picker("年份", selection: $year) {
                            ForEach(years(all), id: \.self) { Text(Fmt.year($0)).tag($0) }
                        }
                    }
                    Picker("图表金额", selection: $unit) {
                        Text("人民币：兑换 vs 还款").tag(0)
                        Text("日元：兑换 vs 日常支出").tag(1)
                    }
                } header: {
                    Text("统计")
                }

                if period == 0 {
                    monthlySection(all)
                } else {
                    yearlySection(all)
                }

            }
            .navigationTitle("汇账本")
            .toolbar {
                ToolbarItem {
                    Button { showSettings = true } label: { Label("设置", systemImage: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView(autoExport: $autoExport) }
            // 导出的保存对话框放在主界面：放 sheet 里在 macOS 上根本弹不出来（点了没反应）
            .fileExporter(isPresented: $export.isPresented, document: export.doc,
                          contentType: export.type, defaultFilename: export.name) { result in
                export.finish(result)
            }
            // 导出结果（保存到哪 / 失败原因）用底部小提示显示：设置页这时已经收起来了
            .overlay(alignment: .bottom) {
                if let msg = export.message {
                    Text(msg)
                        .font(.callout)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 70)
                        .onTapGesture { export.message = nil }
                        .task(id: msg) {
                            try? await Task.sleep(nanoseconds: 6_000_000_000)
                            if export.message == msg { withAnimation { export.message = nil } }
                        }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: export.message)
            #if DEBUG
            // 仅调试版：-demoSettings YES 启动后直接打开设置页（截图用）
            .task {
                if UserDefaults.standard.bool(forKey: "demoSettings") {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    showSettings = true
                }
            }
            // 仅调试版：-testExportUI 打开设置并自动点一次导出，确认会弹「保存到哪」
            .task {
                if UserDefaults.standard.bool(forKey: "testExportDirect") {
                    UserDefaults.standard.removeObject(forKey: "testExportDirect")
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    export.save(.csv, context: context)
                }
                if UserDefaults.standard.bool(forKey: "testExportUI") {
                    UserDefaults.standard.removeObject(forKey: "testExportUI")
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    showSettings = true
                    autoExport = true
                }
            }
            #endif
        }
    }

    // MARK: - 按月

    @ViewBuilder private func monthlySection(_ all: [MonthSummary]) -> some View {
        let cal = Calendar.current
        let items = all.filter { cal.component(.year, from: $0.month) == year }.sorted { $0.month < $1.month }
        let y = YearSummary(year: year, months: items)

        Section("\(String(year)) 年合计") {
            YearCard(y: y)
        }
        Section("每月走势") {
            AmountChart(points: items.map { (ChartLabel.month($0.month), $0) }, unit: unit, domain: ChartLabel.months)
                .frame(height: 220)
            if items.contains(where: { $0.exchangeCNY > 0 }) {
                RateBarChart(points: items.filter { $0.exchangeCNY > 0 }.map { (ChartLabel.month($0.month), $0.avgRate) }, domain: ChartLabel.months)
                    .frame(height: 160)
            }
        }
        Section("每月明细") {
            if items.isEmpty { Text("这一年没有记录").foregroundStyle(.secondary) }
            ForEach(items.reversed()) { s in
                NavigationLink {
                    AppList { MonthCard(s: s) }.navigationTitle(Fmt.month(s.month))
                } label: {
                    SummaryRow(title: s.month.formatted(Date.FormatStyle(locale: L10n.locale).month(.wide)), exchangeJPY: s.exchangeJPY, exchangeCNY: s.exchangeCNY,
                               rate: s.avgRate, repaid: s.repaidCNY, expenseJPY: s.expenseJPY)
                }
            }
        }
    }

    // MARK: - 按年

    @ViewBuilder private func yearlySection(_ all: [MonthSummary]) -> some View {
        let cal = Calendar.current
        let ys = Dictionary(grouping: all) { cal.component(.year, from: $0.month) }
            .map { YearSummary(year: $0.key, months: $0.value) }
            .sorted { $0.year < $1.year }
        // 图表只画有兑换或还款的年份，避免随手记早年数据把图拉得很长
        let charted = ys.filter { $0.exchangeCNY > 0 || $0.repaidCNY > 0 || unit == 1 }

        Section("每年走势") {
            AmountChart(points: charted.map { (String($0.year), $0.asMonth) }, unit: unit)
                .frame(height: 220)
            if ys.contains(where: { $0.exchangeCNY > 0 }) {
                RateBarChart(points: ys.filter { $0.exchangeCNY > 0 }.map { (String($0.year), $0.avgRate) })
                    .frame(height: 160)
            }
        }
        Section("每年明细") {
            ForEach(ys.reversed()) { y in
                NavigationLink {
                    AppList { YearCard(y: y) }.navigationTitle("\(String(y.year)) 年")
                } label: {
                    SummaryRow(title: Fmt.year(y.year), exchangeJPY: y.exchangeJPY, exchangeCNY: y.exchangeCNY,
                               rate: y.avgRate, repaid: y.repaidCNY, expenseJPY: y.expenseJPY)
                }
            }
        }
    }

    private func years(_ all: [MonthSummary]) -> [Int] {
        let cal = Calendar.current
        var s = Set(all.map { cal.component(.year, from: $0.month) })
        s.insert(cal.component(.year, from: Date()))
        return s.sorted(by: >)
    }
}

// MARK: - 年度汇总

struct YearSummary: Identifiable {
    var id: Int { year }
    let year: Int
    var exchangeJPY = 0.0, exchangeCNY = 0.0, feeJPY = 0.0, repaidCNY = 0.0, expenseJPY = 0.0, expenseCNY = 0.0, incomeJPY = 0.0
    var exchangeCount = 0, repayCount = 0

    init(year: Int, months: [MonthSummary]) {
        self.year = year
        for m in months {
            exchangeJPY += m.exchangeJPY; exchangeCNY += m.exchangeCNY; feeJPY += m.exchangeFeeJPY
            repaidCNY += m.repaidCNY; expenseJPY += m.expenseJPY; expenseCNY += m.expenseCNY; incomeJPY += m.incomeJPY
            exchangeCount += m.exchangeCount; repayCount += m.repayCount
        }
    }

    var avgRate: Double { exchangeCNY > 0 ? exchangeJPY / exchangeCNY : 0 }

    /// 复用月度图表组件
    var asMonth: MonthSummary {
        var m = MonthSummary(month: Date())
        m.exchangeJPY = exchangeJPY; m.exchangeCNY = exchangeCNY; m.repaidCNY = repaidCNY; m.expenseJPY = expenseJPY
        return m
    }
}

struct YearCard: View {
    let y: YearSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                StatCell(title: "兑换付出日元", value: Fmt.yen(y.exchangeJPY), sub: L("%lld 笔", y.exchangeCount))
                StatCell(title: "兑换得到人民币", value: Fmt.cny(y.exchangeCNY))
            }
            HStack(alignment: .top) {
                StatCell(title: "全年平均汇率（1 元 =）", value: Fmt.rate(y.avgRate))
                StatCell(title: "手续费", value: Fmt.yen(y.feeJPY))
            }
            HStack(alignment: .top) {
                StatCell(title: "还款合计", value: Fmt.cny(y.repaidCNY), sub: L("%lld 笔", y.repayCount))
                StatCell(title: "换汇 − 还款", value: Fmt.cny(y.exchangeCNY - y.repaidCNY))
            }
            if y.expenseJPY > 0 || y.expenseCNY > 0 {
                HStack(alignment: .top) {
                    StatCell(title: "日常支出", value: Fmt.yen(y.expenseJPY), sub: y.expenseCNY > 0 ? L("另 %@", Fmt.cny(y.expenseCNY)) : nil)
                    StatCell(title: "收入", value: Fmt.yen(y.incomeJPY))
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct SummaryRow: View {
    let title: String
    let exchangeJPY: Double, exchangeCNY: Double, rate: Double, repaid: Double, expenseJPY: Double

    var body: some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if exchangeCNY > 0 {
                    Text("换 \(Fmt.yen(exchangeJPY)) → \(Fmt.cny(exchangeCNY))")
                    Text("平均 \(Fmt.rate(rate))").foregroundStyle(.secondary)
                }
                if repaid > 0 { Text("还款 \(Fmt.cny(repaid))").foregroundStyle(.orange) }
                if expenseJPY > 0 { Text("支出 \(Fmt.yen(expenseJPY))").foregroundStyle(.secondary) }
                if exchangeCNY == 0 && repaid == 0 && expenseJPY == 0 { Text("无记录").foregroundStyle(.secondary) }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }
}

// MARK: - 图表（X 轴用文字分类：月度固定 1～12 月，年度为各年份）

/// 柱状图：人民币模式画「兑换得到 vs 还款」，日元模式画「兑换付出 vs 日常支出」
struct AmountChart: View {
    let points: [(String, MonthSummary)]
    let unit: Int
    var domain: [String]? = nil

    private struct Bar: Identifiable {
        let id = UUID()
        let x: String
        let series: String
        let value: Double
    }

    private var bars: [Bar] {
        points.flatMap { x, s -> [Bar] in
            unit == 0
                ? [Bar(x: x, series: L("兑换得到"), value: s.exchangeCNY), Bar(x: x, series: L("还款"), value: s.repaidCNY)]
                : [Bar(x: x, series: L("兑换付出"), value: s.exchangeJPY), Bar(x: x, series: L("日常支出"), value: s.expenseJPY)]
        }
    }

    var body: some View {
        if points.isEmpty {
            Text("暂无数据").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(bars) { b in
                BarMark(x: .value("时间", b.x), y: .value(unit == 0 ? "人民币" : "日元", b.value))
                    .position(by: .value("类型", b.series))
                    .foregroundStyle(by: .value("类型", b.series))
            }
            .chartForegroundStyleScale(unit == 0
                ? [L("兑换得到"): Color.green, L("还款"): Color.orange]
                : [L("兑换付出"): Color.green, L("日常支出"): Color.blue])
            .modifier(XCategories(domain: domain))
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text(Self.short(d)) } }
                }
            }
            .chartLegend(position: .top, alignment: .leading)
        }
    }

    static func short(_ v: Double) -> String {
        // 中文、日语用「万」，英语用 K / M
        if L10n.current == .en {
            if v >= 1_000_000 { return (v / 1_000_000).formatted(.number.precision(.fractionLength(0...1))) + "M" }
            return v >= 1000 ? (v / 1000).formatted(.number.precision(.fractionLength(0...1))) + "K" : v.formatted(.number.precision(.fractionLength(0)))
        }
        if v >= 1_000_000 { return (v / 10000).formatted(.number.precision(.fractionLength(0))) + "万" }
        return v >= 10000 ? (v / 10000).formatted(.number.precision(.fractionLength(0...1))) + "万" : v.formatted(.number.precision(.fractionLength(0)))
    }
}

/// 平均汇率折线图
struct RateBarChart: View {
    let points: [(String, Double)]
    var domain: [String]? = nil

    var body: some View {
        let lo = (points.map(\.1).min() ?? 0) - 0.2, hi = (points.map(\.1).max() ?? 1) + 0.2
        Chart(points, id: \.0) { p in
            LineMark(x: .value("时间", p.0), y: .value("平均汇率", p.1))
                .foregroundStyle(.purple)
            PointMark(x: .value("时间", p.0), y: .value("平均汇率", p.1))
                .foregroundStyle(.purple)
                .annotation(position: .top) {
                    Text(p.1.formatted(.number.precision(.fractionLength(2)))).font(.caption2).foregroundStyle(.secondary)
                }
        }
        .chartYScale(domain: lo...hi)
        .modifier(XCategories(domain: domain))
        .padding(.top, 20)
        .overlay(alignment: .topLeading) {
            Text("平均汇率（1 元 = ? 円，越低越划算）").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct XCategories: ViewModifier {
    let domain: [String]?
    func body(content: Content) -> some View {
        if let domain { content.chartXScale(domain: domain) } else { content }
    }
}

enum ChartLabel {
    static var months: [String] {
        (1...12).map { Fmt.monthOnly(Calendar.current.date(from: DateComponents(year: 2000, month: $0, day: 1))!) }
    }
    static func month(_ d: Date) -> String { Fmt.monthOnly(d) }
}

struct MonthCard: View {
    let s: MonthSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("兑换 \(s.exchangeCount) 笔", systemImage: "arrow.left.arrow.right").font(.subheadline.bold())
            HStack(alignment: .top) {
                StatCell(title: "付出日元", value: Fmt.yen(s.exchangeJPY))
                StatCell(title: "得到人民币", value: Fmt.cny(s.exchangeCNY))
            }
            HStack(alignment: .top) {
                StatCell(title: "平均汇率（1 元 =）", value: Fmt.rate(s.avgRate))
                StatCell(title: "手续费", value: Fmt.yen(s.exchangeFeeJPY))
            }
            Divider()
            Label("还款 \(s.repayCount) 笔", systemImage: "creditcard").font(.subheadline.bold())
            HStack(alignment: .top) {
                StatCell(title: "还款人民币", value: Fmt.cny(s.repaidCNY))
                StatCell(title: "换汇 − 还款", value: Fmt.cny(s.cnyLeft))
            }
            if s.expenseJPY > 0 || s.expenseCNY > 0 || s.incomeJPY > 0 {
                Divider()
                Label("记账", systemImage: "list.bullet").font(.subheadline.bold())
                HStack(alignment: .top) {
                    StatCell(title: "支出", value: Fmt.yen(s.expenseJPY), sub: s.expenseCNY > 0 ? L("另 %@", Fmt.cny(s.expenseCNY)) : nil)
                    StatCell(title: "收入", value: Fmt.yen(s.incomeJPY), sub: s.incomeCNY > 0 ? L("另 %@", Fmt.cny(s.incomeCNY)) : nil)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
