import SwiftUI
import SwiftData
import Charts

// MARK: - 汇总工具

/// 一组记账记录的合计。随手记早年记人民币、后来记日元，所以按币种分开统计，
/// 以笔数多的币种作为"主币种"显示，另一种用小字补充。
struct LedgerTotals {
    var expense: [String: Double] = [:]
    var income: [String: Double] = [:]
    var count = 0
    var countByCurrency: [String: Int] = [:]

    init<S: Sequence>(_ entries: S) where S.Element == LedgerEntry {
        for e in entries {
            count += 1
            countByCurrency[e.currency, default: 0] += 1
            if e.isExpense { expense[e.currency, default: 0] += e.amount }
            else { income[e.currency, default: 0] += e.amount }
        }
    }

    var main: String { (countByCurrency["CNY"] ?? 0) > (countByCurrency["JPY"] ?? 0) ? "CNY" : "JPY" }
    var other: String { main == "JPY" ? "CNY" : "JPY" }
    var mainExpense: Double { expense[main] ?? 0 }
    var otherExpense: Double { expense[other] ?? 0 }
    var mainIncome: Double { income[main] ?? 0 }

    func expenseText() -> String { Fmt.money(mainExpense, main) }
    func otherExpenseNote() -> String? { otherExpense > 0 ? L("另 %@", Fmt.money(otherExpense, other)) : nil }
}

// MARK: - 记账首页：默认显示当月明细，右上角「统计」进入走势图

struct LedgerView: View {
    @State private var debugLoans = false
    @State private var debugTrend = false
    var body: some View {
        NavigationStack {
            LedgerMonthScreen(month: Stats.monthStart(Date()), isHome: true)
                .navigationDestination(isPresented: $debugLoans) { LoanHomeView() }
                .navigationDestination(isPresented: $debugTrend) { LedgerTrendView() }
        }
        #if DEBUG
        // 仅调试版：-demoLoans YES 启动后直接打开「借款与还款」（配合 -demoLoan 打开某笔详情，截图检查用）
        .onAppear {
            if UserDefaults.standard.bool(forKey: "demoLoans") { debugLoans = true }
            if UserDefaults.standard.bool(forKey: "demoTrend") { debugTrend = true }
        }
        #endif
    }
}

/// 某个月的明细画面（首页和从走势图点进来的都用它）
struct LedgerMonthScreen: View {
    @State var month: Date
    let isHome: Bool

    @State private var adding = false
    @State private var editing: LedgerEntry?
    @State private var search = ""
    @State private var showPicker = false

    var body: some View {
        Group {
            if !search.isEmpty {
                LedgerSearchList(search: search, editing: $editing)
            } else {
                LedgerMonthPage(month: month, editing: $editing)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if search.isEmpty {
                HStack(spacing: 12) {
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    Button { showPicker = true } label: {
                        HStack(spacing: 2) {
                            Text(Fmt.month(month)).font(.headline).monospacedDigit()
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(month >= Stats.monthStart(Date()))
                    Spacer()
                    if !Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month) {
                        Button("回到本月") { month = Stats.monthStart(Date()) }.font(.callout)
                    }
                }
                .buttonStyle(.borderless)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.appBackground)
            }
        }
        .searchable(text: $search, prompt: "搜索全部记录的备注、分类")
        .navigationTitle(isHome ? "记账" : "每天明细")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if isHome {
                ToolbarItem {
                    NavigationLink { LoanHomeView() } label: { Label("还款", systemImage: "creditcard") }
                }
                ToolbarItem {
                    NavigationLink { StockHomeView() } label: { Label("股票", systemImage: "chart.line.uptrend.xyaxis") }
                }
                ToolbarItem {
                    NavigationLink { LedgerTrendView() } label: { Label("统计", systemImage: "chart.bar.xaxis") }
                }
            }
            ToolbarItem { Button { adding = true } label: { Label("记一笔", systemImage: "plus") } }
        }
        .sheet(isPresented: $adding) { LedgerEditView(entry: nil) }
        .sheet(item: $editing) { LedgerEditView(entry: $0) }
        .sheet(isPresented: $showPicker) { MonthPickerSheet(selection: $month) }
    }

    private func step(_ n: Int) {
        month = Calendar.current.date(byAdding: .month, value: n, to: month) ?? month
    }
}

// MARK: - 按月：统计 + 每日柱状图 + 每天明细

private struct LedgerMonthPage: View {
    @Environment(\.modelContext) private var context
    @Query private var entries: [LedgerEntry]
    @Binding var editing: LedgerEntry?
    let month: Date
    @State private var pendingDelete: LedgerEntry?

    init(month: Date, editing: Binding<LedgerEntry?>) {
        self.month = month
        _editing = editing
        let end = Calendar.current.date(byAdding: .month, value: 1, to: month)!
        _entries = Query(filter: #Predicate<LedgerEntry> { $0.date >= month && $0.date < end },
                         sort: \LedgerEntry.date, order: .reverse)
    }

    var body: some View {
        let cal = Calendar.current
        let t = LedgerTotals(entries)
        let daysInMonth = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let isCurrent = cal.isDate(month, equalTo: Date(), toGranularity: .month)
        let daysElapsed = isCurrent ? cal.component(.day, from: Date()) : daysInMonth
        let byDay = Dictionary(grouping: entries) { cal.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }
        let daily: [(Int, Double)] = byDay.map { day, items in
            (cal.component(.day, from: day), items.filter { $0.isExpense && $0.currency == t.main }.reduce(0) { $0 + $1.amount })
        }
        let maxDay = daily.max { $0.1 < $1.1 }

        AppList {
            Section {
                HStack(alignment: .top) {
                    StatCell(title: "支出", value: t.expenseText(), sub: t.otherExpenseNote())
                    StatCell(title: "收入", value: Fmt.money(t.mainIncome, t.main))
                    StatCell(title: "笔数", value: "\(t.count)")
                }
                HStack(alignment: .top) {
                    StatCell(title: "日均支出", value: Fmt.money(t.mainExpense / Double(max(1, daysElapsed)), t.main))
                    if let m = maxDay, m.1 > 0 {
                        StatCell(title: "花得最多的一天", value: (cal.date(bySetting: .day, value: m.0, of: month) ?? month).formatted(Date.FormatStyle(locale: L10n.locale).month().day()), sub: Fmt.money(m.1, t.main))
                    }
                }
                if !daily.isEmpty {
                    Chart(daily, id: \.0) { d in
                        BarMark(x: .value("日", d.0), y: .value("支出", d.1))
                            .foregroundStyle(d.0 == maxDay?.0 ? Color.orange : Color.accentColor)
                    }
                    .chartXScale(domain: 0.5...(Double(daysInMonth) + 0.5))
                    .chartXAxis {
                        AxisMarks(values: [1, 5, 10, 15, 20, 25]) { v in
                            AxisValueLabel { if let d = v.as(Int.self) { Text("\(d)日") } }
                        }
                    }
                    .chartYAxis {
                        AxisMarks { v in
                            AxisGridLine()
                            AxisValueLabel { if let d = v.as(Double.self) { Text(AmountChart.short(d)) } }
                        }
                    }
                    .frame(height: 150)
                    .padding(.vertical, 4)
                }
            } header: {
                Text("\(Fmt.month(month)) 合计")
            }

            if t.mainExpense > 0 {
                CategoryPieSection(title: "分类占比",
                                   entries: entries.filter { $0.isExpense && $0.currency == t.main },
                                   currency: t.main)
            }

            if entries.isEmpty {
                Section { Text("这个月没有记录").foregroundStyle(.secondary) }
            }

            ForEach(byDay, id: \.key) { day, items in
                Section {
                    ForEach(items) { e in
                        LedgerRowButton(e: e, editing: $editing, pendingDelete: $pendingDelete)
                    }
                } header: {
                    HStack {
                        Text(Fmt.day(day))
                        Spacer()
                        let dt = LedgerTotals(items)
                        Text("支出 \(dt.expenseText())").monospacedDigit()
                    }
                }
            }
        }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let e = pendingDelete { context.delete(e) }
        }
    }
}

// MARK: - 走势图：按月（可左右拖动、缩放）/ 按年

struct LedgerTrendView: View {
    @Query(sort: \LedgerEntry.date) private var all: [LedgerEntry]
    @State private var mode = 0                 // 0 按月，1 按年
    @State private var currency = "JPY"
    @State private var visibleMonths: Double = 12
    @State private var pinchBase: Double?
    @State private var startIndex = 0           // 图表最左边是第几个月（从第一笔记录的月份数起）
    @State private var dragBase: Int?
    @State private var openMonth: Date?
    @State private var openYear: YearRef?
    @State private var hoverDate: Date?         // Mac 鼠标悬停的月份/年份
    @State private var pieYear = -1             // 分类占比看哪一年：0 = 全部年份，-1 = 还没选（打开时选最近一年）

    private struct Point: Identifiable {
        var id: Date { date }
        let date: Date
        let total: Double
        let count: Int
    }

    var body: some View {
        let cal = Calendar.current
        let expenses = all.filter { $0.isExpense && $0.currency == currency }
        let monthly = Self.monthly(expenses)
        let yearly = Self.yearly(expenses)
        // 按月时只统计图上正在显示的那一段（拖滑块、换「半年/1年/3年」都会跟着变）；按年时是全部年份
        let win = self.window(monthly)
        let points = mode == 0 ? win.items : yearly
        let nonZero = points.filter { $0.count > 0 }
        let maxP = points.max { $0.total < $1.total }
        let avgTitle: LocalizedStringKey = mode == 0 ? "月平均" : "年平均"
        let maxTitle: LocalizedStringKey = mode == 0 ? "花得最多的月" : "花得最多的年"

        AppList {
            Section {
                Picker("周期", selection: $mode) {
                    Text("按月").tag(0)
                    Text("按年").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Picker("币种", selection: $currency) {
                    Text("日元").tag("JPY")
                    Text("人民币").tag("CNY")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } footer: {
                Text("2019 年来日本前记的是人民币，之后是日元，两种金额差太多放不进同一张图，所以分开看。")
            }

            Section {
                HStack(alignment: .top) {
                    StatCell(title: avgTitle,
                             value: Fmt.money(nonZero.isEmpty ? 0 : nonZero.reduce(0) { $0 + $1.total } / Double(nonZero.count), currency),
                             sub: mode == 0 ? L("%lld 个月有支出", nonZero.count) : L("%lld 年有支出", nonZero.count))
                    if let m = maxP, m.total > 0 {
                        StatCell(title: maxTitle,
                                 value: mode == 0 ? Fmt.month(m.date) : Fmt.year(cal.component(.year, from: m.date)),
                                 sub: Fmt.money(m.total, currency))
                    }
                }
                if points.isEmpty {
                    Text("没有\(currency == "JPY" ? "日元" : "人民币")支出记录").foregroundStyle(.secondary)
                } else if mode == 0 {
                    monthChart(monthly)
                } else {
                    yearChart(points)
                }
            } header: {
                Text(mode == 0 ? "每月支出" : "每年支出")
            }

            if mode == 1 && !expenses.isEmpty {
                let years = yearly.filter { $0.count > 0 }.map { cal.component(.year, from: $0.date) }.reversed()
                Section {
                    Picker("年份", selection: $pieYear) {
                        Text("全部年份").tag(0)
                        ForEach(Array(years), id: \.self) { y in Text(Fmt.year(y)).tag(y) }
                    }
                }
                CategoryPieSection(title: pieYear == 0 ? "分类占比（全部年份）" : "\(Fmt.year(pieYear)) 分类占比",
                                   entries: pieYear == 0 ? expenses : expenses.filter { cal.component(.year, from: $0.date) == pieYear },
                                   currency: currency)
            }

            Section(mode == 0 ? "每月明细（点开看每天）" : "每年明细（点开看这一年的每月）") {
                // 按月时只列图上这一段（跟着滑块和「半年/1年/3年」变），按年时列全部年份
                ForEach(points.filter { $0.count > 0 }.reversed()) { p in
                    Button {
                        if mode == 0 { openMonth = p.date } else { openYear = YearRef(year: cal.component(.year, from: p.date)) }
                    } label: {
                        HStack {
                            Text(mode == 0 ? Fmt.month(p.date) : Fmt.year(cal.component(.year, from: p.date)))
                            Text("\(p.count) 笔").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.money(p.total, currency)).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("支出统计")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $openMonth) { m in
            LedgerMonthScreen(month: m, isHome: false)
        }
        .navigationDestination(item: $openYear) { y in
            LedgerYearScreen(year: y.year, currency: currency)
        }
        #if DEBUG
        // 仅调试版：-demoYearMode YES 直接看「按年」；-demoYear 2024 直接打开那一年的明细（截图检查用）
        .onAppear {
            if UserDefaults.standard.bool(forKey: "demoYearMode") { mode = 1 }
            if let s = UserDefaults.standard.string(forKey: "demoYear"), let y = Int(s), y > 2000 {
                mode = 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { openYear = YearRef(year: y) }
            }
        }
        #endif
        .onAppear {
            scrollToEnd(monthly)
            if pieYear == -1, let last = yearly.last(where: { $0.count > 0 }) { pieYear = cal.component(.year, from: last.date) }
        }
        .onChange(of: currency) { _, _ in
            scrollToEnd(Self.monthly(all.filter { $0.isExpense && $0.currency == currency }))
            if let last = Self.yearly(all.filter { $0.isExpense && $0.currency == currency }).last(where: { $0.count > 0 }) {
                pieYear = Calendar.current.component(.year, from: last.date)
            }
        }
    }

    // MARK: 正在显示的时间段

    private struct Window {
        var items: [Point] = []
        var start = 0
        var vis = 0
        var maxStart = 0
        var rangeText = ""
    }

    /// 图上正在显示的那几个月（和 monthChart 用的是同一套边界，保证数字和柱子对得上）
    private func window(_ points: [Point]) -> Window {
        guard !points.isEmpty else { return Window() }
        let n = points.count
        let vis = max(1, min(Int(visibleMonths.rounded()), n))
        let maxStart = max(0, n - vis)
        let start = min(max(startIndex, 0), maxStart)
        let items = Array(points[start..<min(n, start + vis)])
        let text = "\(Fmt.month(items[0].date)) – \(Fmt.month(items[items.count - 1].date))"
        return Window(items: items, start: start, vis: vis, maxStart: maxStart, rangeText: text)
    }

    // MARK: 按月图表：横向滚动 + 缩放 + 点击跳转
    // iPhone：手指左右滑动（系统自带的图表滚动）
    // Mac：鼠标按住拖动图表；两边都有下方的滑块和翻页按钮

    @ViewBuilder private func monthChart(_ points: [Point]) -> some View {
        let n = points.count
        let vis = max(1, min(Int(visibleMonths.rounded()), n))
        let maxStart = max(0, n - vis)
        let start = min(max(startIndex, 0), maxStart)
        let maxDate = points.max { $0.total < $1.total }?.date
        let yMax = (points.map(\.total).max() ?? 1) * 1.08

        VStack(alignment: .leading, spacing: 8) {
            // 这一行平时显示正在看的月份范围，按住/悬停柱子时换成那个月的金额。
            // 提示框固定在图表上方，不会像原来那样画在柱子上、被图表边缘切掉
            Group {
                if let p = points.first(where: { $0.date == hoverDate }) {
                    ChartTip(title: Fmt.month(p.date), amount: Fmt.money(p.total, currency), count: p.count)
                } else {
                    Text("\(Fmt.month(points[start].date)) – \(Fmt.month(points[min(n - 1, start + vis - 1)].date))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .frame(height: 18, alignment: .leading)

            #if os(macOS)
            let window = Array(points[start..<min(n, start + vis)])
            let domainEnd = Calendar.current.date(byAdding: .month, value: 1, to: window.last!.date)!
            Chart(window) { p in
                BarMark(x: .value("月份", p.date, unit: .month), y: .value("支出", p.total))
                    .foregroundStyle(barColor(p.date, max: maxDate))
            }
            .chartXScale(domain: window.first!.date...domainEnd)
            .chartYScale(domain: 0...yMax)
            .modifier(MonthAxes(labelStride: labelStride))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                if dragBase == nil, let d: Date = proxy.value(atX: loc.x - origin.x) {
                                    let m = Stats.monthStart(d)
                                    hoverDate = window.contains { $0.date == m } ? m : nil
                                }
                            case .ended:
                                hoverDate = nil
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    if dragBase == nil { dragBase = start }
                                    if abs(g.translation.width) >= 4 { hoverDate = nil }
                                    let px = max(proxy.plotSize.width / CGFloat(vis), 1)
                                    let delta = Int((-g.translation.width / px).rounded())
                                    startIndex = min(max((dragBase ?? start) + delta, 0), maxStart)
                                }
                                .onEnded { g in
                                    if abs(g.translation.width) < 4 && abs(g.translation.height) < 4,
                                       let d: Date = proxy.value(atX: g.location.x - origin.x) {
                                        openMonth = Stats.monthStart(d)
                                    }
                                    dragBase = nil
                                }
                        )
                }
            }
            .frame(height: 280)
            #else
            Chart(points) { p in
                BarMark(x: .value("月份", p.date, unit: .month), y: .value("支出", p.total))
                    .foregroundStyle(barColor(p.date, max: maxDate))
            }
            .chartScrollableAxes(.horizontal)
            .chartXVisibleDomain(length: Double(vis) * 30.44 * 86400)
            .chartScrollPosition(x: Binding<Date>(
                get: { points[start].date },
                set: { d in
                    let k = Stats.monthStart(d)
                    if let i = points.firstIndex(where: { $0.date >= k }) { startIndex = min(i, maxStart) }
                }))
            .chartScrollTargetBehavior(.valueAligned(matching: DateComponents(day: 1)))
            .chartYScale(domain: 0...yMax)
            .modifier(MonthAxes(labelStride: labelStride))
            .chartGesture { proxy in
                // 按住 0.3 秒显示金额（按住左右移动可以换月份），松开消失；快速点一下打开那个月
                pressToInspect { loc in
                    let d: Date? = proxy.value(atX: loc.x)
                    return d.map(Stats.monthStart)
                }
                .exclusively(before: SpatialTapGesture().onEnded { v in
                    if let d: Date = proxy.value(atX: v.location.x) { openMonth = Stats.monthStart(d) }
                })
            }
            .sensoryFeedback(.selection, trigger: hoverDate)
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { g in
                        let base = pinchBase ?? visibleMonths
                        pinchBase = base
                        visibleMonths = min(max(base / g.magnification, 3), Double(max(n, 3)))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
            .frame(height: 280)
            #endif

            // 时间轴滑块：鼠标、手指都能拖
            if maxStart > 0 {
                VStack(spacing: 2) {
                    HStack(spacing: 8) {
                        Button { page(-1, vis: vis, maxStart: maxStart) } label: { Image(systemName: "chevron.left") }
                            .disabled(start == 0)
                        Slider(value: Binding(get: { Double(start) },
                                              set: { startIndex = min(max(Int($0.rounded()), 0), maxStart) }),
                               in: 0...Double(maxStart))
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        Button { page(1, vis: vis, maxStart: maxStart) } label: { Image(systemName: "chevron.right") }
                            .disabled(start >= maxStart)
                    }
                    HStack {
                        Text(String(Calendar.current.component(.year, from: points[0].date)))
                        Spacer()
                        Text(String(Calendar.current.component(.year, from: points[n - 1].date)))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 22)
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity)
            }

            HStack {
                Text("显示").font(.caption).foregroundStyle(.secondary)
                ForEach([(6.0, "半年"), (12.0, "1年"), (36.0, "3年"), (Double(n), "全部")], id: \.1) { len, title in
                    Button(LocalizedStringKey(title)) { withAnimation { visibleMonths = max(len, 3); scrollToEnd(points) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(abs(visibleMonths - len) < 0.5 ? .accentColor : .gray)
                }
            }
            #if os(macOS)
            Text("按住鼠标左右拖动图表，或拖下面的滑块看更早的月份；单击柱子看那个月每天的明细")
                .font(.caption).foregroundStyle(.secondary)
            #else
            Text("左右滑动看更早的月份，双指捏合缩放；按住柱子看金额，点一下看那个月每天的明细")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .padding(.vertical, 4)
    }

    private static func yearDate(_ proxy: ChartProxy, x: CGFloat) -> Date? {
        guard let y: String = proxy.value(atX: x), let year = Int(y) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: 1, day: 1))
    }

    /// 长按后显示提示框，按住移动时跟着换柱子，松手消失
    private func pressToInspect(_ resolve: @escaping (CGPoint) -> Date?) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { v in
                if case .second(true, let drag?) = v { hoverDate = resolve(drag.location) }
            }
            .onEnded { _ in hoverDate = nil }
    }

    private func barColor(_ d: Date, max maxDate: Date?) -> Color {
        if d == hoverDate { return Color.accentColor.opacity(0.65) }
        return d == maxDate ? .orange : .accentColor
    }

    private func page(_ dir: Int, vis: Int, maxStart: Int) {
        withAnimation { startIndex = min(max(startIndex + dir * max(vis / 2, 1), 0), maxStart) }
    }

    // MARK: 按年图表：点击进入那一年的整年明细

    @ViewBuilder private func yearChart(_ points: [Point]) -> some View {
        let cal = Calendar.current
        let maxDate = points.max { $0.total < $1.total }?.date
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let p = points.first(where: { $0.date == hoverDate }) {
                    ChartTip(title: Fmt.year(cal.component(.year, from: p.date)), amount: Fmt.money(p.total, currency), count: p.count)
                } else {
                    Text("点年份看那一年的每月明细").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 18, alignment: .leading)

            Chart(points) { p in
                BarMark(x: .value("年份", String(cal.component(.year, from: p.date))), y: .value("支出", p.total))
                    .foregroundStyle(barColor(p.date, max: maxDate))
                    .annotation(position: .top, spacing: 2) {
                        Text(AmountChart.short(p.total)).font(.caption2).foregroundStyle(.secondary)
                    }
            }
            // 留出一点顶部空白，柱子上的金额标签才不会被图表边缘切掉
            .chartYScale(domain: 0...(points.map(\.total).max() ?? 1) * 1.18)
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text(AmountChart.short(d)) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc): hoverDate = Self.yearDate(proxy, x: loc.x - origin.x)
                            case .ended: hoverDate = nil
                            }
                        }
                        .gesture(
                            pressToInspect { loc in Self.yearDate(proxy, x: loc.x - origin.x) }
                                .exclusively(before: SpatialTapGesture().onEnded { v in
                                    if let d = Self.yearDate(proxy, x: v.location.x - origin.x) {
                                        hoverDate = nil
                                        openYear = YearRef(year: cal.component(.year, from: d))
                                    }
                                })
                        )
                }
            }
            #if os(iOS)
            .sensoryFeedback(.selection, trigger: hoverDate)
            #endif
            .frame(height: 260)
            #if os(macOS)
            Text("鼠标移到柱子上看金额，单击查看那一年每个月的支出").font(.caption).foregroundStyle(.secondary)
            #else
            Text("按住柱子看金额，点一下查看那一年每个月的支出").font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .padding(.vertical, 4)
    }

    // MARK: 工具

    /// 横轴标签：1 月显示年份，其它显示月份
    static func monthLabel(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return c.month == 1 ? L("%@年", String(format: "%02d", c.year! % 100)) : Fmt.monthOnly(d)
    }

    private var labelStride: Int {
        switch visibleMonths {
        case ..<9: return 1
        case ..<18: return 2
        case ..<40: return 6
        default: return 12
        }
    }

    private func scrollToEnd(_ points: [Point]) {
        startIndex = max(0, points.count - Int(visibleMonths.rounded()))
    }

    /// 从第一笔到本月，每个月一根柱子（没记录的月为 0，保证时间轴连续）
    private static func monthly(_ entries: [LedgerEntry]) -> [Point] {
        guard let first = entries.first?.date else { return [] }
        let cal = Calendar.current
        var sums: [Date: (Double, Int)] = [:]
        for e in entries {
            let k = Stats.monthStart(e.date)
            let v = sums[k] ?? (0, 0)
            sums[k] = (v.0 + e.amount, v.1 + 1)
        }
        let lastKey = sums.keys.max() ?? Stats.monthStart(Date())
        let end = max(lastKey, Stats.monthStart(Date()))
        var out: [Point] = []
        var m = Stats.monthStart(first)
        while m <= end {
            let v = sums[m] ?? (0, 0)
            out.append(Point(date: m, total: v.0, count: v.1))
            m = cal.date(byAdding: .month, value: 1, to: m)!
        }
        return out
    }

    private static func yearly(_ entries: [LedgerEntry]) -> [Point] {
        let cal = Calendar.current
        let g = Dictionary(grouping: entries) { cal.component(.year, from: $0.date) }
        return g.keys.sorted().map { y in
            Point(date: cal.date(from: DateComponents(year: y, month: 1, day: 1))!,
                  total: g[y]!.reduce(0) { $0 + $1.amount }, count: g[y]!.count)
        }
    }
}

/// 图表上方的提示：平时是月份范围，按住/悬停柱子时换成那根的金额。
/// 放在图表外面（不再画在柱子上），宽度不够时自动缩字，不会被边缘切掉。
private struct ChartTip: View {
    let title: String
    let amount: String
    let count: Int
    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(amount).fontWeight(.semibold)
            Text(L("%lld 笔", count)).foregroundStyle(.secondary)
        }
        .font(.caption)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// 按月图表的坐标轴样式
private struct MonthAxes: ViewModifier {
    let labelStride: Int
    func body(content: Content) -> some View {
        content
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: labelStride)) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let d = v.as(Date.self) { Text(LedgerTrendView.monthLabel(d)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text(AmountChart.short(d)) } }
                }
            }
    }
}

// MARK: - 某一年的整年明细（按年统计里点年份进来）

struct YearRef: Identifiable, Hashable {
    let year: Int
    var id: Int { year }
}

struct LedgerYearScreen: View {
    let year: Int
    let currency: String
    @Query(sort: \LedgerEntry.date) private var all: [LedgerEntry]

    var body: some View {
        let cal = Calendar.current
        let items = all.filter { $0.isExpense && $0.currency == currency && cal.component(.year, from: $0.date) == year }
        let byMonth = Dictionary(grouping: items) { cal.component(.month, from: $0.date) }
        let total = items.reduce(0) { $0 + $1.amount }
        let used = byMonth.filter { !$0.value.isEmpty }
        let busiest = used.max { a, b in a.value.reduce(0) { $0 + $1.amount } < b.value.reduce(0) { $0 + $1.amount } }

        AppList {
            Section {
                HStack(alignment: .top) {
                    StatCell(title: "全年支出", value: Fmt.money(total, currency), sub: L("%lld 笔", items.count))
                    StatCell(title: "月平均", value: Fmt.money(used.isEmpty ? 0 : total / Double(used.count), currency),
                             sub: L("%lld 个月有支出", used.count))
                }
                if let b = busiest {
                    StatCell(title: "花得最多的月",
                             value: Fmt.month(cal.date(from: DateComponents(year: year, month: b.key, day: 1))!),
                             sub: Fmt.money(b.value.reduce(0) { $0 + $1.amount }, currency))
                }
            }

            Section("每月明细（点开看每天）") {
                ForEach((1...12).reversed(), id: \.self) { m in
                    let list = byMonth[m] ?? []
                    let t = list.reduce(0) { $0 + $1.amount }
                    NavigationLink {
                        LedgerMonthScreen(month: cal.date(from: DateComponents(year: year, month: m, day: 1))!, isHome: false)
                    } label: {
                        HStack {
                            Text(Fmt.month(cal.date(from: DateComponents(year: year, month: m, day: 1))!))
                            Text(L("%lld 笔", list.count)).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(t > 0 ? Fmt.money(t, currency) : "—").monospacedDigit().foregroundStyle(t > 0 ? .primary : .secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                }
            }
        }
        .navigationTitle(Fmt.year(year))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - 搜索全部记录

private struct LedgerSearchList: View {
    @Environment(\.modelContext) private var context
    @Query private var entries: [LedgerEntry]
    @Binding var editing: LedgerEntry?
    @State private var pendingDelete: LedgerEntry?

    init(search: String, editing: Binding<LedgerEntry?>) {
        _editing = editing
        _entries = Query(filter: #Predicate<LedgerEntry> { $0.memo.localizedStandardContains(search) || $0.category.localizedStandardContains(search) },
                         sort: \LedgerEntry.date, order: .reverse)
    }

    var body: some View {
        let t = LedgerTotals(entries)
        AppPlainList {
            Section {
                HStack(alignment: .top) {
                    StatCell(title: "找到", value: L("%lld 笔", t.count))
                    StatCell(title: "支出合计", value: t.expenseText(), sub: t.otherExpenseNote())
                }
            }
            let byMonth = Dictionary(grouping: entries) { Stats.monthStart($0.date) }.sorted { $0.key > $1.key }
            ForEach(byMonth, id: \.key) { month, items in
                Section(Fmt.month(month)) {
                    ForEach(items) { e in
                        LedgerRowButton(e: e, editing: $editing, pendingDelete: $pendingDelete, showDate: true)
                    }
                }
            }
        }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let e = pendingDelete { context.delete(e) }
        }
    }
}

// MARK: - 月份选择器：选年份，12 个月格子里显示当月支出

struct MonthPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LedgerEntry.date) private var all: [LedgerEntry]
    @Binding var selection: Date
    @State private var year = Calendar.current.component(.year, from: Date())

    var body: some View {
        let cal = Calendar.current
        let now = Date()
        let items = all.filter { cal.component(.year, from: $0.date) == year }
        let byMonth = Dictionary(grouping: items) { cal.component(.month, from: $0.date) }
        let firstYear = all.first.map { cal.component(.year, from: $0.date) } ?? year
        let thisYear = cal.component(.year, from: now)

        NavigationStack {
            VStack(spacing: 16) {
                HStack {
                    Button { year -= 1 } label: { Image(systemName: "chevron.left").padding(8) }
                        .disabled(year <= firstYear)
                    Picker("年份", selection: $year) {
                        ForEach((min(firstYear, thisYear)...thisYear).reversed(), id: \.self) { Text(Fmt.year($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button { year += 1 } label: { Image(systemName: "chevron.right").padding(8) }
                        .disabled(year >= thisYear)
                }
                .font(.title3)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(1...12, id: \.self) { m in
                        let date = cal.date(from: DateComponents(year: year, month: m, day: 1))!
                        let t = LedgerTotals(byMonth[m] ?? [])
                        let selected = cal.isDate(date, equalTo: selection, toGranularity: .month)
                        let future = date > now
                        Button {
                            selection = date
                            dismiss()
                        } label: {
                            VStack(spacing: 4) {
                                Text("\(m) 月").font(.headline)
                                Text(t.count > 0 ? t.expenseText() : "—")
                                    .font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                                    .opacity(0.8)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(future)
                        .opacity(future ? 0.35 : 1)
                    }
                }
                Spacer()
            }
            .padding()
            .navigationTitle("选择月份")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear { year = cal.component(.year, from: selection) }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 420)
            #endif
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 共用的行

private struct LedgerRowButton: View {
    @Environment(\.modelContext) private var context
    let e: LedgerEntry
    @Binding var editing: LedgerEntry?
    @Binding var pendingDelete: LedgerEntry?
    var showDate = false

    var body: some View {
        Button { editing = e } label: {
            if showDate {
                HStack(alignment: .top) {
                    Text(e.date.formatted(Date.FormatStyle(locale: L10n.locale).month().day())).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                    LedgerRow(e: e)
                }
            } else {
                LedgerRow(e: e)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { editing = e } label: { Label("编辑", systemImage: "pencil") }
            Button(role: .destructive) { pendingDelete = e } label: { Label("删除", systemImage: "trash") }
        }
        .swipeActions {
            Button(role: .destructive) { context.delete(e) } label: { Label("删除", systemImage: "trash") }
        }
    }
}
