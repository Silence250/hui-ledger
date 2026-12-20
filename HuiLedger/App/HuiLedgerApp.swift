import SwiftUI
import SwiftData

@main
struct HuiLedgerApp: App {
    let container: ModelContainer = {
        let schema = Schema([Exchange.self, Loan.self, Repayment.self, LedgerEntry.self, LoanDraw.self, LoanDue.self, Tombstone.self,
                             Stock.self, StockSnapshot.self, StockSnapshotLine.self, Dividend.self, RealizedPL.self,
                             CashFlow.self, CreditCard.self, CardPayment.self])
        // cloudKitDatabase 默认 .automatic：开了 iCloud 能力后会自动同步 iPhone 和 Mac，没开就只存本机
        var config = ModelConfiguration(schema: schema)
        #if DEBUG
        // 仅测试用：-debugStore <名字> 用一个单独的空数据库，不碰真实数据
        if let name = UserDefaults.standard.string(forKey: "debugStore") {
            config = ModelConfiguration(schema: schema, url: FileManager.default.temporaryDirectory.appendingPathComponent(name + ".store"))
        }
        #endif
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("数据库打开失败：\(error)")
        }
    }()

    @AppStorage(L10n.storageKey) private var language = AppLanguage.ja.rawValue

    init() {
        L10n.apply()
        // 局域网同步：老数据补 uid、自动记录修改时间/删除、开始寻找其他设备
        SyncHooks.install()
        SyncStore.backfill(container.mainContext)
        // 会钱以前是当借款录的，转成「每月固定支出」；标了已还却没有还款记录的信用卡补一笔
        FixedExpense.migrateLegacy(container.mainContext)
        CreditCard.backfillPayments(container.mainContext)
        // 曲线的末点（总资产 / 累计盈亏 / 当日涨跌）必须和顶部「持仓合计」是同一组数：
        // 启动时按现在的持仓校对一遍最新快照（旧版本导入留下重复行、同步来的旧快照都会让它偏）
        StockSnapshotRepair.run(container.mainContext)
        #if DEBUG
        // 仅调试用：-noSync YES 时不启动局域网同步，演示库不会被真实数据混进来
        if !UserDefaults.standard.bool(forKey: "noSync") {
            SyncService.shared.configure(container: container)
        }
        #else
        SyncService.shared.configure(container: container)
        #endif
        // 美股折日元用的「1 美元 = 多少日元」：每次启动联网更新一次（拿不到就继续用上次的）
        Task { await FxRate.refresh() }
    }

    var body: some Scene {
        WindowGroup {
            // 换语言时整个界面按新语言重建
            RootView()
                .environment(\.locale, Locale(identifier: language))
                .id(language)
                .onChange(of: language) { _, _ in L10n.apply() }
        }
        .modelContainer(container)
        #if os(iOS)
        .backgroundTask(.appRefresh(RateChecker.taskID)) {
            await RateChecker.runInBackground()
        }
        #endif
    }
}

/// 后台检查汇率（iOS 会在它认为合适的时候运行，通常一天几次，时间不保证）
enum RateChecker {
    static let taskID = "com.chenxilin.HuiLedger.rateCheck"

    static func check() async -> [RatePoint]? {
        guard let pts = try? await RateService.fetchHistory() else { return nil }
        let target = UserDefaults.standard.double(forKey: "targetRate")
        let enabled = UserDefaults.standard.bool(forKey: "rateAlertEnabled")
        if enabled, let cur = pts.last?.rate {
            NotificationService.notifyRateIfNeeded(current: cur, target: target)
        }
        return pts
    }

    #if os(iOS)
    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: taskID)
        req.earliestBeginDate = Date().addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }

    static func runInBackground() async {
        schedule()
        _ = await check()
    }
    #endif
}

#if os(iOS)
import BackgroundTasks
#endif
