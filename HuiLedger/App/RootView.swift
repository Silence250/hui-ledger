import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var loans: [Loan]
    @AppStorage("dueReminderDaysBefore") private var daysBefore = 3
    @Environment(\.modelContext) private var context
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView()
                .tabItem { Label("概览", systemImage: "chart.pie") }.tag(0)
            ExchangeListView()
                .tabItem { Label("兑换", systemImage: "yensign.arrow.trianglehead.counterclockwise.rotate.90") }.tag(1)
            LedgerView()
                .tabItem { Label("记账", systemImage: "list.bullet.rectangle") }.tag(3)
            AssistantView()
                .tabItem { Label("助理", systemImage: "bell.badge") }.tag(4)
            #if DEBUG
            // 仅调试版：-openStock YES 直接进股票页，方便截图检查
            if UserDefaults.standard.bool(forKey: "openStock") {
                NavigationStack { StockHomeView() }
                    .tabItem { Label("股票", systemImage: "chart.line.uptrend.xyaxis") }.tag(5)
            }
            // 仅调试版：-openLoans YES 直接进借款页，方便截图检查对齐
            if UserDefaults.standard.bool(forKey: "openLoans") {
                NavigationStack { LoanHomeView() }
                    .tabItem { Label("借款", systemImage: "creditcard") }.tag(11)
            }
            if UserDefaults.standard.bool(forKey: "openRealized") {
                NavigationStack { RealizedListView() }
                    .tabItem { Label("收益记录", systemImage: "list.bullet.rectangle") }.tag(7)
            }
            if UserDefaults.standard.bool(forKey: "openTradeImport") {
                TradeImportView()
                    .tabItem { Label("导入 CSV", systemImage: "square.and.arrow.down") }.tag(8)
            }
            if UserDefaults.standard.bool(forKey: "openRealizedShot") {
                RealizedShotImportView()
                    .tabItem { Label("收益截图", systemImage: "photo") }.tag(9)
            }
            if UserDefaults.standard.bool(forKey: "openDivPlan") {
                DividendPlanImportView()
                    .tabItem { Label("推算配当", systemImage: "calendar") }.tag(10)
            }
            if UserDefaults.standard.bool(forKey: "openDividends") {
                NavigationStack { DividendListView() }
                    .tabItem { Label("配当金", systemImage: "yensign.circle") }.tag(6)
            }
            #endif
        }
        .appChrome()
        // 同步前的变化一览 / 对方确认后的提示：由最上层的窗口负责弹（见 SyncDiffHost）
        .modifier(SyncDiffHost())
        #if DEBUG
        .onAppear {
            // 仅调试用：-demoTab <0|1|3|4> 启动后直接停在某个 tab（录演示视频用）
            if UserDefaults.standard.object(forKey: "demoTab") != nil {
                tab = UserDefaults.standard.integer(forKey: "demoTab")
            }
            DemoData.runIfRequested(context: context)
            DebugSeed.runIfRequested(context: context)
            DebugSeed.runSyncTestEdit(context: context)
            DebugSeed.runMonthlyTest()
            DebugSeed.runBackupTest(context: context)
            DebugSeed.runLoanImportTest(context: context)
            DebugSeed.runLoanSummary(context: context)
            DebugSeed.runMonthlyPlanTest(context: context)
            DebugSeed.runPlanDump(context: context)
            DebugSeed.runLoanLinkTest(context: context)
            DebugSeed.runCardShot(context: context)
            DebugSeed.runCbeTest(context: context)
            DebugSeed.runCardTest(context: context)
            DebugSeed.runVerdictDump()
            DebugSeed.runBankImportTest(context: context)
            DebugSeed.runLoanCheckTest(context: context)
            DebugSeed.runStockImportTest(context: context)
            DebugSeed.runCashSyncTest(context: context)
            DebugSeed.runDecimalTest()
            DebugSeed.seedChart(context: context)
            DebugSeed.runAxisTest(context: context)
            DebugSeed.runChartDumpTest(context: context)
            DebugSeed.runCSVTest(context: context)
            DebugSeed.runDataExportTest(context: context)
            DebugSeed.runDrawDump(context: context)
            DebugSeed.runDrawFixTest(context: context)
            DebugSeed.runLoanDump(context: context)
            DebugSeed.runDrawCutTest(context: context)
            DebugSeed.runDrawDetailDump(context: context)
            DebugSeed.runPeriodsTest(context: context)
            DebugSeed.runLiveQuoteTest(context: context)
            DebugSeed.runCardPayTest(context: context)
            DebugSeed.runLoanAudit(context: context)
            DebugSeed.runClearDataTest(context: context)
            DebugSeed.runRestoreShieldTest(context: context)
            DebugSeed.runRestoreFromFileTest(context: context)
            DebugSeed.runShotTest(context: context)
            DebugSeed.runDedupeTest(context: context)
            DebugSeed.runStockSyncTest(context: context)
            // 修历史遗留：以前每次导入都新插一批同一只股票，库里可能攒了好几条，这里合成一条
            if !UserDefaults.standard.bool(forKey: "stockDeduped_v1") {
                let n = StockDedupe.run(context)
                UserDefaults.standard.set(true, forKey: "stockDeduped_v1")
                if n > 0 { print("DEDUPE 合并掉重复持仓 \(n) 条") }
            }
            if UserDefaults.standard.bool(forKey: "openRealizedShot") { tab = 9 }
            else if UserDefaults.standard.bool(forKey: "openDivPlan") { tab = 10 }
            else if UserDefaults.standard.bool(forKey: "openTradeImport") { tab = 8 }
            else if UserDefaults.standard.bool(forKey: "openRealized") { tab = 7 }
            else if UserDefaults.standard.bool(forKey: "openDividends") { tab = 6 }
            else if UserDefaults.standard.bool(forKey: "openStock") { tab = 5 }
            else if UserDefaults.standard.bool(forKey: "openLoans") { tab = 11 }
            else { tab = DebugSeed.initialTab }
            #if os(macOS)
            DebugSnapshot.runIfRequested()
            #endif
            #if os(iOS)
            // 仅调试版：-longShot <名字> 把当前页面整页滚下来拼成长图，存 tmp 后退出
            LongShot.runIfRequested()
            #endif
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                LoanAutoRecord.run(loans: loans, context: context)
                NotificationService.rescheduleRepaymentReminders(loans: loans, daysBefore: daysBefore)
                // 回到前台时重新开始寻找设备（iPhone 在后台时网络会被系统暂停）
                SyncService.shared.start()
                SyncService.shared.scheduleSync(after: 0.5, popup: true)
            }
            #if os(iOS)
            if phase == .background { RateChecker.schedule() }
            #endif
        }
    }
}

/// 金额输入框：左边标题，右边输入，0 时显示为空
struct AmountField: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    var suffix: LocalizedStringKey? = nil

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                DecimalTextField(value: $value)
                if let suffix { Text(suffix).foregroundStyle(.secondary) }
            }
        }
    }
}

/// 数字输入框（能用小数点）
///
/// 原来用 `TextField(value:format:)`，手机键盘上「.」打不出来：一按「.」，
/// 格式化器立刻把 "170." 解析成 170 再重新格式化回 "170"，点就被吃掉了。
/// 所以这里用字符串中转——输入过程中只解析、不回写，失焦才规整。
struct DecimalTextField: View {
    @Binding var value: Double
    var prompt: String = "0"
    /// 弹出时自动聚焦（记一笔那种直接要输入的场合）
    var autoFocus: Bool = false

    @State private var text: String = ""
    @State private var didAutoFocus = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(verbatim: prompt))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .focused($focused)
            .onAppear {
                text = Self.show(value)
                if autoFocus, !didAutoFocus {
                    didAutoFocus = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { focused = true }
                }
            }
            .onChange(of: text) { _, t in
                let v = Self.parse(t)
                if abs(v - value) > 0.0000001 { value = v }
            }
            .onChange(of: value) { _, v in
                // 外面改了值（切换了对象、按钮加减），输入中不打断
                if !focused, abs(Self.parse(text) - v) > 0.0000001 { text = Self.show(v) }
            }
            .onChange(of: focused) { _, f in
                if !f { text = Self.show(value) }
            }
    }

    /// "170.88" / "170," / "-12" → 数字。随手打乱也能救回来。
    ///
    /// 逗号分两种情况：`1,234` 是千分位（日本习惯），`0,5` 是小港点（少数人这么打）。
    /// 判断依据：字符串里没有「.」，且逗号后面只有 1～2 位数字 → 当小数点。
    static func parse(_ t: String) -> Double {
        let s = t.replacingOccurrences(of: "−", with: "-")
        let hasDot = s.contains(".")
        var commaAsDecimal = false
        if !hasDot, s.filter({ $0 == "," }).count == 1, let i = s.firstIndex(of: ",") {
            let after = s[s.index(after: i)...]
            if !after.isEmpty, after.count <= 2, after.allSatisfy({ $0.isNumber }) { commaAsDecimal = true }
        }
        var out = ""
        var dotSeen = false
        for ch in s {
            if ch.isNumber {
                out.append(ch)
            } else if ch == "." || (ch == "," && commaAsDecimal) {
                if !dotSeen { out.append("."); dotSeen = true }
            } else if ch == "-" {
                if out.isEmpty { out.append("-") }
            }
            // 其它字符（含千分位逗号、空格）直接丢掉
        }
        if out == "-" || out == "." || out == "-." { return 0 }
        return Double(out) ?? 0
    }

    /// 数字 → 输入框里的文字（不带千分位，方便继续输入）
    static func show(_ v: Double) -> String {
        if v == 0 { return "" }
        if v == v.rounded(), abs(v) < 1e15 { return String(format: "%.0f", v) }
        return v.formatted(.number.precision(.fractionLength(0...6)).grouping(.never))
    }
}

extension View {
    /// 统一表单样式：Mac 上默认的表单是左右两列对齐，很怪，统一成分组卡片样式
    func sheetForm(minHeight: CGFloat = 420) -> some View {
        self.formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 500, minHeight: minHeight)
            #endif
            // 弹出窗口（设置、记一笔…）开着时，主界面弹不出新窗口，所以每个窗口都能接手弹「同步前确认」
            .modifier(SyncDiffHost())
    }

    /// 删除确认
    func deleteConfirm(_ isPresented: Binding<Bool>, title: LocalizedStringKey = "确定删除这笔记录？", action: @escaping () -> Void) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
            Button("删除", role: .destructive, action: action)
            Button("取消", role: .cancel) {}
        } message: { Text("删除后无法恢复") }
    }
}

/// 两列的小数据格
struct StatCell: View {
    let title: LocalizedStringKey
    let value: String
    var sub: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(.headline).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
