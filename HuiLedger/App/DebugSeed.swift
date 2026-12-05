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

    /// 仅调试版：-testStockImport <截图目录> 用券商截图跑一遍识别和保存，打印汇总后退出
    @MainActor static func runStockImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testStockImport") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var parsedRows: [StockScreenParser.Row] = []
        var parsedDivs: [StockScreenParser.DividendRow] = []
        var gotDate: Date?
        var gotFX: Double?
        var fxFromRows = false
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { print("STOCKTEST skip \(f)"); continue }
            let r = StockScreenParser.parse(got.items, imageSize: got.size)
            print("STOCKTEST file \(f) lines=\(got.items.count) rows=\(r.rows.count) divs=\(r.dividends.count) date=\(String(describing: r.date)) fx=\(String(describing: r.fxRate)) divPrice=\(String(describing: r.dividendPrice))")
            for row in r.rows {
                print("STOCKTEST   raw \(f) \(row.code) \(row.name) \(row.market) sh=\(row.shares) px=\(row.price) \(row.currency) val=\(row.valueJPY) pnl=\(row.pnlJPY) 反推fx=\(row.currency == "USD" && row.valueJPY > 0 && row.price > 0 && row.shares > 0 ? row.valueJPY / (row.price * row.shares) : 0)")
            }
            if gotDate == nil { gotDate = r.date }
            let rowFx = r.rows.filter { $0.currency == "USD" && $0.valueJPY > 0 && $0.price > 0 && $0.shares > 0 }
                .map { $0.valueJPY / ($0.price * $0.shares) }.filter { (80...250).contains($0) }
            if !rowFx.isEmpty {
                if !fxFromRows { gotFX = rowFx.reduce(0, +) / Double(rowFx.count); fxFromRows = true }
            } else if gotFX == nil, !fxFromRows, let fx = r.fxRate { gotFX = fx }
            parsedRows += r.rows
            parsedDivs += r.dividends
        }
        print("STOCKTEST files=\(files.count) rows=\(parsedRows.count) divs=\(parsedDivs.count) fx=\(String(describing: gotFX))")
        let day = gotDate ?? Calendar.current.startOfDay(for: Date())
        let existing = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        let rows = StockImportView.makeRows(parsedRows, existing: existing, snapshotDate: day)
        print("STOCKTEST merged rows=\(rows.count)")
        for r in rows {
            print("STOCKTEST row \(r.code) \(r.name) \(r.market) \(r.account) sh=\(r.shares) cost=\(r.avgCost) px=\(r.price) \(r.currency)",
                  "val=\(r.valueJPY) pnl=\(r.pnlJPY) prev=\(r.prevPrice) → 自算市值 \(Fmt.jpy(r.value(fx: gotFX ?? 160))) 盈亏 \(r.profit(fx: gotFX ?? 160))")
        }
        let divPrice = parsedDivs.isEmpty ? nil : 2216.0   // 和界面一样：配当页顶上的「現在値」
        let divs = parsedDivs.map { d -> StockImportView.DivState in
            var s = StockImportView.DivState()
            s.recordDate = d.recordDate; s.perShare = d.perShare; s.payDate = d.payDate; s.confirmed = d.confirmed
            let match = rows.filter { divPrice == nil || abs($0.price - (divPrice ?? 0)) < 1 }.first ?? rows.first
            s.codeKey = match?.codeKey ?? ""
            s.stockName = match?.name ?? "?"
            s.shares = match?.shares ?? 0
            return s
        }
        for d in divs { print("STOCKTEST div \(Fmt.fullDay(d.recordDate)) per=\(d.perShare) pay=\(String(describing: d.payDate)) confirmed=\(d.confirmed)") }
        for round in 1...2 {
            StockImportView.commit(context: context, rows: rows, divs: divs, snapshotDate: day, fxRate: gotFX ?? 0)
            let all = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
            let active = all.filter { !$0.isClosed && $0.shares > 0 }
            let sn = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            print("STOCKTEST round\(round) stocks=\(all.count)(active \(active.count)) value=\(active.reduce(0) { $0 + $1.marketValueJPY })",
                  "cost=\(active.reduce(0) { $0 + $1.costJPY }) pnl=\(active.reduce(0) { $0 + $1.profitJPY })",
                  "today=\(active.reduce(0) { $0 + $1.dayChange }) snaps=\(sn.count) divs=\(dv.count) 到手=\(dv.reduce(0) { $0 + $1.amountJPY })")
        }
        // 换一天再导一次，验证曲线有两天的点、同一天重导不重复
        if let day2 = Calendar.current.date(byAdding: .day, value: 1, to: day) {
            StockImportView.commit(context: context, rows: rows, divs: divs, snapshotDate: day2, fxRate: gotFX ?? 0)
            let sn = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            print("STOCKTEST 第二天 snaps=\(sn.count) divs=\(dv.count) lines=\(sn.map { $0.lines?.count ?? 0 })")
        }
        if ud.bool(forKey: "testStockExit") { exit(0) }
    }

    /// 仅调试版：-testCSV <目录> 解析目录下的券商 CSV，打印结果后按需保存并退出
    @MainActor static func runCSVTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testCSV") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { $0.lowercased().hasSuffix(".csv") }
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f) else { print("CSVTEST skip \(f)"); continue }
            let r = TradeCSV.parse(data: d, fileName: f)
            print("CSVTEST \(f) kind=\(String(describing: r.kind)) divs=\(r.dividends.count) realized=\(r.realized.count) skipped=\(r.skipped) error=\(String(describing: r.error))")
            for x in r.dividends {
                print("CSVTEST   div \(Fmt.fullDay(x.payDate)) [\(x.market)] \(x.codeKey) \(x.name) \(x.account) \(x.kind)",
                      "per=\(x.perShare) sh=\(x.shares) gross=\(x.grossJPY) foreign=\(x.foreignTaxJPY) tax=\(x.taxJPY) net=\(x.netJPY)")
            }
            for x in r.realized {
                print("CSVTEST   rpl \(Fmt.fullDay(x.tradeDate)) [\(x.market)] \(x.codeKey) \(x.name) \(x.isSell ? "S" : "B")",
                      "q=\(x.quantity) px=\(x.priceNative) \(x.currency) amt=\(x.amountJPY) cost=\(x.costJPY) profit=\(x.profitJPY) fx=\(Int(x.fxRate))")
            }
            if ud.bool(forKey: "testCSVSave") {
                for x in r.dividends {
                    let y = Dividend(codeKey: x.codeKey, name: x.name, recordDate: x.payDate, perShare: x.perShare, shares: x.shares)
                    y.kind = x.kind; y.account = x.account; y.currency = x.currency
                    y.amountJPY = x.amountJPY; y.grossJPY = x.grossJPY; y.foreignTaxJPY = x.foreignTaxJPY
                    y.taxJPY = x.taxJPY; y.netJPY = x.netJPY; y.payDate = x.payDate; y.status = 2
                    y.recordDateKnown = false; y.source = "csv"
                    context.insert(y)
                }
                for x in r.realized {
                    let m = RealizedPL(tradeDate: x.tradeDate, code: x.code, name: x.name, market: x.market,
                                       side: x.isSell ? 1 : 0, quantity: x.quantity, profitJPY: x.profitJPY)
                    m.settleDate = x.settleDate; m.account = x.account; m.priceNative = x.priceNative
                    m.currency = x.currency; m.amountJPY = x.amountJPY; m.costJPY = x.costJPY
                    m.fxRate = x.fxRate; m.codeKey = x.codeKey; m.source = "csv"
                    context.insert(m)
                }
                try? context.save()
            }
        }
        if ud.bool(forKey: "testCSVSave") {
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            let rl = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
            let sells = rl.filter(\.isSell)
            print("CSVTEST 保存后 divs=\(dv.count) 到手=\(Fmt.jpy(dv.reduce(0) { $0 + $1.netJPY })) 税前=\(Fmt.jpy(dv.reduce(0) { $0 + $1.amountJPY }))")
            print("CSVTEST 保存后 realized=\(rl.count) 卖出\(sells.count)笔 卖出额=\(Fmt.jpy(sells.reduce(0) { $0 + $1.amountJPY })) 已实现=\(Fmt.signedYen(sells.reduce(0) { $0 + $1.profitJPY }))")
        }
        if ud.bool(forKey: "testCSVExit") { exit(0) }
    }

    /// 仅调试版：-testShot <目录> 用截图测「実現損益」和「个股配当信息」两个解析器
    @MainActor static func runShotTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testShot") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }
        let stocks = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        var plans: [(code: String, name: String, perYear: Double, times: Int, record: Date, pay: Date, known: Bool, shares: Double)] = []
        var trades: [RealizedScreenParser.Row] = []

        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { print("SHOTTEST skip \(f)"); continue }

            let info = DividendInfoParser.parse(got.items, imageSize: got.size)
            print("SHOTTEST \(f) 配当信息=\(info.isDividendInfoPage) code=\(info.code) name=\(info.name) 现价=\(info.price) 年間=\(info.perYear)",
                  "配当落日=\(info.exDate.map { Fmt.fullDay($0) } ?? "-") 入金予定日=\(info.lastPayDate.map { Fmt.fullDay($0) } ?? "-")")
            if info.isDividendInfoPage {
                let stock = stocks.first { $0.code == info.code }
                // 年回数：同股票历史里同一年最多几条，没有就 2
                let mine = ((try? context.fetch(FetchDescriptor<Dividend>())) ?? []).filter { $0.codeKey == (stock?.codeKey ?? info.code) }
                var perYear = [Int: Int]()
                for x in mine { perYear[Calendar.current.component(.year, from: x.recordDate), default: 0] += 1 }
                let times = mine.isEmpty ? 2 : max(1, min(4, perYear.values.max() ?? 1))
                var record = info.exDate.map { Calendar.current.date(byAdding: .day, value: 1, to: $0) ?? $0 } ?? Date()
                var pay = Date()
                var known = false
                if let last = info.lastPayDate, last > Date() { pay = last; known = true }
                else { pay = DividendPlan.estimate(recordDate: record, codeKey: stock?.codeKey ?? info.code, all: mine) }
                if info.exDate == nil { record = Date() }
                plans.append((stock?.codeKey ?? info.code, stock?.name ?? info.name, info.perYear, times,
                              record, pay, known, stock?.shares ?? 0))
            }

            let real = RealizedScreenParser.parse(got.items, imageSize: got.size)
            if !real.rows.isEmpty {
                print("SHOTTEST \(f) 実現損益 合计=\(real.total.map { String($0) } ?? "-") 日期=\(real.date.map { Fmt.fullDay($0) } ?? "-") 行数=\(real.rows.count)")
                trades += real.rows
            }
        }

        for p in plans {
            let per = p.times > 0 ? p.perYear / Double(p.times) : p.perYear
            print("SHOTTEST 推算 \(p.code) \(p.name) 年間\(p.perYear)÷\(p.times)回=每株\(per)",
                  "権利\(Fmt.fullDay(p.record)) 入金\(Fmt.fullDay(p.pay))\(p.known ? "(页面给的)" : "(推算)")",
                  "股数\(p.shares) 税前\(Fmt.jpy(per * p.shares)) 税后\(Fmt.jpy(per * p.shares * 0.79685))")
        }
        if !trades.isEmpty {
            print("SHOTTEST 成交 \(trades.count) 笔 合计=\(Fmt.signedYen(trades.reduce(0) { $0 + $1.profitJPY }))")
            for x in trades {
                print("SHOTTEST   \(x.code) \(x.name) \(x.isSell ? "卖" : "买") 数量\(x.quantity) 单价\(x.price) 损益\(x.profitJPY)")
            }
        }

        if ud.bool(forKey: "testShotSave") {
            for p in plans {
                let per = p.times > 0 ? p.perYear / Double(p.times) : p.perYear
                let x = Dividend(codeKey: p.code, name: p.name, recordDate: p.record, perShare: per, shares: p.shares)
                x.payDate = p.known ? p.pay : .distantPast
                x.status = 0
                x.needsReview = true
                x.source = "shot"
                x.perYearJPY = p.perYear
                context.insert(x)
            }
            let day = Calendar.current.startOfDay(for: Date())
            for t in trades {
                let m = RealizedPL(tradeDate: day, code: t.code, name: t.name, market: "JP",
                                   side: t.isSell ? 1 : 0, quantity: t.quantity, profitJPY: t.profitJPY)
                m.priceNative = t.price; m.currency = "JPY"
                m.amountJPY = t.quantity * t.price; m.costJPY = t.quantity * t.price - t.profitJPY
                m.codeKey = t.code; m.source = "shot"
                context.insert(m)
            }
            try? context.save()
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            let rl = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
            print("SHOTTEST 保存后 divs=\(dv.count) 未确认=\(dv.filter(\.needsReview).count) 到手=\(Fmt.jpy(dv.reduce(0) { $0 + $1.netJPY }))")
            print("SHOTTEST 保存后 realized=\(rl.count) 合计=\(Fmt.signedYen(rl.filter(\.isSell).reduce(0) { $0 + $1.profitJPY }))")
            // 模拟用户点「确认」
            if ud.bool(forKey: "testConfirm") {
                for x in dv where x.needsReview {
                    x.needsReview = false
                    x.status = x.payDateKnown && x.payDate <= Date() ? 2 : 1
                    print("SHOTTEST 确认后 \(x.name) 状态=\(x.statusTitle) 入金日=\(DividendPlan.payDate(x, all: dv).formatted(date: .numeric, time: .omitted))")
                }
                try? context.save()
                print("SHOTTEST 确认后 未确认=\(dv.filter(\.needsReview).count)")
            }
        }
        if ud.bool(forKey: "testShotExit") { exit(0) }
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
