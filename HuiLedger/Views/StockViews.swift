import SwiftUI
import SwiftData
import Charts

// MARK: - 股票资产
//
// 从券商截图导入持仓 → 每次导入存一天的快照 → 主页看合计、曲线、每只股票、配当金

/// 价格/成本的显示位数（美元 2 位，日元 0～1 位）
enum Price {
    typealias P = FloatingPointFormatStyle<Double>.Configuration.Precision
    static func digits(_ currency: String) -> P { currency == "USD" ? .fractionLength(2) : .fractionLength(0...1) }
    static func costDigits(_ currency: String) -> P { currency == "USD" ? .fractionLength(2) : .fractionLength(0...2) }
}

/// 涨还是跌的颜色（日本和中国的习惯：红涨绿跌）
enum StockColor {
    static let up = Color(red: 0.86, green: 0.21, blue: 0.24)
    static let down = Color(red: 0.10, green: 0.58, blue: 0.42)
    static func of(_ v: Double) -> Color { v > 0 ? up : v < 0 ? down : .secondary }
}

struct StockHomeView: View {
    @Environment(\.modelContext) private var context
    @Query private var stocks: [Stock]
    @Query(sort: \StockSnapshot.date) private var snapshots: [StockSnapshot]
    @Query(sort: \Dividend.recordDate, order: .reverse) private var dividends: [Dividend]

    @State private var showImport = false
    @State private var showDivPlan = false
    @State private var showCSV = false
    @State private var metric: Metric = .value
    @State private var range: Range = .threeMonths

    enum Metric: String, CaseIterable, Identifiable {
        case value, profit, today
        var id: String { rawValue }
        var title: String {
            switch self {
            case .value: L("总资产")
            case .profit: L("累计盈亏")
            case .today: L("当日涨跌")
            }
        }
    }
    enum Range: String, CaseIterable, Identifiable {
        case oneMonth = "1M", threeMonths = "3M", sixMonths = "6M", oneYear = "1Y", all = "全部"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .oneMonth: L("1 个月")
            case .threeMonths: L("3 个月")
            case .sixMonths: L("6 个月")
            case .oneYear: L("1 年")
            case .all: L("全部")
            }
        }
        var days: Int? {
            switch self {
            case .oneMonth: 31
            case .threeMonths: 92
            case .sixMonths: 183
            case .oneYear: 366
            case .all: nil
            }
        }
    }

    private var active: [Stock] { stocks.filter { !$0.isClosed && $0.shares > 0 } }
    private var totalValue: Double { active.reduce(0) { $0 + $1.marketValueJPY } }
    private var totalCost: Double { active.reduce(0) { $0 + $1.costJPY } }
    private var totalProfit: Double { active.reduce(0) { $0 + $1.profitJPY } }
    private var todayChange: Double { active.reduce(0) { $0 + $1.dayChange } }
    private var gainSum: Double { active.filter { $0.profitJPY > 0 }.reduce(0) { $0 + $1.profitJPY } }
    private var lossSum: Double { active.filter { $0.profitJPY < 0 }.reduce(0) { $0 + $1.profitJPY } }
    private var profitPct: Double { totalCost > 0 ? totalProfit / totalCost : 0 }

    private var thisYearDividend: Double {
        let y = Calendar.current.component(.year, from: Date())
        return dividends.filter { Calendar.current.component(.year, from: $0.recordDate) == y }
            .reduce(0) { $0 + $1.amountJPY }
    }
    private var nextDividend: Dividend? { DividendPlan.next(dividends) }
    /// 「下次入金」下面那行：还有几天 + 税后金额，推出来的标「预计」
    private func nextSub(_ d: Dividend) -> String {
        let date = DividendPlan.payDate(d, all: dividends)
        let money = Fmt.jpy(d.afterTaxJPY)
        if let days = DividendPlan.daysText(date) {
            return d.payDateKnown ? L("%@ · 税后 %@", days, money) : L("预计 · %@ · 税后 %@", days, money)
        }
        return d.payDateKnown ? L("还没确认 · 税后 %@", money) : L("预计已过 · 税后 %@", money)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if active.isEmpty && snapshots.isEmpty {
                        emptySection
                    } else {
                        summaryCard
                        chartCard
                        holdingsCard
                        dividendCard
                    }
                }
                .padding()
                #if os(macOS)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
                #endif
            }
            .background(Color.appBackground)
            .navigationTitle("股票")
            .appChrome()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showImport = true } label: { Label("导入持仓截图", systemImage: "doc.viewfinder") }
                        Button { showDivPlan = true } label: { Label("从个股截图推算配当", systemImage: "calendar.badge.clock") }
                        Button { showCSV = true } label: { Label("导入券商 CSV", systemImage: "square.and.arrow.down") }
                        Divider()
                        NavigationLink { RealizedListView() } label: { Label("收益记录", systemImage: "list.bullet.rectangle") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(isPresented: $showImport) { StockImportView() }
            .sheet(isPresented: $showDivPlan) { DividendPlanImportView() }
            .sheet(isPresented: $showCSV) { TradeImportView() }
        }
    }

    // MARK: 空状态

    private var emptySection: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有持仓").font(.headline)
            Text("把券商 App 的持仓截图（手机或电脑版都行）导入进来，\n我会认出每只股票的数量、成本价、现价和盈亏，\n以后每天截一张，就能看总额和曲线的变化。")
                .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button { showImport = true } label: { Label("导入持仓截图", systemImage: "photo.on.rectangle.angled") }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    // MARK: 顶部合计

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("持仓总额").font(.caption).foregroundStyle(.secondary)
                Text(Fmt.jpy(totalValue)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                HStack(spacing: 8) {
                    Text(Fmt.signedYen(totalProfit) + "（" + Fmt.pct(profitPct) + "）")
                        .font(.callout.weight(.medium)).foregroundStyle(StockColor.of(totalProfit))
                    Text("今日 \(Fmt.signedYen(todayChange))")
                        .font(.callout).foregroundStyle(StockColor.of(todayChange))
                }
                .monospacedDigit()
            }

            Divider()

            HStack(alignment: .top, spacing: 10) {
                StatCell(title: "收益合计", value: Fmt.signedYen(gainSum), sub: L("%lld 只在赚", active.filter { $0.profitJPY > 0 }.count))
                StatCell(title: "亏损合计", value: Fmt.signedYen(lossSum), sub: L("%lld 只在亏", active.filter { $0.profitJPY < 0 }.count))
                StatCell(title: "持仓", value: L("%lld 只", active.count), sub: L("成本 %@", Fmt.jpy(totalCost)))
            }
            .font(.callout)

            HStack(spacing: 10) {
                StatCell(title: "今年配当", value: Fmt.jpy(thisYearDividend), sub: L("税前"))
                StatCell(title: "下次入金",
                         value: nextDividend.map { Fmt.monthDay(DividendPlan.payDate($0, all: dividends)) } ?? "—",
                         sub: nextDividend.map { nextSub($0) } ?? L("还没有记录"))
            }
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    // MARK: 曲线

    struct Point: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    private var points: [Point] {
        let all = snapshots.sorted { $0.date < $1.date }
        let filtered: [StockSnapshot]
        if let days = range.days, let start = Calendar.current.date(byAdding: .day, value: -days, to: Date()) {
            filtered = all.filter { $0.date >= start }
        } else {
            filtered = all
        }
        return filtered.map { s in
            switch metric {
            case .value: Point(date: s.date, value: s.totalValueJPY)
            case .profit: Point(date: s.date, value: s.pnl)
            case .today: Point(date: s.date, value: s.dayChangeJPY)
            }
        }
    }

    private var chartCard: some View {
        let data = points
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $metric) {
                    ForEach(Metric.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if data.count < 2 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(data.count == 1 ? L("只有一天的数据") : L("还没有数据")).font(.callout).foregroundStyle(.secondary)
                    Text("每天导入一次截图，这里就会出现总资产 / 盈亏的曲线。").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 18)
            } else {
                chart(data)
            }
            HStack(spacing: 6) {
                ForEach(Range.allCases) { r in
                    Button {
                        range = r
                    } label: {
                        Text(r.title).font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(range == r ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                            .foregroundStyle(range == r ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    @State private var selectedDate: Date?

    @ViewBuilder private func chart(_ data: [Point]) -> some View {
        let lo = data.map(\.value).min() ?? 0, hi = data.map(\.value).max() ?? 1
        let pad = max((hi - lo) * 0.15, max(abs(hi) * 0.01, 1))
        let shown = selectedDate.flatMap { d in data.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) } } ?? data[data.count - 1]

        HStack(alignment: .firstTextBaseline) {
            Text(Fmt.jpy(shown.value)).font(.title3.weight(.semibold)).monospacedDigit()
            Text(Fmt.fullDay(shown.date)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            let diff = data.count > 1 ? data[data.count - 1].value - data[0].value : 0
            Text(L("这段时间 %@", Fmt.signedYen(diff))).font(.caption).foregroundStyle(StockColor.of(diff))
        }

        Chart {
            ForEach(data) { p in
                AreaMark(x: .value("日期", p.date), y: .value("金额", p.value))
                    .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.22), Color.accentColor.opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("日期", p.date), y: .value("金额", p.value))
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.monotone)
            }
            if let d = selectedDate {
                RuleMark(x: .value("日期", d)).foregroundStyle(.secondary.opacity(0.4))
            }
        }
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks(position: .trailing) { v in
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(short(d)).font(.caption2) }
                }
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
            }
        }
        .frame(height: 170)
    }

    private func short(_ v: Double) -> String {
        if abs(v) >= 10000 { return String(format: "%.0f万", v / 10000) }
        return String(format: "%.0f", v)
    }

    // MARK: 持仓列表

    private var holdingsCard: some View {
        let list = active.sorted { $0.marketValueJPY > $1.marketValueJPY }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("持仓").font(.headline)
                Spacer()
                NavigationLink { DividendListView() } label: {
                    Text("配当金").font(.callout)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)

            ForEach(Array(list.enumerated()), id: \.element.uid) { i, s in
                NavigationLink { StockDetailView(stock: s) } label: { stockRow(s) }
                    .buttonStyle(.plain)
                if i < list.count - 1 { Divider().padding(.leading, 16) }
            }
        }
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    private func stockRow(_ s: Stock) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.name).font(.callout.weight(.medium)).lineLimit(1)
                    if s.market == "US" { Tag(text: "美股", color: .blue) }
                    else if s.market == "FUND" { Tag(text: "基金", color: .purple) }
                    else if !s.account.isEmpty { Tag(text: LocalizedStringKey(s.account), color: .gray) }
                }
                HStack(spacing: 8) {
                    Text(s.code.isEmpty ? Fmt.shares(s.shares, market: s.market) : s.code).font(.caption).foregroundStyle(.secondary)
                    Text(Fmt.shares(s.shares, market: s.market)).font(.caption).foregroundStyle(.secondary)
                    Text(priceText(s)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.jpy(s.marketValueJPY)).font(.callout).monospacedDigit()
                Text(Fmt.signedYen(s.profitJPY) + " " + Fmt.pct(s.profitPct))
                    .font(.caption).foregroundStyle(StockColor.of(s.profitJPY)).monospacedDigit()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func priceText(_ s: Stock) -> String {
        let p = s.price.formatted(.number.precision(Price.digits(s.currency)))
        let unit = s.market == "FUND" ? L("基准价") : L("现价")
        return "\(unit) \(p)" + (s.currency == "USD" ? " USD" : "")
    }

    // MARK: 配当

    private var dividendCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("配当金").font(.headline)
                Spacer()
                NavigationLink { DividendListView() } label: { Text("全部").font(.callout) }
            }
            Text("今年 \(Fmt.jpy(thisYearDividend))（税后约 \(Fmt.jpy(dividends.filter { Calendar.current.component(.year, from: $0.recordDate) == Calendar.current.component(.year, from: Date()) }.reduce(0) { $0 + $1.afterTaxJPY }))）")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(dividendRows) { d in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(d.name).font(.callout).lineLimit(1)
                            if d.needsReview { Tag(text: "未确认", color: .orange) }
                        }
                        Text(DividendPlan.payLine(d, all: dividends))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Text(Fmt.jpy(d.amountJPY)).font(.callout).monospacedDigit()
                    Text(d.needsReview ? L("待确认") : d.statusTitle)
                        .font(.caption2)
                        .foregroundStyle(d.needsReview ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .frame(width: 42, alignment: .trailing)
                }
            }
            if dividends.isEmpty { Text("还没有记录").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    /// 配当卡片里那几条：还没到账的排前面（按入金日），然后才是已经到账的
    private var dividendRows: [Dividend] {
        let pending = DividendPlan.pending(dividends)
        let done = dividends.filter(\.received).sorted { $0.recordDate > $1.recordDate }
        return Array((pending + done).prefix(3))
    }
}

// MARK: - 单只股票

struct StockDetailView: View {
    @Bindable var stock: Stock
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var snapshots: [StockSnapshot]
    @Query private var dividends: [Dividend]
    @State private var editing = false
    @State private var addingDividend = false
    @State private var confirmDelete = false

    private var myLines: [(Date, Double, Double)] {
        snapshots.compactMap { snap in
            guard let l = (snap.lines ?? []).first(where: { $0.codeKey == stock.codeKey }) else { return nil }
            return (snap.date, l.valueJPY, l.pnlJPY)
        }.sorted { $0.0 < $1.0 }
    }
    private var myDividends: [Dividend] {
        dividends.filter { $0.codeKey == stock.codeKey }.sorted { $0.recordDate > $1.recordDate }
    }

    var body: some View {
        AppList {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Fmt.jpy(stock.marketValueJPY)).font(.system(size: 30, weight: .semibold)).monospacedDigit()
                        Spacer()
                        Text(Fmt.signedYen(stock.profitJPY) + "（" + Fmt.pct(stock.profitPct) + "）")
                            .font(.callout.weight(.medium)).foregroundStyle(StockColor.of(stock.profitJPY))
                    }
                    HStack(spacing: 10) {
                        Text("今日 \(Fmt.signedYen(stock.dayChange))").foregroundStyle(StockColor.of(stock.dayChange))
                        Text(Fmt.pct(stock.dayChangePct))
                    }
                    .font(.caption).monospacedDigit()
                }
                HStack(spacing: 10) {
                    StatCell(title: "持有", value: Fmt.shares(stock.shares, market: stock.market), sub: stock.code.isEmpty ? nil : stock.code)
                    StatCell(title: "平均成本", value: costText)
                    StatCell(title: "现价", value: priceText)
                }
                LabeledContent("市值 / 成本") { Text(verbatim: "\(Fmt.jpy(stock.marketValueJPY)) / \(Fmt.jpy(stock.costJPY))").monospacedDigit() }
                if stock.currency == "USD" {
                    LabeledContent("汇率") { Text(String(format: "1 USD = %.2f 円", stock.fx)) }
                }
                if !stock.account.isEmpty { LabeledContent("口座") { Text(stock.account) } }
                LabeledContent("数据日期") { Text(Fmt.fullDay(stock.snapshotDate)) }
            }

            if myLines.count >= 2 {
                Section("市值变化") {
                    Chart {
                        ForEach(Array(myLines.enumerated()), id: \.offset) { _, x in
                            LineMark(x: .value("日期", x.0), y: .value("市值", x.1)).interpolationMethod(.monotone)
                        }
                    }
                    .frame(height: 150)
                }
            }

            Section {
                if myDividends.isEmpty {
                    Text("还没有这只股票的配当记录").font(.callout).foregroundStyle(.secondary)
                    Button { addingDividend = true } label: { Label("记一笔配当金", systemImage: "plus") }
                } else {
                    ForEach(myDividends) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("每株 %@ 円 × %@", d.perShare.formatted(), Fmt.shares(d.shares, market: stock.market))).font(.callout)
                                Text(DividendPlan.recordLine(d, all: dividends))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Fmt.jpy(d.amountJPY)).monospacedDigit()
                                Text(d.statusTitle).font(.caption2).foregroundStyle(d.received ? StockColor.down : .secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("配当金")
            }
        }
        .navigationTitle(stock.name)
        .appChrome()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { editing = true } label: { Label("修改持仓", systemImage: "pencil") }
                    Button { addingDividend = true } label: { Label("记一笔配当金", systemImage: "yensign.circle") }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("删除这只股票", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $editing) { StockEditView(stock: stock) }
        .sheet(isPresented: $addingDividend) { DividendEditView(initialCodeKey: stock.codeKey) }
        .deleteConfirm($confirmDelete) {
            context.delete(stock)
            dismiss()
        }
    }

    private var costText: String {
        let v = stock.avgCost.formatted(.number.precision(Price.costDigits(stock.currency)))
        return v + (stock.currency == "USD" ? " USD" : L(" 円"))
    }
    private var priceText: String {
        let v = stock.price.formatted(.number.precision(Price.digits(stock.currency)))
        return v + (stock.currency == "USD" ? " USD" : L(" 円"))
    }

}

// MARK: - 修改持仓

struct StockEditView: View {
    @Bindable var stock: Stock
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $stock.name)
                    TextField("代码", text: $stock.code)
                    Picker("市场", selection: $stock.market) {
                        Text("日股").tag("JP")
                        Text("美股").tag("US")
                        Text("基金").tag("FUND")
                    }
                    Picker("币种", selection: $stock.currency) {
                        Text("日元").tag("JPY")
                        Text("美元").tag("USD")
                    }
                }
                Section("数量 / 价格") {
                    AmountField(title: "持有数量", value: $stock.shares)
                    AmountField(title: "平均成本", value: $stock.avgCost)
                    AmountField(title: "现价", value: $stock.price)
                    if stock.currency == "USD" { AmountField(title: "汇率（1 美元 = 円）", value: $stock.fxRate) }
                }
                Section {
                    AmountField(title: "市值（円）", value: $stock.valueJPY)
                    AmountField(title: "盈亏（円）", value: $stock.pnlJPY)
                } footer: {
                    Text("券商给了市值和盈亏就填这两项，没给就留 0，按「数量 × 现价 × 汇率」自己算。")
                }
                Section {
                    Toggle("已经卖了", isOn: $stock.isClosed)
                }
            }
            .sheetForm()
            .navigationTitle("修改持仓")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

// MARK: - 配当金清单

struct DividendListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Dividend.recordDate, order: .reverse) private var dividends: [Dividend]
    @Query private var stocks: [Stock]
    @State private var adding = false
    @State private var planImport = false
    @State private var importing = false
    @State private var editing: Dividend?
    @State private var year: Int = {
        #if DEBUG
        let y = UserDefaults.standard.integer(forKey: "divYear")
        if y > 2000 { return y }
        #endif
        return Calendar.current.component(.year, from: Date())
    }()

    private var years: [Int] {
        let set = Set(dividends.map { Calendar.current.component(.year, from: $0.recordDate) })
        return Array(Set(set).union([Calendar.current.component(.year, from: Date())])).sorted(by: >)
    }
    private var shown: [Dividend] {
        dividends.filter { Calendar.current.component(.year, from: $0.recordDate) == year }
    }
    private var total: Double { shown.reduce(0) { $0 + $1.amountJPY } }
    /// 税后合计：CSV 导入的用实际到手金额，截图/手填的按 20.315% 估
    private var afterTax: Double { shown.reduce(0) { $0 + $1.afterTaxJPY } }
    /// 已到账（税后）
    private var received: Double { shown.filter(\.received).reduce(0) { $0 + $1.afterTaxJPY } }
    /// 还没到账（税后）
    private var pending: Double { shown.filter { !$0.received }.reduce(0) { $0 + $1.afterTaxJPY } }
    /// 接下来会 / 该入金的（入金日不知道的按推算排进去）
    private var upcoming: [Dividend] {
        let today = Calendar.current.startOfDay(for: Date())
        return DividendPlan.pending(dividends)
            .filter { Calendar.current.startOfDay(for: DividendPlan.payDate($0, all: dividends)) >= today }
    }

    var body: some View {
        AppList {
            Section {
                HStack(spacing: 10) {
                    StatCell(title: "\(Fmt.year(year)) 合计", value: Fmt.jpy(total), sub: L("税后 %@", Fmt.jpy(afterTax)))
                    StatCell(title: "已入金", value: Fmt.jpy(received))
                    StatCell(title: "预计", value: Fmt.jpy(pending))
                }
                Picker("年份", selection: $year) {
                    ForEach(years, id: \.self) { Text(verbatim: String($0) + L(" 年")).tag($0) }
                }
            }

            if !upcoming.isEmpty {
                Section {
                    ForEach(upcoming) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).font(.callout)
                                Text(DividendPlan.payLine(d, all: dividends))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Fmt.jpy(d.afterTaxJPY)).font(.callout.monospacedDigit())
                                Text(L("税后")).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("接下来入金")
                } footer: {
                    Text("入金日还不知道的，按这只股票以前「権利確定日 → 入金日」隔的天数推算；一次都没入过就按 3 个月估。实际到账后点一下可以改。")
                }
            }

            Section("\(Fmt.year(year)) 的配当") {
                if shown.isEmpty {
                    Text("这一年还没有配当记录").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(shown) { d in
                    Button { editing = d } label: { dividendRow(d) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) {
                                context.delete(d)
                            } label: { Label("删除", systemImage: "trash") }
                            Button {
                                markReceived(d)
                            } label: { Label("标记入金", systemImage: "checkmark") }
                        }
                        .contextMenu {
                            if d.needsReview {
                                Button {
                                    confirm(d)
                                } label: { Label("确认这条", systemImage: "checkmark.seal") }
                                Divider()
                            }
                            Button("修改入金日") { editing = d }
                            Button("标记已确定") { confirm(d) }
                            Button("标记已入金") { markReceived(d) }
                            Button("改回预计") { d.status = 0; d.needsReview = false }
                            Divider()
                            Button("删除", role: .destructive) { context.delete(d) }
                        }
                }
            }
        }
        .navigationTitle("配当金")
        .appChrome()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { adding = true } label: { Label("手动加一笔", systemImage: "plus") }
                        .disabled(stocks.isEmpty)
                    Button { planImport = true } label: { Label("从个股截图推算下次入金", systemImage: "calendar.badge.clock") }
                    Button { importing = true } label: { Label("导入券商 CSV", systemImage: "square.and.arrow.down") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $adding) { DividendEditView() }
        .sheet(isPresented: $planImport) { DividendPlanImportView() }
        .sheet(isPresented: $importing) { TradeImportView() }
        .sheet(item: $editing) { DividendEditView(dividend: $0) }
    }

    /// 一条配当：名称 + 「権利 8月31日 · 入金 11月12日」+ 金额和状态
    private func dividendRow(_ d: Dividend) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(d.name).font(.callout).lineLimit(1)
                    if d.needsReview {
                        Tag(text: "未确认", color: .orange)
                    }
                }
                Text(DividendPlan.recordLine(d, all: dividends))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.jpy(d.amountJPY)).font(.callout).monospacedDigit()
                if d.needsReview {
                    // 推算出来的，等你确认
                    Button { confirm(d) } label: {
                        Text("确认").font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.orange)
                } else {
                    Text(d.statusTitle).font(.caption2).foregroundStyle(d.received ? StockColor.down : .secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    /// 用户确认了这条推算出来的配当
    private func confirm(_ d: Dividend) {
        d.needsReview = false
        d.status = d.payDateKnown && d.payDate <= Date() ? 2 : 1
        d.updatedAt = Date()
        try? context.save()
    }

    /// 标记成已入金：入金日还不知道就填今天
    private func markReceived(_ d: Dividend) {
        if !d.payDateKnown { d.payDate = Calendar.current.startOfDay(for: Date()) }
        d.status = 2
        try? context.save()
    }
}

// MARK: - 手动加配当

struct DividendEditView: View {
    /// 传进来就是改这一条，不传就是新加
    var dividend: Dividend? = nil
    /// 新加时默认选中的股票
    var initialCodeKey: String = ""

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var stocks: [Stock]

    @State private var codeKey = ""
    @State private var recordDate = Date()
    @State private var perShare: Double = 0
    @State private var shares: Double = 0
    @State private var payDate = Date()
    @State private var hasPayDate = false
    @State private var status = 0

    private var stock: Stock? { stocks.first { $0.codeKey == codeKey } }
    private var amount: Double { perShare * shares }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("股票", selection: $codeKey) {
                        ForEach(stocks.filter { !$0.isClosed }) { s in
                            Text(s.name).tag(s.codeKey)
                        }
                    }
                    .onChange(of: codeKey) { _, _ in
                        if let s = stock, shares == 0 { shares = s.shares }
                    }
                }
                Section {
                    DatePicker("権利確定日", selection: $recordDate, displayedComponents: .date)
                    AmountField(title: "每株配当（円）", value: $perShare)
                    AmountField(title: "持有股数", value: $shares)
                    LabeledContent("金额") { Text(Fmt.jpy(amount)).monospacedDigit() }
                }
                Section {
                    Toggle("知道入金日", isOn: $hasPayDate)
                    if hasPayDate { DatePicker("入金日", selection: $payDate, displayedComponents: .date) }
                    Picker("状态", selection: $status) {
                        Text("预计").tag(0)
                        Text("已确定").tag(1)
                        Text("已入金").tag(2)
                    }
                    if !hasPayDate {
                        LabeledContent("还没填入金日") {
                            Text(L("先按 %@ 估算", Fmt.monthDay(estimate)))
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .sheetForm()
            .navigationTitle(dividend == nil ? "配当金" : "修改配当")
            .onAppear(perform: load)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(stock == nil || perShare <= 0)
                }
            }
        }
    }

    /// 没填入金日时的估算（用这只股票以前的天数，没有就 +3 个月）
    private var estimate: Date {
        let all = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
        return DividendPlan.estimate(recordDate: recordDate, codeKey: codeKey, all: all)
    }

    private func load() {
        if let x = dividend {
            codeKey = x.codeKey
            recordDate = x.recordDate
            perShare = x.perShare
            shares = x.shares
            hasPayDate = x.payDateKnown
            if x.payDateKnown { payDate = x.payDate }
            status = x.status
        } else {
            if codeKey.isEmpty {
                codeKey = [initialCodeKey, stocks.first(where: { !$0.isClosed })?.codeKey ?? ""]
                    .first { k in stocks.contains { $0.codeKey == k } } ?? ""
            }
            if shares == 0 { shares = stock?.shares ?? 0 }
        }
    }

    private func save() {
        guard let s = stock else { return }
        let d: Dividend
        if let x = dividend {
            d = x
            // 股票换了就跟着换（同一只才允许改）
            d.codeKey = s.codeKey
            d.name = s.name
        } else {
            d = Dividend(codeKey: s.codeKey, name: s.name, recordDate: recordDate, perShare: perShare, shares: shares)
            context.insert(d)
        }
        d.recordDate = recordDate
        d.perShare = perShare
        d.shares = shares
        d.amountJPY = perShare * shares
        d.payDate = hasPayDate ? payDate : .distantPast
        d.status = status
        d.updatedAt = Date()
        try? context.save()
        dismiss()
    }
}
