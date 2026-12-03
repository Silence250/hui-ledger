import SwiftUI
import SwiftData
import Charts

struct DashboardView: View {
    @Query(sort: \Exchange.date, order: .reverse) private var exchanges: [Exchange]
    @Query private var repayments: [Repayment]
    @Query private var entries: [LedgerEntry]
    @Query(filter: #Predicate<Loan> { !$0.isClosed }) private var loans: [Loan]
    @State private var showSettings = false
    @State private var showImport = false

    @State private var period = 0               // 0 按月，1 按年
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var unit = 0                 // 0 人民币，1 日元

    private var months: [MonthSummary] {
        Stats.monthly(exchanges: exchanges, repayments: repayments, entries: entries)
    }

    var body: some View {
        NavigationStack {
            let all = months
            let thisMonth = Stats.monthStart(Date())
            AppList {
                if entries.isEmpty && exchanges.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("先把以前的数据导进来", systemImage: "tray.and.arrow.down").font(.headline)
                            Text("随手记的 mymoney.sqlite 可以一次导入全部历史记账；Revolut 截图可以在「兑换」里一次选很多张识别。")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("导入随手记数据") { showImport = true }.buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("本月（\(Fmt.month(thisMonth))）") {
                    let cur = all.first { $0.month == thisMonth } ?? MonthSummary(month: thisMonth)
                    NavigationLink {
                        AppList { MonthCard(s: cur) }.navigationTitle(Fmt.month(thisMonth))
                    } label: {
                        HStack {
                            StatCell(title: "兑换得到", value: Fmt.cny(cur.exchangeCNY), sub: cur.exchangeCNY > 0 ? "平均 \(Fmt.rate(cur.avgRate))" : nil)
                            StatCell(title: "还款", value: Fmt.cny(cur.repaidCNY))
                            StatCell(title: "支出", value: Fmt.jpy(cur.expenseJPY) + " 円")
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
                            ForEach(years(all), id: \.self) { Text(String($0) + " 年").tag($0) }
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

                if !loans.isEmpty {
                    Section("借款") {
                        HStack {
                            StatCell(title: "还剩", value: Fmt.cny(loans.reduce(0) { $0 + $1.remainingCNY }), sub: "\(loans.count) 笔未还清")
                            let monthly = loans.reduce(0) { $0 + $1.monthlyCNY }
                            StatCell(title: "每月固定要还", value: monthly > 0 ? Fmt.cny(monthly) : "-")
                        }
                        ForEach(upcoming, id: \.0.persistentModelID) { loan, date in
                            HStack {
                                Text(loan.name)
                                Spacer()
                                Text(Fmt.day(date)).foregroundStyle(.secondary)
                                if loan.paidThisMonth() {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("汇账本")
            .toolbar {
                ToolbarItem {
                    Button { showSettings = true } label: { Label("设置", systemImage: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showImport) { MyMoneyImportView() }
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
                    SummaryRow(title: s.month.formatted(.dateTime.month(.wide)), exchangeJPY: s.exchangeJPY, exchangeCNY: s.exchangeCNY,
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
                    SummaryRow(title: "\(String(y.year)) 年", exchangeJPY: y.exchangeJPY, exchangeCNY: y.exchangeCNY,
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

    private var upcoming: [(Loan, Date)] {
        loans.compactMap { l in l.nextDueDate().map { (l, $0) } }.sorted { $0.1 < $1.1 }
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
            HStack {
                StatCell(title: "兑换付出日元", value: Fmt.jpy(y.exchangeJPY) + " 円", sub: "\(y.exchangeCount) 笔")
                StatCell(title: "兑换得到人民币", value: Fmt.cny(y.exchangeCNY))
            }
            HStack {
                StatCell(title: "全年平均汇率（1 元 =）", value: Fmt.rate(y.avgRate) + " 円")
                StatCell(title: "手续费", value: Fmt.jpy(y.feeJPY) + " 円")
            }
            HStack {
                StatCell(title: "还款合计", value: Fmt.cny(y.repaidCNY), sub: "\(y.repayCount) 笔")
                StatCell(title: "换汇 − 还款", value: Fmt.cny(y.exchangeCNY - y.repaidCNY))
            }
            if y.expenseJPY > 0 || y.expenseCNY > 0 {
                HStack {
                    StatCell(title: "日常支出", value: Fmt.jpy(y.expenseJPY) + " 円", sub: y.expenseCNY > 0 ? "另 \(Fmt.cny(y.expenseCNY))" : nil)
                    StatCell(title: "收入", value: Fmt.jpy(y.incomeJPY) + " 円")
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
                    Text("换 \(Fmt.jpy(exchangeJPY)) 円 → \(Fmt.cny(exchangeCNY))")
                    Text("平均 \(Fmt.rate(rate))").foregroundStyle(.secondary)
                }
                if repaid > 0 { Text("还款 \(Fmt.cny(repaid))").foregroundStyle(.orange) }
                if expenseJPY > 0 { Text("支出 \(Fmt.jpy(expenseJPY)) 円").foregroundStyle(.secondary) }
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
                ? [Bar(x: x, series: "兑换得到", value: s.exchangeCNY), Bar(x: x, series: "还款", value: s.repaidCNY)]
                : [Bar(x: x, series: "兑换付出", value: s.exchangeJPY), Bar(x: x, series: "日常支出", value: s.expenseJPY)]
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
                ? ["兑换得到": Color.green, "还款": Color.orange]
                : ["兑换付出": Color.green, "日常支出": Color.blue])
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
    static let months = (1...12).map { "\($0)月" }
    static func month(_ d: Date) -> String { "\(Calendar.current.component(.month, from: d))月" }
}

struct MonthCard: View {
    let s: MonthSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("兑换 \(s.exchangeCount) 笔", systemImage: "arrow.left.arrow.right").font(.subheadline.bold())
            HStack {
                StatCell(title: "付出日元", value: Fmt.jpy(s.exchangeJPY) + " 円")
                StatCell(title: "得到人民币", value: Fmt.cny(s.exchangeCNY))
            }
            HStack {
                StatCell(title: "平均汇率（1 元 =）", value: Fmt.rate(s.avgRate) + " 円")
                StatCell(title: "手续费", value: Fmt.jpy(s.exchangeFeeJPY) + " 円")
            }
            Divider()
            Label("还款 \(s.repayCount) 笔", systemImage: "creditcard").font(.subheadline.bold())
            HStack {
                StatCell(title: "还款人民币", value: Fmt.cny(s.repaidCNY))
                StatCell(title: "换汇 − 还款", value: Fmt.cny(s.cnyLeft))
            }
            if s.expenseJPY > 0 || s.expenseCNY > 0 || s.incomeJPY > 0 {
                Divider()
                Label("记账", systemImage: "list.bullet").font(.subheadline.bold())
                HStack {
                    StatCell(title: "支出", value: Fmt.jpy(s.expenseJPY) + " 円", sub: s.expenseCNY > 0 ? "另 \(Fmt.cny(s.expenseCNY))" : nil)
                    StatCell(title: "收入", value: Fmt.jpy(s.incomeJPY) + " 円", sub: s.incomeCNY > 0 ? "另 \(Fmt.cny(s.incomeCNY))" : nil)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
