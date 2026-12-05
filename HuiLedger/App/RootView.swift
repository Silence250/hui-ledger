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
        #if DEBUG
        .onAppear {
            DebugSeed.runIfRequested(context: context)
            DebugSeed.runSyncTestEdit(context: context)
            DebugSeed.runMonthlyTest()
            DebugSeed.runBackupTest(context: context)
            DebugSeed.runLoanImportTest(context: context)
            DebugSeed.runBankImportTest(context: context)
            DebugSeed.runLoanCheckTest(context: context)
            DebugSeed.runStockImportTest(context: context)
            DebugSeed.runCSVTest(context: context)
            DebugSeed.runShotTest(context: context)
            if UserDefaults.standard.bool(forKey: "openRealizedShot") { tab = 9 }
            else if UserDefaults.standard.bool(forKey: "openDivPlan") { tab = 10 }
            else if UserDefaults.standard.bool(forKey: "openTradeImport") { tab = 8 }
            else if UserDefaults.standard.bool(forKey: "openRealized") { tab = 7 }
            else if UserDefaults.standard.bool(forKey: "openDividends") { tab = 6 }
            else if UserDefaults.standard.bool(forKey: "openStock") { tab = 5 }
            else { tab = DebugSeed.initialTab }
            #if os(macOS)
            DebugSnapshot.runIfRequested()
            #endif
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                LoanAutoRecord.run(loans: loans, context: context)
                NotificationService.rescheduleRepaymentReminders(loans: loans, daysBefore: daysBefore)
                // 回到前台时重新开始寻找设备（iPhone 在后台时网络会被系统暂停）
                SyncService.shared.start()
                SyncService.shared.scheduleSync(after: 0.5)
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
                TextField(title, value: Binding<Double?>(get: { value == 0 ? nil : value }, set: { value = $0 ?? 0 }),
                          format: .number, prompt: Text("0"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                if let suffix { Text(suffix).foregroundStyle(.secondary) }
            }
        }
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
