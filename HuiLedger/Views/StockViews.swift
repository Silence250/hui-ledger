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
    @Query(sort: \CashFlow.date) private var cashFlows: [CashFlow]

    // 联网自动更新到的「1 美元 = 多少日元」（读它顺便让界面在更新后刷新）
    @AppStorage("usdJpyRate.v1") private var liveUSDJPY = 0.0
    @AppStorage("usdJpyRateDate.v1") private var liveUSDJPYDate = 0.0
    // 上次联网取到股价的时间（取到后界面跟着刷新）
    @AppStorage("liveQuoteOK.v1") private var liveQuoteOK = 0.0

    @State private var showImport = false
    @State private var showDivPlan = false
    @State private var showCSV = false
    @State private var showCashFlow = false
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

    /// 持有中的股票。同一只库里可能还留着几条旧的（账户列不同 / 名字被截断 / 两台机各导过），
    /// 这里先按「身份」合成一条再算合计和列表，不会再显示成重复的几行
    private var active: [Stock] { StockDedupe.merged(stocks.filter { !$0.isClosed && $0.shares > 0 }) }

    // MARK: 分开币种合计
    // 美股直接用美元显示，日元部分 = 日股 + 基金（不折算）

    private var usdStocks: [Stock] { active.filter { $0.currency == "USD" } }
    private var jpyStocks: [Stock] { active.filter { $0.currency != "USD" } }
    private var hasUSD: Bool { !usdStocks.isEmpty }
    /// 日元部分（日股 + 基金）
    private var jpyValue: Double { jpyStocks.reduce(0) { $0 + $1.marketValueNative } }
    private var jpyProfit: Double { jpyStocks.reduce(0) { $0 + $1.profitNative } }
    private var jpyToday: Double { jpyStocks.reduce(0) { $0 + $1.dayChangeNative } }
    /// 日股都知道今日涨跌了才显示合计（基金没有行情代码，不卡它）；否则显示「—」
    private var jpyTodayKnown: Bool { Self.todayKnown(jpyStocks) }
    private var usdTodayKnown: Bool { Self.todayKnown(usdStocks) }
    static func todayKnown(_ list: [Stock]) -> Bool {
        let quoted = list.filter { $0.market != "FUND" }
        if quoted.isEmpty { return list.contains(where: \.dayChangeKnown) }
        return quoted.allSatisfy(\.dayChangeKnown)
    }
    private var jpyCost: Double { jpyStocks.reduce(0) { $0 + $1.costNative } }
    private var jpyGain: Double { jpyStocks.filter { $0.profitNative > 0 }.reduce(0) { $0 + $1.profitNative } }
    private var jpyLoss: Double { jpyStocks.filter { $0.profitNative < 0 }.reduce(0) { $0 + $1.profitNative } }
    /// 美元部分（美股）
    private var usdValue: Double { usdStocks.reduce(0) { $0 + $1.marketValueNative } }
    private var usdProfit: Double { usdStocks.reduce(0) { $0 + $1.profitNative } }
    private var usdToday: Double { usdStocks.reduce(0) { $0 + $1.dayChangeNative } }
    private var usdCost: Double { usdStocks.reduce(0) { $0 + $1.costNative } }
    private var usdGain: Double { usdStocks.filter { $0.profitNative > 0 }.reduce(0) { $0 + $1.profitNative } }
    private var usdLoss: Double { usdStocks.filter { $0.profitNative < 0 }.reduce(0) { $0 + $1.profitNative } }
    /// 美股折合日元（只用来在底下写一行说明）
    private var usdValueInJPY: Double { usdStocks.reduce(0) { $0 + $1.marketValueJPY } }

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
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    if active.isEmpty && snapshots.isEmpty {
                        emptySection
                    } else {
                        summaryCard
                        chartCard
                        holdingsCard.id("holdings")
                        dividendCard
                    }
                }
                .padding()
                #if os(macOS)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
                #endif
            }
            #if DEBUG
            .task {
                // 仅调试版：-scrollHoldings YES 直接滚到持仓列表，方便截图核对有没有重复
                if UserDefaults.standard.bool(forKey: "scrollHoldings") {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    withAnimation { proxy.scrollTo("holdings", anchor: .top) }
                }
            }
            #endif
            }
            .background(Color.appBackground)
            .navigationTitle("股票")
            .appChrome()
            // 打开股票页就联网取最新股价和前日收盘（下拉也能刷新）；取不到就保留上次的价格
            .task { await LiveQuote.refresh(context: context) }
            .refreshable { await LiveQuote.refresh(context: context) }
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
            #if DEBUG
            .task {
                if UserDefaults.standard.bool(forKey: "openStockImport") { showImport = true }
                if UserDefaults.standard.bool(forKey: "openCashFlow") { showCashFlow = true }
            }
            #endif
            .sheet(isPresented: $showDivPlan) { DividendPlanImportView() }
            .sheet(isPresented: $showCSV) { TradeImportView() }
            .sheet(isPresented: $showCashFlow) { CashFlowEditView() }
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
            VStack(alignment: .leading, spacing: 5) {
                Text("持仓合计").font(.caption).foregroundStyle(.secondary)

                // 日元、美元分开合计：日元部分 = 日股 + 基金，美元部分 = 美股
                // 全是美股时就不显示那个多余的 ¥0
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if showJpy {
                        Text(Fmt.jpy(jpyValue))
                            .font(.system(size: 32, weight: .semibold))
                    }
                    if hasUSD {
                        if showJpy {
                            Text(verbatim: "+").font(.system(size: 22, weight: .medium)).foregroundStyle(.secondary)
                        }
                        Text(Fmt.usd(usdValue))
                            .font(.system(size: showJpy ? 26 : 32, weight: .semibold))
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)

                // 盈亏、今日涨跌也分币种
                HStack(spacing: 8) {
                    if showJpy {
                        Text(Fmt.signedYen(jpyProfit) + "（" + Fmt.pct(jpyProfitPct) + "）")
                            .font(.callout.weight(.medium)).foregroundStyle(StockColor.of(jpyProfit))
                    }
                    if hasUSD {
                        Text(Fmt.signedUSD(usdProfit) + "（" + Fmt.pct(usdProfitPct) + "）")
                            .font(.callout.weight(.medium)).foregroundStyle(StockColor.of(usdProfit))
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)

                HStack(spacing: 8) {
                    if showJpy {
                        Text("今日 \(jpyTodayKnown ? Fmt.signedYen(jpyToday) : "—")")
                            .font(.callout).foregroundStyle(jpyTodayKnown ? StockColor.of(jpyToday) : .secondary)
                    }
                    if hasUSD {
                        let usdText = usdTodayKnown ? Fmt.signedUSD(usdToday) : "—"
                        Text(showJpy ? usdText : "今日 \(usdText)")
                            .font(.callout).foregroundStyle(usdTodayKnown ? StockColor.of(usdToday) : .secondary)
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)

                Text(verbatim: L("持仓 %lld 只 · 成本 %@%@", active.count, costNativeText, hasUSD && showJpy ? " + " + Fmt.usd(usdCost) : ""))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                if hasUSD {
                    Text("美股按 1 美元 = \(usdRateText) 円 折合 \(Fmt.jpy(usdValueInJPY))" + usdRateSource)
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.7)
                    // 円 + 美元折合 = 曲线「总资产」用的那个数，写出来才不会觉得两边对不上
                    Text(verbatim: L("合计 %@", Fmt.jpy(jpyValue + usdValueInJPY)))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.7)
                }
            }

            Divider()

            // 两列对齐：亏损合计和下次入金在同一列
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "收益合计",
                             value: showJpy ? Fmt.signedYen(jpyGain) : Fmt.signedUSD(usdGain),
                             sub: gainSub)
                    StatCell(title: "亏损合计",
                             value: showJpy ? Fmt.signedYen(jpyLoss) : Fmt.signedUSD(usdLoss),
                             sub: lossSub)
                }
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "今年配当", value: Fmt.jpy(thisYearDividend), sub: L("税前"))
                    StatCell(title: "下次入金",
                             value: nextDividend.map { Fmt.monthDay(DividendPlan.payDate($0, all: dividends)) } ?? "—",
                             sub: nextDividend.map { nextSub($0) } ?? L("还没有记录"))
                }
            }
            .font(.callout)
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    /// 有没有日元部分的持仓（全是美股时日元那些行就省掉）
    private var showJpy: Bool { !(hasUSD && jpyStocks.isEmpty) }
    /// 「成本」后面那个数：纯美股是美元
    private var costNativeText: String { showJpy ? Fmt.jpy(jpyCost) : Fmt.usd(usdCost) }
    private var jpyProfitPct: Double { jpyCost > 0 ? jpyProfit / jpyCost : 0 }
    private var usdProfitPct: Double { usdCost > 0 ? usdProfit / usdCost : 0 }
    /// 「（12月7日自动更新）」/「（还没联网，用上次的数）」这类说明
    private var usdRateSource: String {
        guard liveUSDJPY > 0 else { return "" }
        let d = Date(timeIntervalSince1970: liveUSDJPYDate)
        return L("（%@ 自动更新）", d.formatted(.dateTime.month().day()))
    }

    /// 美股折算用的汇率（有几种就用加权平均显示一个）
    private var usdRateText: String {
        if liveUSDJPY > 0 { return liveUSDJPY.formatted(.number.precision(.fractionLength(2))) }
        let rated = usdStocks.filter { $0.fxRate > 0 }
        guard !rated.isEmpty else { return "160" }
        let totalWeight = rated.reduce(0.0) { $0 + $1.marketValueJPY }
        guard totalWeight > 0 else { return rated[0].fxRate.formatted(.number.precision(.fractionLength(2))) }
        let avg = rated.reduce(0.0) { $0 + $1.fxRate * $1.marketValueJPY } / totalWeight
        return avg.formatted(.number.precision(.fractionLength(2)))
    }
    private var gainSub: String {
        let n = active.filter { $0.profitJPY > 0 }.count
        guard hasUSD, usdGain > 0, showJpy else { return L("%lld 只在赚", n) }
        return L("%lld 只在赚 · 美股 %@", n, Fmt.signedUSD(usdGain))
    }
    private var lossSub: String {
        let n = active.filter { $0.profitJPY < 0 }.count
        guard hasUSD, usdLoss < 0, showJpy else { return L("%lld 只在亏", n) }
        return L("%lld 只在亏 · 美股 %@", n, Fmt.signedUSD(usdLoss))
    }

    // MARK: 曲线

    struct Point: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    /// 当前时间段内的快照（按天）
    private var rangeSnapshots: [StockSnapshot] {
        let all = snapshots.sorted { $0.date < $1.date }
        if let days = range.days, let start = Calendar.current.date(byAdding: .day, value: -days, to: Date()) {
            return all.filter { $0.date >= start }
        }
        return all
    }

    /// 曲线要至少这么多天才有意义（只有一个点连不成线）
    private static let minChartDays = 2

    /// 有效天数：不同日期数
    private var chartDays: Int {
        Set(rangeSnapshots.map { StockSnapshot.dayKey($0.date) }).count
    }
    private var hasEnoughData: Bool { chartDays >= Self.minChartDays }

    /// 现在这批持仓的四个数（和顶部「持仓合计」完全同一套算法）
    private var liveValue: Double { active.reduce(0) { $0 + $1.marketValueJPY } }
    private var liveProfit: Double { active.reduce(0) { $0 + $1.profitJPY } }
    private var liveToday: Double { active.reduce(0) { $0 + $1.dayChange } }

    private var points: [Point] {
        // 同一天只留一条（万一有重复快照，曲线会出现竖直的跳）
        var byDay: [String: StockSnapshot] = [:]
        for s in rangeSnapshots {
            let k = StockSnapshot.dayKey(s.date)
            if let old = byDay[k], old.updatedAt > s.updatedAt { continue }
            byDay[k] = s
        }
        var out = byDay.keys.sorted().compactMap { k -> Point? in
            guard let s = byDay[k] else { return nil }
            let day = Calendar.current.startOfDay(for: s.date)
            switch metric {
            case .value: return Point(date: day, value: s.totalValueJPY)
            case .profit: return Point(date: day, value: s.pnl)
            case .today: return Point(date: day, value: s.dayChangeJPY)
            }
        }
        // 最后一天就是「现在」：一律用现在的持仓重算，保证曲线末点（和「这段时间」）
        // 跟顶部「持仓合计」是同一个数（旧快照里有重复行也不影响显示）
        if let last = out.last {
            let v: Double
            switch metric {
            case .value: v = liveValue
            case .profit: v = liveProfit
            case .today: v = liveToday
            }
            out[out.count - 1] = Point(date: last.date, value: v)
        }
        return out
    }

    /// 这段时间里的入金 / 出金
    private var flows: [CashFlow] {
        guard let first = rangeSnapshots.first?.date, let last = rangeSnapshots.last?.date else { return [] }
        // 第一天当起点，只算之后发生的
        return cashFlows.filter { $0.date > first && $0.date <= last }
    }
    private var deposits: Double { flows.filter { $0.amountJPY > 0 }.reduce(0) { $0 + $1.amountJPY } }
    private var withdrawals: Double { flows.filter { $0.amountJPY < 0 }.reduce(0) { $0 + $1.amountJPY } }
    /// 扣掉自己加的钱之后的真实涨跌（只看「总资产」有意义）
    private var marketGain: Double {
        guard let first = rangeSnapshots.first else { return 0 }
        // 末点用现在的持仓（和顶部「持仓合计」一致），不用快照里可能过期/重复的数
        return (liveValue - first.totalValueJPY) - deposits - withdrawals
    }

    /// 三个 tab 各自算的是什么
    private var metricHint: String {
        switch metric {
        case .value:
            return hasUSD ? L("现在这些持仓值多少钱，美股按上面的汇率折成円后加进来；末点就是上面「持仓合计」的合计")
                           : L("现在这些持仓值多少钱；末点就是上面「持仓合计」")
        case .profit:
            return L("这些持仓现在赚了多少（现在市值 − 成本），卖掉的、取回的钱都不算在里面")
        case .today:
            return L("今天各只涨跌加起来，用券商给的「前日比」")
        }
    }

    private var chartCard: some View {
        let data = points
        return VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $metric) {
                ForEach(Metric.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // 这三个数各自怎么来的（用户问过好几次，写在界面上省得猜）
            Text(metricHint).font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !hasEnoughData {
                // 数据不足就不画：两个点只是一条直线，横轴也标不开
                Text("无数据")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 26)
            } else {
                chart(data)
            }

            // 入金 / 出金从涨跌里拆出来，避免「追加的钱」被当成赚了
            if metric == .value, hasEnoughData {
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "其中涨跌", value: Fmt.signedYen(marketGain), sub: L("股价变动"))
                    StatCell(title: "入金", value: deposits > 0 ? "+" + Fmt.jpy(deposits) : "—",
                             sub: L("%lld 笔", flows.filter { $0.amountJPY > 0 }.count))
                    StatCell(title: "出金", value: withdrawals < 0 ? "−" + Fmt.jpy(abs(withdrawals)) : "—",
                             sub: L("%lld 笔", flows.filter { $0.amountJPY < 0 }.count))
                }
                .font(.callout)
            }

            // 时间段一行，入金/出金单独一行（小屏并排会把文字挤碎）
            HStack(spacing: 4) {
                ForEach(Range.allCases) { r in
                    Button {
                        range = r
                    } label: {
                        Text(r.title).font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(range == r ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                            .foregroundStyle(range == r ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            Button { showCashFlow = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plusminus.circle")
                    Text("入金 / 出金").lineLimit(1)
                    Spacer(minLength: 0)
                    Text("记录追加或取出的钱").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.caption)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    @State private var selectedDate: Date?

    @ViewBuilder private func chart(_ data: [Point]) -> some View {
        let lo = data.map(\.value).min() ?? 0, hi = data.map(\.value).max() ?? 1
        // 当日涨跌这种有正有负的，把 0 也算进去，不然看不出涨跌分界
        let base = metric == .today ? min(lo, 0) : lo
        let pad = max((hi - base) * 0.18, max(abs(hi) * 0.01, 1))
        let floor = base - pad
        let shown = selectedDate.flatMap { d in data.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) } } ?? data[data.count - 1]
        let diff = data[data.count - 1].value - data[0].value
        // 这几天有没有入金出金，有就在图上打个点
        let flowDates = flows.map(\.date)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Fmt.jpy(shown.value)).font(.title3.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(Fmt.monthDay(shown.date)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(L("这段时间 %@", Fmt.signedYen(diff)))
                    .font(.caption).foregroundStyle(StockColor.of(diff))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }

            Chart {
                ForEach(data) { p in
                    // 面积填充只到坐标轴底线，不再一路拉到最底下糊成一块
                    AreaMark(x: .value("日期", p.date),
                             yStart: .value("底", floor),
                             yEnd: .value("金额", p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0.0)],
                                           startPoint: .top, endPoint: .bottom)
                        )
                }
                ForEach(data) { p in
                    LineMark(x: .value("日期", p.date), y: .value("金额", p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                // 入金 / 出金那几天标一个点
                ForEach(flows) { f in
                    if let p = data.min(by: { abs($0.date.timeIntervalSince(f.date)) < abs($1.date.timeIntervalSince(f.date)) }) {
                        PointMark(x: .value("日期", p.date), y: .value("金额", p.value))
                            .symbolSize(60)
                            .foregroundStyle(f.isDeposit ? Color.blue : Color.orange)
                            .annotation(position: .top, spacing: 2) {
                                Text(verbatim: (f.isDeposit ? "+" : "−") + short(abs(f.amountJPY)))
                                    .font(.system(size: 9))
                                    .foregroundStyle(f.isDeposit ? Color.blue : Color.orange)
                            }
                    }
                }
                if let d = selectedDate {
                    RuleMark(x: .value("日期", d)).foregroundStyle(.secondary.opacity(0.35))
                }
            }
            .chartYScale(domain: floor...(hi + pad))
            .chartXSelection(value: $selectedDate)
            .chartXAxis {
                // 刻度用真实的那几天（自动排会重复显示同一天）
                AxisMarks(values: axisDates(data)) { v in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
                    AxisValueLabel {
                        if let d = v.as(Date.self) { Text(Fmt.monthDay(d)).font(.caption2) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing) { v in
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(short(d)).font(.caption2) }
                    }
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                }
            }
            .frame(height: 170)

            if !flowDates.isEmpty {
                Text("蓝点 = 入金，橙点 = 出金。往上加钱不算涨，涨跌看上面「其中涨跌」。")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    /// 横轴刻度：从实际有数据的日期里均匀挑最多 4 个，首尾一定有，且不重复
    private func axisDates(_ data: [Point]) -> [Date] {
        let days = data.map(\.date)
        guard days.count > 1 else { return days }
        let want = min(4, days.count)
        var picked: [Date] = []
        for i in 0..<want {
            let idx = Int((Double(i) * Double(days.count - 1) / Double(want - 1)).rounded())
            let d = days[min(max(idx, 0), days.count - 1)]
            if !picked.contains(where: { StockSnapshot.dayKey($0) == StockSnapshot.dayKey(d) }) {
                picked.append(d)
            }
        }
        return picked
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
                // 单纯的项目名，不是链接也不是数字（配当金清单从下面的配当金卡片进）
                Text("持仓市值").font(.callout)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)

            ForEach(Array(list.enumerated()), id: \.element.uid) { i, s in
                NavigationLink { StockDetailView(stock: s) } label: { stockRow(s) }
                    .buttonStyle(.plain)
                    // 认错的重复记录（比如截图把基金名字截断了）可以自己删掉
                    #if os(iOS)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { remove(s) } label: { Label("删除", systemImage: "trash") }
                    }
                    #else
                    .contextMenu {
                        Button(role: .destructive) { remove(s) } label: { Label("删除这只", systemImage: "trash") }
                    }
                    #endif
                if i < list.count - 1 { Divider().padding(.leading, 16) }
            }
        }
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
    }

    /// 删掉一只持仓（删除记录会跟着局域网同步过去，另一台机器也会消失）
    private func remove(_ s: Stock) {
        context.delete(s)
        try? context.save()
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
                    // 基金没有代码，只显示口数（以前这里会变成「22 口 22 口」重复一遍）
                    if !s.code.isEmpty {
                        Text(s.code).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(Fmt.shares(s.shares, market: s.market)).font(.caption).foregroundStyle(.secondary)
                    Text(priceText(s)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                // 美股直接显示美元，日股用日元
                Text(Fmt.native(s.marketValueNative, s.currency)).font(.callout).monospacedDigit()
                Text(Fmt.signedNative(s.profitNative, s.currency) + " " + Fmt.pct(s.profitPct))
                    .font(.caption).foregroundStyle(StockColor.of(s.profitNative)).monospacedDigit()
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
                        // 美股直接显示美元，日股用日元
                        Text(Fmt.native(stock.marketValueNative, stock.currency))
                            .font(.system(size: 30, weight: .semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                        Spacer()
                        Text(Fmt.signedNative(stock.profitNative, stock.currency) + "（" + Fmt.pct(stock.profitPct) + "）")
                            .font(.callout.weight(.medium)).foregroundStyle(StockColor.of(stock.profitNative))
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    HStack(spacing: 10) {
                        Text("今日 \(stock.dayChangeKnown ? Fmt.signedNative(stock.dayChangeNative, stock.currency) : "—")")
                            .foregroundStyle(stock.dayChangeKnown ? StockColor.of(stock.dayChangeNative) : .secondary)
                        if stock.dayChangeKnown { Text(Fmt.pct(stock.dayChangePct)) }
                    }
                    .font(.caption).monospacedDigit()
                }
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "持有", value: Fmt.shares(stock.shares, market: stock.market), sub: stock.code.isEmpty ? nil : stock.code)
                    StatCell(title: "平均成本", value: costText)
                    StatCell(title: "现价", value: priceText)
                }
                LabeledContent("市值 / 成本") {
                    Text(verbatim: "\(Fmt.native(stock.marketValueNative, stock.currency)) / \(Fmt.native(stock.costNative, stock.currency))")
                        .monospacedDigit()
                }
                if stock.currency == "USD" {
                    LabeledContent("汇率") { Text(String(format: "1 USD = %.2f 円", stock.fx)) }
                    LabeledContent("折合日元 / 成本") {
                        Text(verbatim: "\(Fmt.jpy(stock.marketValueJPY)) / \(Fmt.jpy(stock.costJPY))").monospacedDigit()
                    }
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

    // 打开时的原值，点「关闭」就还原（不保存直接退出）
    @State private var original: Snapshot?

    struct Snapshot {
        var name, code, market, currency: String
        var shares, avgCost, price, fxRate, valueJPY, pnlJPY: Double
        var isClosed: Bool
    }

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
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { restore(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if original == nil {
                    original = Snapshot(name: stock.name, code: stock.code, market: stock.market,
                                        currency: stock.currency, shares: stock.shares, avgCost: stock.avgCost,
                                        price: stock.price, fxRate: stock.fxRate, valueJPY: stock.valueJPY,
                                        pnlJPY: stock.pnlJPY, isClosed: stock.isClosed)
                }
            }
        }
    }

    /// 点「关闭」：把改过的值都还原，等于没动过
    private func restore() {
        guard let o = original else { return }
        stock.name = o.name; stock.code = o.code; stock.market = o.market; stock.currency = o.currency
        stock.shares = o.shares; stock.avgCost = o.avgCost; stock.price = o.price; stock.fxRate = o.fxRate
        stock.valueJPY = o.valueJPY; stock.pnlJPY = o.pnlJPY; stock.isClosed = o.isClosed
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
                HStack(alignment: .top, spacing: 10) {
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

// MARK: - 入金 / 出金

/// 记录往证券账户追加的钱（入金）或取出来的钱（出金）。
/// 统计曲线的「涨跌」要减掉这些，才不会把追加的钱当成赚了。
struct CashFlowEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \CashFlow.date, order: .reverse) private var flows: [CashFlow]

    @State private var kind = 0              // 0 入金，1 出金
    @State private var amount: Double = 0
    @State private var date = Date()
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $kind) {
                        Text("入金（加钱）").tag(0)
                        Text("出金（取钱）").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    AmountField(title: "金额（円）", value: $amount)
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    TextField("备注", text: $note, prompt: Text("例如：追加入金买东京瓦斯"))
                } footer: {
                    Text("往证券账户转钱、或者从中取钱的时候记一笔。不加这些，「总资产」曲线会把追加的钱算成赚的。")
                }

                Section {
                    Button {
                        save()
                    } label: {
                        Label(kind == 0 ? "记一笔入金" : "记一笔出金", systemImage: kind == 0 ? "arrow.down.circle" : "arrow.up.circle")
                    }
                    .disabled(amount <= 0)
                }

                Section {
                    if flows.isEmpty {
                        Text("还没有入金 / 出金记录").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(flows) { f in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Fmt.fullDay(f.date)).font(.callout)
                                if !f.note.isEmpty {
                                    Text(f.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Text((f.isDeposit ? "+" : "−") + Fmt.jpy(abs(f.amountJPY)))
                                .font(.callout).monospacedDigit()
                                .foregroundStyle(f.isDeposit ? Color.blue : Color.orange)
                        }
                        .swipeActions {
                            Button(role: .destructive) { context.delete(f) } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                } header: {
                    Text("记录")
                }
            }
            .sheetForm()
            .navigationTitle("入金 / 出金")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func save() {
        guard amount > 0 else { return }
        let f = CashFlow(date: Calendar.current.startOfDay(for: date),
                         amountJPY: kind == 0 ? amount : -amount,
                         note: note)
        context.insert(f)
        try? context.save()
        amount = 0
        note = ""
    }
}
