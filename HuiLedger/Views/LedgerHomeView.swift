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
    func otherExpenseNote() -> String? { otherExpense > 0 ? "另 " + Fmt.money(otherExpense, other) : nil }
}

// MARK: - 记账首页：默认显示当月明细，右上角「统计」进入走势图

struct LedgerView: View {
    var body: some View {
        NavigationStack {
            LedgerMonthScreen(month: Stats.monthStart(Date()), isHome: true)
        }
    }
}

/// 某个月的明细画面（首页和从走势图点进来的都用它）
struct LedgerMonthScreen: View {
    @State var month: Date
    let isHome: Bool

    @State private var adding = false
    @State private var editing: LedgerEntry?
    @State private var search = ""
    @State private var showImport = false
    @State private var showPicker = false

    var body: some View {
        Group {
            if !search.isEmpty {
                LedgerSearchList(search: search, editing: $editing)
            } else {
                LedgerMonthPage(month: month, editing: $editing, showImport: $showImport)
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
                    NavigationLink { LedgerTrendView() } label: { Label("统计", systemImage: "chart.bar.xaxis") }
                }
                ToolbarItem {
                    Menu {
                        Button { showImport = true } label: { Label("导入随手记数据", systemImage: "square.and.arrow.down") }
                    } label: { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
            ToolbarItem { Button { adding = true } label: { Label("记一笔", systemImage: "plus") } }
        }
        .sheet(isPresented: $adding) { LedgerEditView(entry: nil) }
        .sheet(item: $editing) { LedgerEditView(entry: $0) }
        .sheet(isPresented: $showImport) { MyMoneyImportView() }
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
    @Binding var showImport: Bool
    let month: Date
    @State private var pendingDelete: LedgerEntry?

    init(month: Date, editing: Binding<LedgerEntry?>, showImport: Binding<Bool>) {
        self.month = month
        _editing = editing
        _showImport = showImport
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
            ImportHint(showImport: $showImport)

            Section {
                HStack {
                    StatCell(title: "支出", value: t.expenseText(), sub: t.otherExpenseNote())
                    StatCell(title: "收入", value: Fmt.money(t.mainIncome, t.main))
                    StatCell(title: "笔数", value: "\(t.count)")
                }
                HStack {
                    StatCell(title: "日均支出", value: Fmt.money(t.mainExpense / Double(max(1, daysElapsed)), t.main))
                    if let m = maxDay, m.1 > 0 {
                        StatCell(title: "花得最多的一天", value: "\(cal.component(.month, from: month))月\(m.0)日", sub: Fmt.money(m.1, t.main))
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
        let points = mode == 0 ? monthly : yearly
        let nonZero = points.filter { $0.count > 0 }
        let maxP = points.max { $0.total < $1.total }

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
                HStack {
                    StatCell(title: mode == 0 ? "月平均" : "年平均",
                             value: Fmt.money(nonZero.isEmpty ? 0 : nonZero.reduce(0) { $0 + $1.total } / Double(nonZero.count), currency))
                    if let m = maxP, m.total > 0 {
                        StatCell(title: mode == 0 ? "花得最多的月" : "花得最多的年",
                                 value: mode == 0 ? Fmt.month(m.date) : "\(cal.component(.year, from: m.date)) 年",
                                 sub: Fmt.money(m.total, currency))
                    }
                }
                if points.isEmpty {
                    Text("没有\(currency == "JPY" ? "日元" : "人民币")支出记录").foregroundStyle(.secondary)
                } else if mode == 0 {
                    monthChart(points)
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
                        ForEach(Array(years), id: \.self) { y in Text(verbatim: "\(y) 年").tag(y) }
                    }
                }
                CategoryPieSection(title: pieYear == 0 ? "分类占比（全部年份）" : "\(pieYear) 年分类占比",
                                   entries: pieYear == 0 ? expenses : expenses.filter { cal.component(.year, from: $0.date) == pieYear },
                                   currency: currency)
            }

            Section(mode == 0 ? "每月明细（点开看每天）" : "每年明细（点开看这一年的每月）") {
                ForEach(points.filter { $0.count > 0 }.reversed()) { p in
                    Button {
                        if mode == 0 { openMonth = p.date } else { jumpToYear(p.date) }
                    } label: {
                        HStack {
                            Text(mode == 0 ? Fmt.month(p.date) : "\(cal.component(.year, from: p.date)) 年")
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
            Text("\(Fmt.month(points[start].date)) – \(Fmt.month(points[min(n - 1, start + vis - 1)].date))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()

            #if os(macOS)
            let window = Array(points[start..<min(n, start + vis)])
            let domainEnd = Calendar.current.date(byAdding: .month, value: 1, to: window.last!.date)!
            Chart(window) { p in
                BarMark(x: .value("月份", p.date, unit: .month), y: .value("支出", p.total))
                    .foregroundStyle(barColor(p.date, max: maxDate))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        if p.date == hoverDate {
                            HoverTip(title: Fmt.month(p.date), amount: Fmt.money(p.total, currency), count: p.count)
                        }
                    }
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
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        if p.date == hoverDate {
                            HoverTip(title: Fmt.month(p.date), amount: Fmt.money(p.total, currency), count: p.count)
                        }
                    }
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
                    Button(title) { withAnimation { visibleMonths = max(len, 3); scrollToEnd(points) } }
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

    // MARK: 按年图表：点击跳到该年的按月图

    @ViewBuilder private func yearChart(_ points: [Point]) -> some View {
        let cal = Calendar.current
        let maxDate = points.max { $0.total < $1.total }?.date
        VStack(alignment: .leading, spacing: 8) {
            Chart(points) { p in
                BarMark(x: .value("年份", String(cal.component(.year, from: p.date))), y: .value("支出", p.total))
                    .foregroundStyle(barColor(p.date, max: maxDate))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        if p.date == hoverDate {
                            HoverTip(title: "\(cal.component(.year, from: p.date)) 年", amount: Fmt.money(p.total, currency), count: p.count)
                        } else {
                            Text(AmountChart.short(p.total)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
            }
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
                                    if let d = Self.yearDate(proxy, x: v.location.x - origin.x) { hoverDate = nil; jumpToYear(d) }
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
        return c.month == 1 ? "\(c.year! % 100)年" : "\(c.month!)月"
    }

    private var labelStride: Int {
        switch visibleMonths {
        case ..<9: return 1
        case ..<18: return 2
        case ..<40: return 6
        default: return 12
        }
    }

    private func jumpToYear(_ d: Date) {
        mode = 0
        visibleMonths = 12
        let pts = Self.monthly(all.filter { $0.isExpense && $0.currency == currency })
        startIndex = pts.firstIndex { $0.date >= d } ?? 0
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

/// 鼠标悬停时柱子上方的小提示框
private struct HoverTip: View {
    let title: String
    let amount: String
    let count: Int
    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(amount).font(.callout.bold()).monospacedDigit()
            Text("\(count) 笔").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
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
                HStack {
                    StatCell(title: "找到", value: "\(t.count) 笔")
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
                        ForEach((min(firstYear, thisYear)...thisYear).reversed(), id: \.self) { Text(String($0) + " 年").tag($0) }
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

// MARK: - 共用的行和导入提示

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
                    Text(e.date.formatted(.dateTime.month().day())).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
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

/// 还没导入过随手记时，在列表最上面提示
private struct ImportHint: View {
    @Query(filter: #Predicate<LedgerEntry> { $0.sourceKey != "" }) private var imported: [LedgerEntry]
    @Binding var showImport: Bool

    var body: some View {
        if imported.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("还没导入随手记的历史数据", systemImage: "tray.and.arrow.down").font(.headline)
                    Text("选择随手记导出的 mymoney.sqlite 文件，多年的记录会全部导入。重复导入不会产生重复记录。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("导入随手记数据") { showImport = true }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)
            }
        }
    }
}
