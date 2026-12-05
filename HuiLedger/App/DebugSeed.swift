#if DEBUG
import Foundation
import SwiftData

/// 仅调试版：启动参数 -seedDir <目录> 会识别该目录下的 Revolut 截图，方便在模拟器里验证完整流程。
enum DebugSeed {
    static var initialTab: Int { UserDefaults.standard.integer(forKey: "demoTab") }

    @MainActor static func runIfRequested(context: ModelContext) {
        guard let dir = UserDefaults.standard.string(forKey: "seedDir"),
              (try? context.fetchCount(FetchDescriptor<Exchange>())) == 0 else { return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []

        var parsed: [ParsedExchange] = []
        for f in files where (f.hasSuffix(".png") || f.hasSuffix(".jpg")) && !UserDefaults.standard.bool(forKey: "seedNoShots") {
            if let d = fm.contents(atPath: dir + "/" + f), let lines = try? OCRService.recognizeLines(imageData: d) {
                parsed += RevolutParser.parse(lines: lines)
            }
        }
        for p in RevolutParser.merge(parsed) where p.isComplete {
            context.insert(Exchange(date: p.date!, cnyAmount: p.cny!, jpyAmount: p.jpy!, feeJPY: p.feeJPY,
                                    quotedRate: p.quotedRate ?? 0, note: "Revolut → 支付宝", source: "screenshot"))
        }
        try? context.save()
    }

    /// 仅调试版：-testBackupOut <路径> 把当前数据导出成备份文件；-testRestoreIn <路径> 从备份恢复。做完打印条数并退出
    @MainActor static func runBackupTest(context: ModelContext) {
        let ud = UserDefaults.standard
        if let out = ud.string(forKey: "testBackupOut") {
            try? Backup.export(context).write(to: URL(fileURLWithPath: out))
            print("BACKUP exported")
            exit(0)
        }
        if let inp = ud.string(forKey: "testRestoreIn"), let d = FileManager.default.contents(atPath: inp) {
            let n = (try? Backup.restore(d, into: context)) ?? -1
            let c = (try? context.fetchCount(FetchDescriptor<LedgerEntry>())) ?? -1
            let x = (try? context.fetchCount(FetchDescriptor<Exchange>())) ?? -1
            print("BACKUP restored changed=\(n) ledger=\(c) exchanges=\(x)")
            let again = (try? Backup.restore(d, into: context)) ?? -1
            print("BACKUP restore-again changed=\(again)")
            exit(0)
        }
    }

    /// 仅调试版：-testLoanImport <文件夹> -testLoanName <平台名>：识别文件夹里的截图并导入（导两次验证不重复），打印结果后退出
    @MainActor static func runLoanImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testLoanImport") else { return }
        let name = ud.string(forKey: "testLoanName") ?? "测试平台"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var results: [LoanScreenResult] = []
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { continue }
            let r = LoanScreenParser.parse(lines: lines)
            results.append(r)
            print("LOANTEST file \(f) lines=\(lines.count) draws=\(r.draws.count) reps=\(r.repays.count) dues=\(r.dues.count)")
        }
        print("LOANTEST files=\(files.count)")
        let merged = LoanScreenParser.merge(results)
        for round in 1...2 {
            let loan = (try? context.fetch(FetchDescriptor<Loan>()))?.first { $0.name == name }
            let (d, r, u) = LoanImportView.rows(from: merged)
            LoanImportView.commit(context: context, loan: loan, newName: name, merged: merged, draws: d, repays: r, dues: u)
            let l = (try? context.fetch(FetchDescriptor<Loan>()))!.first { $0.name == name }!
            print("LOANTEST round\(round) draws=\(l.draws?.count ?? 0) reps=\(l.repayments?.count ?? 0) dues=\(l.dues?.count ?? 0)",
                  "borrowed=\(l.borrowedCNY) paid=\(l.paidCNY) remaining=\(l.remainingCNY) interest=\(l.interestEstimate ?? -1)",
                  "dueDay=\(l.dueDay) monthly=\(l.monthlyCNY) closed=\(l.isClosed) next=\(String(describing: l.nextDueDate())) nextAmt=\(l.dueAmount())")
        }
        let all = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        for m in UpcomingMonthsSection.plan(all) { print("LOANTEST month", Fmt.month(m.month), m.total) }
        if ud.bool(forKey: "testLoanExit") { exit(0) }
    }

    /// 仅调试版：-testBankImport <截图目录> 用房贷截图跑一遍导入，打印结果后退出（-testBankName 指定平台名）
    @MainActor static func runBankImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testBankImport") else { return }
        let name = ud.string(forKey: "testBankName") ?? "房贷"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var banks: [LoanBankResult] = []
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { continue }
            let b = LoanBankParser.parse(lines: lines)
            if !b.isEmpty { banks.append(b) }
            print("BANKTEST file \(f) inst=\(b.installments.count) paid=\(b.installments.filter(\.paid).count)")
        }
        guard let bank = LoanBankParser.merge(banks) else { print("BANKTEST no result"); exit(1) }
        print("BANKTEST merged amount=\(bank.loanAmount ?? -1) term=\(bank.termMonths ?? -1) remain=\(bank.remainingMonths ?? -1)",
              "rate=\(bank.rate ?? -1) pay=\(bank.payment ?? -1) principal=\(bank.remainingPrincipal ?? -1) method=\(bank.method ?? -1)")
        print("BANKTEST paid rows=\(bank.paidInstallments.count) sum=\(bank.paidInstallments.reduce(0) { $0 + ($1.amount ?? 0) })",
              "interest=\(bank.paidInstallments.reduce(0) { $0 + ($1.interest ?? 0) })")
        let plan = LoanSchedule.generate(principal: bank.remainingPrincipal ?? 0, annualRate: bank.rate ?? 0,
                                         months: bank.remainingMonths ?? 0, method: bank.method ?? 1,
                                         firstDate: bank.nextDate ?? Date(), payment: bank.payment)
        print("BANKTEST plan periods=\(plan.count) interest=\(plan.reduce(0) { $0 + $1.interest })")
        for round in 1...2 {
            let loan = (try? context.fetch(FetchDescriptor<Loan>()))?.first { $0.name == name }
            LoanImportView.commitBank(context: context, loan: loan, newName: name, bank: bank, includePaid: true, plan: plan)
            let l = (try? context.fetch(FetchDescriptor<Loan>()))!.first { $0.name == name }!
            print("BANKTEST round\(round) borrowed=\(l.borrowedCNY) paid=\(l.paidCNY) remaining=\(l.remainingCNY)",
                  "paidInterest=\(l.paidInterest) futureInterest=\(l.futureInterest) dues=\(l.dues?.count ?? 0)",
                  "term=\(l.termMonths) remainMonths=\(l.remainingMonths) monthly=\(l.monthlyCNY) dueDay=\(l.dueDay)",
                  "interestEstimate=\(l.interestEstimate ?? -1) next=\(String(describing: l.nextDueDate())) nextAmt=\(l.dueAmount())")
        }
        let all = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        let later = Calendar.current.date(byAdding: .day, value: 70, to: Date())!
        let n1 = LoanAutoRecord.run(loans: all, context: context, now: later)
        let n2 = LoanAutoRecord.run(loans: all, context: context, now: later)
        let l = all.first { $0.name == name }!
        print("BANKTEST auto +70天 记了\(n1) 笔，再跑一次\(n2) 笔；paid=\(l.paidCNY) remaining=\(l.remainingCNY) paidInterest=\(l.paidInterest)")
        if ud.bool(forKey: "testLoanExit") { exit(0) }
    }

    /// 仅调试版：先息后本 + 房贷两种借款的汇总 + 界面截图数据
    @MainActor static func runLoanCheckTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard ud.bool(forKey: "testLoanCheck") else { return }
        // 先息后本：两笔借款，各自利率不同
        let l = Loan(name: "先息后本测试", principalCNY: 0)
        context.insert(l)
        l.method = RepayMethod.interestOnly.rawValue
        l.dueDay = 7
        for (d, amt, rate, left) in [(Date(), 30000.0, 7.3, 4), (Date(), 19500.0, 6.5, 4)] {
            let x = LoanDraw(date: d, amountCNY: amt, loan: l)
            x.annualRate = rate; x.periodsLeft = left
            x.nextDueDate = Calendar.current.date(byAdding: .day, value: 2, to: Date())!
            x.method = "先息后本"
            context.insert(x)
        }
        l.rebuildDues(context: context)
        print("LOANCHECK 先息后本 dues=\(l.dues?.count ?? 0) 总利息=\(l.futureInterest) 下一期=\(l.dueAmount())")
        for d in (l.dues ?? []).sorted(by: { $0.date < $1.date }) { print("LOANCHECK due", Fmt.fullDay(d.date), d.amountCNY, "本金", d.principalPart, "利息", d.interestPart) }
        try? context.save()
        exit(0)
    }

    /// 仅调试版：-testMonthly YES 打印「1 月 31 日起每月固定」生成的日期后退出（不写数据）
    @MainActor static func runMonthlyTest() {
        guard UserDefaults.standard.bool(forKey: "testMonthly") else { return }
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 31, hour: 9, minute: 30))!
        for x in LedgerEditView.monthlyDates(from: d, fromMonth: 1) { print("MONTHLY", x.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))) }
        print("MONTHLY from 6:", LedgerEditView.monthlyDates(from: d, fromMonth: 6).count)
        exit(0)
    }

    /// 仅调试版：-syncTestEdit YES 启动时改一笔记账的分类、删一笔记账（走正常的保存流程），用来验证同步能传过去
    @MainActor static func runSyncTestEdit(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "syncTestEdit") else { return }
        var d = FetchDescriptor<LedgerEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 2
        guard let items = try? context.fetch(d), items.count == 2 else { return }
        items[0].category = "同步测试"
        context.delete(items[1])
        try? context.save()
    }
}
#endif

#if DEBUG && os(macOS)
import AppKit

/// 仅调试版：启动参数 -snap <名字> 会在 5 秒后把自己的窗口存成图片（放在 App 容器的 tmp 目录）然后退出。
/// 用来在没有屏幕录制权限时检查 Mac 界面。
enum DebugSnapshot {
    @MainActor static func runIfRequested() {
        guard let name = UserDefaults.standard.string(forKey: "snap") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1100, height: max(820, UserDefaults.standard.double(forKey: "snapH"))))
        }
        let delay = max(6, UserDefaults.standard.double(forKey: "snapDelay"))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
            let w = main.attachedSheet ?? main
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
            // 截取自己窗口（CGWindowListCreateImage 在新 SDK 里被标为不可用，用 dlsym 调用）
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                let fn = unsafeBitCast(sym, to: Fn.self)
                // optionIncludingWindow = 1<<3, imageBoundsIgnoreFraming = 1<<0
                if let img = fn(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue() {
                    let rep = NSBitmapImageRep(cgImage: img)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
