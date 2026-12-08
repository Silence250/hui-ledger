#if DEBUG
import Foundation
import SwiftData

/// 仅调试版：`-testDemoData YES` 造一套「像真人在用」的数据，用来拍 App Store 截图。
///
/// 用法（一定要配合单独的库，别碰真实数据）：
///   `-debugStore demo -testDemoData YES`
///
/// 会先把当前库清空。数据是相对今天往前推的，什么时候跑都呈现「最近一年」的样子。
@MainActor
enum DemoData {
    static func runIfRequested(context ctx: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDemoData") else { return }
        wipe(ctx)
        let cal = Calendar.current
        let now = Date()
        func monthStart(_ monthsAgo: Int) -> Date {
            cal.date(byAdding: .month, value: -monthsAgo, to: cal.dateInterval(of: .month, for: now)!.start)!
        }
        func day(_ monthsAgo: Int, _ d: Int, _ hour: Int = 11) -> Date {
            let s = monthStart(monthsAgo)
            let last = cal.range(of: .day, in: .month, for: s)!.count
            return cal.date(bySettingHour: hour, minute: 24, second: 0, of: cal.date(byAdding: .day, value: min(d, last) - 1, to: s)!)!
        }
        @discardableResult
        func ins<T: PersistentModel>(_ v: T) -> T { ctx.insert(v); return v }

        // MARK: 兑换（人民币 → 日元）
        // 每月从国内换一笔生活费过来，汇率一年里从 22.6 涨到 23.6 上下
        let rates: [Double] = [22.62, 22.94, 23.18, 22.87, 23.05, 23.31, 23.44, 23.12, 23.28, 23.56, 23.41, 23.67]
        for i in 0..<12 {
            let cny = [15_000.0, 20_000, 18_000, 20_000, 12_000, 20_000, 25_000, 20_000, 18_000, 20_000, 16_000, 20_000][i]
            let rate = rates[11 - i]
            let jpy = (cny * rate / 100).rounded() * 100
            let e = Exchange(date: day(i, 4 + (i % 3) * 5),
                             cnyAmount: cny, jpyAmount: jpy,
                             feeJPY: (cny * 0.25).rounded(),
                             quotedRate: (rate + 0.06 * 10).rounded() / 10,
                             note: i % 4 == 0 ? "生活费" : (i % 4 == 1 ? "还房贷" : ""))
            ins(e)
        }

        // MARK: 借款
        // 1) 房贷（招行，等额本息，还很久）
        let mortgage = Loan(name: "住房贷款", lender: "招商银行", principalCNY: 620_000,
                            monthlyCNY: 3_800, dueDay: 20, note: "首套，LPR−20BP")
        mortgage.startDate = cal.date(byAdding: .month, value: -75, to: now)!
        mortgage.method = RepayMethod.annuity.rawValue
        mortgage.annualRate = 4.1
        mortgage.termMonths = 240
        mortgage.remainingMonths = 165
        mortgage.balancePrincipal = 512_400
        mortgage.balanceCNY = 512_400
        mortgage.balanceDate = day(0, 1)
        mortgage.rateResetDate = cal.date(byAdding: .month, value: 1, to: now)!
        mortgage.uid = UUID().uuidString
        ins(mortgage)

        // 2) 微粒贷（日利率 0.05%，每月 2 号扣）
        let weili = Loan(name: "微粒贷", lender: "微众银行", principalCNY: 45_000,
                         monthlyCNY: 4_000, dueDay: 2, note: "日利率 0.05%")
        weili.startDate = cal.date(byAdding: .month, value: -8, to: now)!
        weili.method = RepayMethod.annuity.rawValue
        weili.annualRate = 18.25
        weili.termMonths = 12
        weili.remainingMonths = 4
        weili.balancePrincipal = 12_600
        weili.balanceCNY = 12_600
        weili.balanceDate = day(0, 1)
        weili.uid = UUID().uuidString
        ins(weili)

        // 3) 借呗（每月 7 号）
        let jiebei = Loan(name: "借呗", lender: "支付宝", principalCNY: 28_000,
                          monthlyCNY: 5_800, dueDay: 7, note: "日利率 0.03%")
        jiebei.startDate = cal.date(byAdding: .month, value: -6, to: now)!
        jiebei.method = RepayMethod.annuity.rawValue
        jiebei.annualRate = 10.95
        jiebei.termMonths = 6
        jiebei.remainingMonths = 2
        jiebei.balancePrincipal = 9_800
        jiebei.balanceCNY = 9_800
        jiebei.balanceDate = day(0, 1)
        jiebei.uid = UUID().uuidString
        ins(jiebei)

        // 4) 中银E贷（分三笔用款，先息后本，每月 25 号还利息）
        let cbe = Loan(name: "中银E贷", lender: "中国银行", principalCNY: 110_000,
                       monthlyCNY: 320, dueDay: 25, note: "先息后本，一年一还本")
        cbe.startDate = cal.date(byAdding: .month, value: -11, to: now)!
        cbe.method = RepayMethod.interestOnly.rawValue
        cbe.annualRate = 3.45
        cbe.termMonths = 12
        cbe.remainingMonths = 1
        cbe.balancePrincipal = 110_000
        cbe.balanceCNY = 110_316
        cbe.balanceDate = day(0, 1)
        cbe.uid = UUID().uuidString
        ins(cbe)
        let drawSpecs: [(Int, Double, String, Double)] = [
            (9, 50_000, "先息后本", 143.75), (7, 30_000, "先息后本", 86.25), (4, 30_000, "先息后本", 86.25),
        ]
        for (mAgo, amt, method, _) in drawSpecs {
            let d = LoanDraw(date: day(mAgo, 12), amountCNY: amt, loan: cbe)
            d.method = method
            d.annualRate = 3.45
            d.termMonths = 12
            d.periodsLeft = max(1, 12 - mAgo)
            d.paidPeriods = mAgo
            d.principalLeftCNY = amt
            d.nextDueDate = day(0, 25)
            d.uid = UUID().uuidString
            ins(d)
        }

        // 5) 已经还清的闪电贷（列表里标「已还清」）
        let flash = Loan(name: "闪电贷", lender: "招商银行", principalCNY: 88_000,
                         monthlyCNY: 0, dueDay: 6, note: "已结清，留个记录")
        flash.startDate = cal.date(byAdding: .month, value: -30, to: now)!
        flash.isClosed = true
        flash.method = RepayMethod.annuity.rawValue
        flash.annualRate = 6.8
        flash.termMonths = 36
        flash.uid = UUID().uuidString
        ins(flash)

        // MARK: 还款记录 + 还款计划
        /// 等额本息：某个月里本金和利息大致怎么分
        func split(_ total: Double, rate: Double, principalLeft: Double) -> (Double, Double) {
            let interest = (principalLeft * rate / 100 / 12 * 100).rounded() / 100
            return (max(0, (total - interest) * 100).rounded() / 100, min(interest, total))
        }
        func rep(_ loan: Loan, _ monthsAgo: Int, _ amount: Double, _ principalLeft: Double, note: String = "") {
            let r = Repayment(date: day(monthsAgo, loan.dueDay, 9), amountCNY: amount, note: note, loan: loan)
            let (p, i) = split(amount, rate: loan.annualRate, principalLeft: principalLeft)
            r.principalPart = p
            r.interestPart = i
            r.uid = UUID().uuidString
            ins(r)
        }
        for m in 1...9 {
            rep(mortgage, m, 3_800, 512_400 + Double(m) * 1_650)
            if m <= 8 { rep(weili, m, 4_000, 12_600 + Double(m) * 3_300) }
            if m <= 5 { rep(jiebei, m, 5_800, 9_800 + Double(m) * 4_500) }
        }
        // 中银E贷：每月 25 号只还利息，走真实还款记录
        for m in 1...9 {
            let r = Repayment(date: day(m, 25, 10), amountCNY: 316.25, note: "利息", loan: cbe)
            r.principalPart = 0
            r.interestPart = 316.25
            r.uid = UUID().uuidString
            ins(r)
        }
        // 本月已还的（12 月 2 号、7 号已经扣过）
        rep(weili, 0, 4_000, 12_600, note: "本月已扣")
        rep(jiebei, 0, 5_800, 9_800, note: "本月已扣")

        // 未来 6 期的计划
        for offset in 0..<6 {
            let planDay: (Date, Loan, Double) -> Void = { d, loan, amt in
                let due = LoanDue(date: d, amountCNY: amt, loan: loan)
                let (p, i) = split(amt, rate: loan.annualRate, principalLeft: loan.balancePrincipal > 0 ? loan.balancePrincipal : loan.principalCNY)
                due.principalPart = p
                due.interestPart = i
                due.uid = UUID().uuidString
                ins(due)
            }
            let base = cal.date(byAdding: .month, value: offset, to: cal.dateInterval(of: .month, for: now)!.start)!
            func on(_ d: Int) -> Date {
                let last = cal.range(of: .day, in: .month, for: base)!.count
                return cal.date(bySettingHour: 10, minute: 0, second: 0, of: cal.date(byAdding: .day, value: min(d, last) - 1, to: base)!)!
            }
            // 本月已经还过的两笔就不再列计划
            if offset > 0 {
                planDay(on(weili.dueDay), weili, 4_000)
                if offset < 2 { planDay(on(jiebei.dueDay), jiebei, 5_800) }
            }
            planDay(on(mortgage.dueDay), mortgage, 3_800)
            planDay(on(cbe.dueDay), cbe, 316.25)
        }

        // MARK: 信用卡（本月账单）
        let cards: [(String, String, Double, Int, Bool)] = [
            ("招商银行", "6225", 3_268.50, 12, false),
            ("中国银行", "8613", 1_024.18, 15, false),
            ("交通银行", "4409", 5_680.00, 23, false),
            ("中信银行", "7712", 2_145.30, 25, true),
        ]
        for (bank, last4, amount, dueDay, paid) in cards {
            let c = CreditCard(bank: bank, last4: last4, amountCNY: amount, dueDate: day(0, dueDay), note: "")
            c.isPaid = paid
            c.paidDate = paid ? day(0, 5) : .distantPast
            c.source = "shot"
            c.uid = UUID().uuidString
            ins(c)
        }

        // MARK: 记账（日元）
        // 每月固定的几项（同一个 seriesID，界面上是「每月固定」）
        let fixed: [(String, String, String, Double, Int)] = [
            ("房租", "房租", "家賃", 85_000, 27),
            ("水电网费", "水电网费", "電気・ガス・水道", 13_400, 15),
            ("话费", "话费", "携帯・ネット", 6_980, 8),
            ("保险税费", "保险税费", "国民健康保険", 4_200, 20),
        ]
        for (cat, _, memo, amount, d) in fixed {
            let series = "demo-series-" + cat
            for m in 0..<12 {
                let e = LedgerEntry(date: day(m, d, 20), amount: amount, currency: "JPY", kind: 0,
                                    category: cat, account: "楽天銀行", memo: memo)
                e.seriesID = series
                e.uid = UUID().uuidString
                ins(e)
            }
        }
        // 工资
        for m in 0..<12 {
            let e = LedgerEntry(date: day(m, 25, 9), amount: 286_000 + Double((m % 3) * 4_000), currency: "JPY",
                                kind: 1, category: "工资", account: "三菱UFJ", memo: "給与")
            e.uid = UUID().uuidString
            ins(e)
        }
        // 日常开销：最近 100 天，每天 0~3 笔，看起来像真人记的
        let daily: [(String, String, Double, Double, [String])] = [
            ("餐饮", "餐饮", 750, 2_200, ["ランチ", "晩ごはん", "社食", "牛丼", "ラーメン", "定食"]),
            ("超市购物", "超市购物", 1_800, 6_500, ["スーパー", "イオン", "ライフ", "業務スーパー", "コンビニ"]),
            ("咖啡饮料", "咖啡饮料", 380, 720, ["コーヒー", "ドトール", "スタバ", "自販機"]),
            ("交通", "交通", 210, 1_200, ["電車", "バス", "タクシー", "定期券"]),
            ("日用品", "日用品", 500, 3_200, ["ドラッグストア", "洗剤", "ティッシュ", "100均"]),
        ]
        var seed: UInt64 = 20_261_208
        func rnd() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) % 1000) / 1000
        }
        for back in 0..<100 {
            let d = cal.date(byAdding: .day, value: -back, to: now)!
            let count = back % 5 == 0 ? 0 : (back % 3 == 0 ? 2 : 1)
            for k in 0..<count {
                let t = daily[Int(rnd() * Double(daily.count)) % daily.count]
                let amount = ((t.2 + rnd() * (t.3 - t.2)) / 10).rounded() * 10
                let memo = t.4[Int(rnd() * Double(t.4.count)) % t.4.count]
                let e = LedgerEntry(date: cal.date(bySettingHour: 8 + k * 6, minute: Int(rnd() * 50), second: 0, of: d)!,
                                    amount: amount, currency: "JPY", kind: 0, category: t.0,
                                    account: rnd() > 0.6 ? "現金" : "楽天カード", memo: memo)
                e.uid = UUID().uuidString
                ins(e)
            }
        }

        // MARK: 持仓
        let fx = 156.8   // 1 美元 ≈ 156.8 日元
        let holdings: [(String, String, String, String, Double, Double, Double, Double)] = [
            // code, name, market, account, shares, avgCost, price, prevPrice
            ("7203", "トヨタ自動車", "JP", "特定", 100, 2_845, 3_212, 3_188),
            ("6758", "ソニーグループ", "JP", "特定", 50, 3_180, 3_694, 3_712),
            ("8306", "三菱UFJフィナンシャル・グループ", "JP", "NISA成長投資枠", 300, 1_518, 1_862, 1_848),
            ("8058", "三菱商事", "JP", "特定", 100, 2_780, 3_124, 3_098),
            ("9432", "日本電信電話", "JP", "特定", 400, 152, 158, 157),
            ("3382", "セブン＆アイ・ホールディングス", "JP", "NISA成長投資枠", 200, 2_050, 2_246, 2_231),
            ("AAPL", "Apple", "US", "特定", 20, 205.6, 246.8, 244.1),
            ("VOO", "Vanguard S&P 500 ETF", "US", "NISA成長投資枠", 8, 481.2, 566.4, 563.9),
        ]
        for (code, name, market, account, shares, avg, price, prev) in holdings {
            let s = Stock(code: code, name: name, market: market, currency: market == "US" ? "USD" : "JPY")
            s.account = account
            s.shares = shares
            s.avgCost = avg
            s.price = price
            s.prevPrice = prev
            s.fxRate = market == "US" ? fx : 0
            s.snapshotDate = day(0, 5) < now ? day(0, 5) : now
            s.uid = UUID().uuidString
            s.codeKey = code
            ins(s)
        }
        // 投资信托（口数 × 0.0001 才是单位数）
        let fund = Stock(code: "", name: "eMAXIS Slim 米国株式（S&P500）", market: "FUND")
        fund.account = "NISAつみたて投資枠"
        fund.currency = "JPY"
        fund.shares = 1_860_000
        fund.avgCost = 12_420
        fund.price = 15_870
        fund.prevPrice = 15_810
        fund.snapshotDate = day(0, 5)
        fund.codeKey = "FUND-SP500"
        fund.uid = UUID().uuidString
        ins(fund)

        // MARK: 持仓快照（近 8 个月，走势图用）
        let totals: [(Double, Double, Double)] = [
            // 市值, 成本, 当日涨跌
            (2_980_000, 2_640_000, 12_400), (3_120_000, 2_690_000, -8_600),
            (3_045_000, 2_710_000, 6_200), (3_260_000, 2_760_000, 15_800),
            (3_410_000, 2_800_000, -4_100), (3_385_000, 2_820_000, 7_900),
            (3_520_000, 2_860_000, 18_200), (3_614_000, 2_900_000, 9_400),
        ]
        for (i, t) in totals.enumerated() {
            let snap = StockSnapshot(date: day(7 - i, 28, 18))
            snap.totalValueJPY = t.0
            snap.totalCostJPY = t.1
            snap.totalPnlJPY = t.0 - t.1
            snap.dayChangeJPY = t.2
            snap.uid = UUID().uuidString
            ins(snap)
            let lineSpecs: [(String, String, Double)] = [
                ("7203", "トヨタ自動車", 0.22), ("6758", "ソニーグループ", 0.16),
                ("8306", "三菱UFJ", 0.15), ("8058", "三菱商事", 0.11),
                ("AAPL", "Apple", 0.14), ("VOO", "Vanguard S&P 500 ETF", 0.12),
                ("FUND-SP500", "eMAXIS Slim 米国株式", 0.10),
            ]
            for (code, name, share) in lineSpecs {
                let l = StockSnapshotLine(codeKey: code, name: name, valueJPY: (t.0 * share).rounded(),
                                          pnlJPY: ((t.0 - t.1) * share).rounded())
                l.snapshot = snap
                l.uid = UUID().uuidString
                ins(l)
            }
        }

        // MARK: 配当金
        let divs: [(String, String, Int, Double, Double)] = [
            ("7203", "トヨタ自動車", 9, 90, 100), ("8306", "三菱UFJ", 9, 30, 300),
            ("8058", "三菱商事", 9, 100, 100), ("9432", "日本電信電話", 9, 52, 400),
            ("7203", "トヨタ自動車", 3, 90, 100), ("8306", "三菱UFJ", 3, 30, 300),
            ("AAPL", "Apple", 4, 0.25, 20), ("VOO", "Vanguard S&P 500 ETF", 6, 1.74, 8),
        ]
        for (code, name, mAgo, per, shares) in divs {
            let d = Dividend(codeKey: code, name: name, recordDate: day(mAgo, 27), perShare: per, shares: shares)
            d.amountJPY = per * shares
            d.grossJPY = d.amountJPY * (code == "AAPL" ? fx : 1)
            d.taxJPY = (d.grossJPY * 0.15315 * 100).rounded() / 100
            d.netJPY = d.grossJPY - d.taxJPY
            d.payDate = day(max(0, mAgo - 1), 12)
            d.status = mAgo == 0 ? 0 : 2
            d.uid = UUID().uuidString
            ins(d)
        }

        // MARK: 已实现损益
        let sells: [(String, String, Int, Double, Double, Double)] = [
            // code, name, mAgo, quantity, 取得金額, 損益
            ("7267", "本田技研工業", 10, 100, 158_000, 21_400),
            ("9984", "ソフトバンクグループ", 8, 50, 412_000, -36_800),
            ("KO", "Coca-Cola", 7, 30, 264_000, 18_900),
            ("6954", "ファナック", 5, 100, 385_000, 42_600),
            ("7974", "任天堂", 4, 20, 158_000, -12_400),
            ("MSFT", "Microsoft", 3, 10, 623_000, 31_200),
            ("4502", "武田薬品工業", 2, 100, 428_000, 9_800),
            ("VOO", "Vanguard S&P 500 ETF", 1, 2, 172_000, 8_600),
        ]
        for (code, name, mAgo, qty, cost, profit) in sells {
            let market = ["KO", "MSFT", "VOO"].contains(code) ? "US" : "JP"
            let r = RealizedPL(tradeDate: day(mAgo, 18), code: code, name: name, market: market,
                               side: 1, quantity: qty, profitJPY: profit)
            r.settleDate = day(mAgo, 20)
            r.account = "特定"
            r.currency = market == "US" ? "USD" : "JPY"
            r.amountJPY = cost + profit
            r.costJPY = cost
            r.fxRate = market == "US" ? fx : 0
            r.codeKey = code
            r.uid = UUID().uuidString
            ins(r)
        }

        // MARK: 入金 / 出金
        for (mAgo, amount, note) in [(11, 500_000.0, "国内から入金"), (6, 300_000.0, "ボーナス入金"), (2, -120_000.0, "生活費へ")] {
            let c = CashFlow(date: day(mAgo, 10), amountJPY: amount, note: note)
            c.uid = UUID().uuidString
            ins(c)
        }

        try? ctx.save()

        // 打印一下结果，方便确认
        let counts: [(String, Int)] = [
            ("兑换", (try? ctx.fetchCount(FetchDescriptor<Exchange>())) ?? 0),
            ("借款", (try? ctx.fetchCount(FetchDescriptor<Loan>())) ?? 0),
            ("用款明细", (try? ctx.fetchCount(FetchDescriptor<LoanDraw>())) ?? 0),
            ("还款", (try? ctx.fetchCount(FetchDescriptor<Repayment>())) ?? 0),
            ("还款计划", (try? ctx.fetchCount(FetchDescriptor<LoanDue>())) ?? 0),
            ("信用卡", (try? ctx.fetchCount(FetchDescriptor<CreditCard>())) ?? 0),
            ("记账", (try? ctx.fetchCount(FetchDescriptor<LedgerEntry>())) ?? 0),
            ("股票", (try? ctx.fetchCount(FetchDescriptor<Stock>())) ?? 0),
            ("快照", (try? ctx.fetchCount(FetchDescriptor<StockSnapshot>())) ?? 0),
            ("配当", (try? ctx.fetchCount(FetchDescriptor<Dividend>())) ?? 0),
            ("已实现", (try? ctx.fetchCount(FetchDescriptor<RealizedPL>())) ?? 0),
            ("入出金", (try? ctx.fetchCount(FetchDescriptor<CashFlow>())) ?? 0),
        ]
        print("DEMO " + counts.map { "\($0.0) \($0.1)" }.joined(separator: " · "))
    }

    /// 清空整个库（只在调试的 demo 库里用）
    private static func wipe(_ ctx: ModelContext) {
        func del<T: PersistentModel>(_ t: T.Type) {
            let all = (try? ctx.fetch(FetchDescriptor<T>())) ?? []
            for o in all { ctx.delete(o) }
        }
        del(StockSnapshotLine.self); del(StockSnapshot.self); del(Stock.self)
        del(Repayment.self); del(LoanDue.self); del(LoanDraw.self); del(Loan.self)
        del(CreditCard.self); del(Exchange.self); del(LedgerEntry.self)
        del(Dividend.self); del(RealizedPL.self); del(CashFlow.self); del(Tombstone.self)
        try? ctx.save()
    }
}
#endif
