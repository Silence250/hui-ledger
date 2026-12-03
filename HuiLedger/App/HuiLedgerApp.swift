import SwiftUI
import SwiftData

@main
struct HuiLedgerApp: App {
    let container: ModelContainer = {
        let schema = Schema([Exchange.self, Loan.self, Repayment.self, LedgerEntry.self])
        // cloudKitDatabase 默认 .automatic：开了 iCloud 能力后会自动同步 iPhone 和 Mac，没开就只存本机
        let config = ModelConfiguration(schema: schema)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("数据库打开失败：\(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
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
