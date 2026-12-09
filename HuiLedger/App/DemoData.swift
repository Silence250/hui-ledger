#if DEBUG
import Foundation
import SwiftData

/// 仅调试版：`-testDemoData YES` 造一套「像真人在用」的数据，用来拍 App Store 截图。
///
/// 用法：
///   `-debugStore demo -testDemoData YES`（单独的空库，不碰真实数据）
///   `-testDemoData YES -demoIntoReal YES`（先清空当前库，再灌演示数据）
///
/// 会先把当前库清空。数据都是相对今天往前推的，什么时候跑都呈现「最近一年」的样子。
@MainActor
enum DemoData {
    static func runIfRequested(context ctx: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDemoData") else { return }
        // 保护：往真实库里灌必须显式加 -demoIntoReal YES（上架截图时用）
        let intoReal = UserDefaults.standard.bool(forKey: "demoIntoReal")
        let isDemoStore = UserDefaults.standard.string(forKey: "debugStore") != nil
        guard isDemoStore || intoReal else {
            print("DEMO 跳过：真实库要用 -demoIntoReal YES 才会灌演示数据")
            return
        }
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
        /// 接下来第 n 个月的某一天（0 = 本月）
        func nextDay(_ monthsAhead: Int, _ d: Int, _ hour: Int = 10) -> Date {
            let base = cal.date(byAdding: .month, value: monthsAhead, to: cal.dateInterval(of: .month, for: now)!.start)!
            let last = cal.range(of: .day, in: .month, for: base)!.count
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: min(d, last) - 1, to: base)!)!
        }
        /// 这个月的还款日如果已经过了，就顺延到下个月（保证「下一期」总是未来）
        func upcoming(_ d: Int, _ hour: Int = 10) -> Date {
            let thisMonth = cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: d - 1, to: cal.dateInterval(of: .month, for: now)!.start)!)!
            return thisMonth > now ? thisMonth : nextDay(1, d, hour)
        }
        @discardableResult
        func ins<T: PersistentModel>(_ v: T) -> T { ctx.insert(v); return v }
        // 演示数据要跟着界面语言走：中文用国内的产品名，日语 / 英语用当地常见的
        let lang: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: L10n.storageKey) ?? "") ?? .ja
        func t(_ zh: String, _ ja: String, _ en: String) -> String {
            switch lang {
            case .zh: return zh
            case .ja: return ja
            case .en: return en
            }
        }
        /// 随机数（固定种子，每次跑同一套数；想换一套就改种子）
        var seed: UInt64 = UInt64(UserDefaults.standard.integer(forKey: "demoSeed") == 0 ? 20_261_208 : UserDefaults.standard.integer(forKey: "demoSeed"))
        func rnd() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) % 1000) / 1000
        }
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        func jitter(_ base: Double, _ pct: Double) -> Double {
            ((base * (1 + (rnd() - 0.5) * pct)) / 10).rounded() * 10
        }

        // MARK: 兑换（人民币 → 日元）
        // 每月从国内换生活费过来；汇率一年里在 22.6 ~ 23.8 之间波动
        let rates: [Double] = [22.62, 22.94, 23.18, 22.87, 23.05, 23.31, 23.44, 23.12, 23.28, 23.56, 23.41, 23.67]
        for i in 0..<12 {
            let cny = jitter([15_000.0, 20_000, 18_000, 20_000, 12_000, 20_000, 25_000, 20_000, 18_000, 20_000, 16_000, 20_000][i], 0.12)
            let rate = rates[11 - i]
            let jpy = (cny * rate / 100).rounded() * 100
            let e = Exchange(date: day(i, 4 + (i % 3) * 5),
                             cnyAmount: cny, jpyAmount: jpy,
                             feeJPY: (cny * 0.25).rounded(),
                             quotedRate: (rate + 0.06 * 10).rounded() / 10,
                             note: i % 4 == 0 ? "生活费" : (i % 4 == 1 ? "还房贷" : ""))
            ins(e)
        }
        // 这小半年还额外换过几笔（年终奖寄回国、帮朋友代付）
        for (mAgo, cny, note) in [(7, 8_000.0, "给家里"), (5, 6_500.0, "代付"), (2, 9_000.0, "年终奖寄回")] {
            let rate = rates[min(11, 11 - mAgo)] - 0.05
            let e = Exchange(date: day(mAgo, 22),
                             cnyAmount: cny, jpyAmount: (cny * rate / 100).rounded() * 100,
                             feeJPY: (cny * 0.25).rounded(), quotedRate: rate, note: note)
            ins(e)
        }

        // MARK: 借款 1｜住房贷款（等额本息，银行给了完整还款计划）
        let mortgage = Loan(name: t("住房贷款", "住宅ローン", "Home Mortgage"),
                            lender: t("招商银行", "三井住友銀行", "Chase"),
                            principalCNY: 1_180_000,
                            monthlyCNY: 6_633, dueDay: 20,
                            note: t("首套，LPR−30BP", "変動金利・元利均等返済", "30-yr fixed, autopay"))
        mortgage.startDate = cal.date(byAdding: .month, value: -97, to: now)!
        mortgage.method = RepayMethod.annuity.rawValue
        mortgage.annualRate = 3.15
        mortgage.termMonths = 240
        mortgage.remainingMonths = 144
        let mortgageLeft = 794_529.0
        mortgage.balancePrincipal = mortgageLeft
        mortgage.balanceCNY = mortgageLeft
        mortgage.balanceDate = day(0, 1)
        mortgage.rateResetDate = cal.date(byAdding: .month, value: 1, to: now)!
        mortgage.uid = UUID().uuidString
        ins(mortgage)

        // 房贷剩下的 144 期计划（本金 + 利息逐期拆分，和银行给的表格一样）
        let mr = mortgage.annualRate / 1200
        let mPay = LoanDraw.annuityPayment(principal: 1_180_000, monthlyRate: mr, periods: 240)
        do {
            let planStart = upcoming(20)
            var bal = mortgageLeft
            for i in 0..<144 {
                let interest = r2(bal * mr)
                var principal = r2(mPay - interest)
                if i == 143 { principal = r2(bal) }
                let amount = r2(principal + interest)
                let due = LoanDue(date: cal.date(byAdding: .month, value: i, to: planStart)!, amountCNY: amount, loan: mortgage)
                due.principalPart = principal
                due.interestPart = interest
                due.uid = UUID().uuidString
                ins(due)
                bal = max(0, bal - principal)
            }
        }
        // 房贷本身只有一笔（和真实截图一样由明细承载，才能把「剩余利息」算进还剩）
        let mortgageDraw = LoanDraw(date: mortgage.startDate, amountCNY: 1_180_000, loan: mortgage)
        mortgageDraw.method = RepayMethod.annuity.canonical
        mortgageDraw.annualRate = 3.15
        mortgageDraw.termMonths = 240
        mortgageDraw.paidPeriods = 96
        mortgageDraw.periodsLeft = 144
        mortgageDraw.principalLeftCNY = mortgageLeft
        mortgageDraw.nextDueDate = upcoming(20)
        mortgageDraw.updatedAt = day(0, 1, 21)
        mortgageDraw.uid = UUID().uuidString
        ins(mortgageDraw)

        // 房贷已还的 96 期（从头按月模拟一遍，累计已还/已还本金才和剩下的一致）
        do {
            var bal = 1_180_000.0
            for i in 1...96 {
                let interest = r2(bal * mr)
                let principal = r2(mPay - interest)
                let r = Repayment(date: nextDay(-(97 - i), 20, 9), amountCNY: r2(principal + interest), note: "", loan: mortgage)
                r.interestPart = interest
                r.principalPart = principal
                r.uid = UUID().uuidString
                ins(r)
                bal = max(0, bal - principal)
            }
        }

        // MARK: 借款 2｜微粒贷（等额本息，一笔一次，每月 2 号扣）
        let weili = Loan(name: t("微粒贷", "カードローン", "Personal Loan"),
                         lender: t("微众银行", "楽天銀行", "SoFi"),
                         principalCNY: 48_600,
                         monthlyCNY: 4_260, dueDay: 2,
                         note: t("日利率 0.04%", "金利 14.6%・毎月自動引き落とし", "14.6% APR, autopay"))
        weili.startDate = cal.date(byAdding: .month, value: -10, to: now)!
        weili.method = RepayMethod.none.rawValue
        weili.annualRate = 14.6
        weili.uid = UUID().uuidString
        ins(weili)
        // 12 笔用款：金额、借了几个月前、总期数
        let weiliDraws: [(Double, Int, Int)] = [
            (8_000, 10, 12), (6_000, 9, 12), (5_000, 7, 12), (4_500, 6, 18), (3_000, 5, 12),
            (7_000, 4, 12), (2_500, 3, 12), (4_000, 3, 18), (3_500, 2, 12), (2_100, 1, 12),
            (1_800, 1, 12), (1_200, 0, 12),
        ]
        for (amt, mAgo, term) in weiliDraws {
            let paid = min(mAgo, term)
            let d = LoanDraw(date: day(mAgo, 3 + Int(rnd() * 20)), amountCNY: amt, loan: weili)
            d.method = RepayMethod.annuity.canonical
            d.annualRate = 14.6
            d.termMonths = term
            d.paidPeriods = paid
            d.periodsLeft = max(0, term - paid)
            d.principalLeftCNY = r2(amt * Double(max(0, term - paid)) / Double(term))
            d.nextDueDate = upcoming(2)
            d.updatedAt = day(0, 1, 21)
            d.uid = UUID().uuidString
            ins(d)
        }
        // 微粒贷：每笔用款每个月各扣一笔（平台是逐笔扣的，记录条数多、按月汇总看着才真实）
        for (amt, mAgo, term) in weiliDraws {
            let paid = min(mAgo, term)
            guard paid > 0 else { continue }
            let r0 = weili.annualRate / 1200
            let pay = LoanDraw.annuityPayment(principal: amt, monthlyRate: r0, periods: term)
            var bal = amt
            for k in 1...paid {
                let interest = r2(bal * r0)
                let principalPart = r2(pay - interest)
                let r = Repayment(date: day(paid - k + 1, 2, 8), amountCNY: r2(principalPart + interest), note: "", loan: weili)
                r.interestPart = interest
                r.principalPart = principalPart
                r.uid = UUID().uuidString
                ins(r)
                bal = max(0, bal - principalPart)
            }
        }

        // MARK: 借款 3｜借呗（先息后本：每月只还利息，本金不动，每月 7 号）
        let jiebei = Loan(name: t("借呗", "フリーローン", "Home Equity Line"),
                          lender: t("支付宝", "プロミス", "Figure"),
                          principalCNY: 32_000,
                          monthlyCNY: 396, dueDay: 7,
                          note: t("先息后本，日利率 0.03%", "利息のみ返済・元金は据え置き", "interest-only draw period"))
        jiebei.startDate = cal.date(byAdding: .month, value: -9, to: now)!
        jiebei.method = RepayMethod.interestOnly.rawValue
        jiebei.annualRate = 10.95
        jiebei.uid = UUID().uuidString
        ins(jiebei)
        let jiebeiDraws: [(Double, Int, Int)] = [
            (9_000, 9, 12), (5_000, 7, 12), (4_000, 6, 12), (3_500, 5, 12), (3_000, 4, 12),
            (2_500, 3, 12), (2_000, 2, 12), (1_500, 1, 12), (1_500, 1, 12),
        ]
        for (amt, mAgo, term) in jiebeiDraws {
            let paid = min(mAgo, term)
            let left = term - paid
            let d = LoanDraw(date: day(mAgo, 5 + Int(rnd() * 22)), amountCNY: amt, loan: jiebei)
            d.method = RepayMethod.interestOnly.canonical
            d.annualRate = 10.95
            d.termMonths = term
            d.paidPeriods = paid
            d.periodsLeft = max(0, left)
            d.principalLeftCNY = amt                     // 先息后本：本金一直不变
            d.interestLeftCNY = r2(amt * 10.95 / 1200 * Double(left))
            d.nextDueDate = upcoming(7)
            d.updatedAt = day(0, 5, 21)                  // 本月 5 号截的图：7 号之前
            d.uid = UUID().uuidString
            ins(d)
        }
        // 借呗每月 7 号只还利息
        for m in 1...9 {
            let r = Repayment(date: day(m, 7, 8), amountCNY: jitter(280, 0.5), note: "利息", loan: jiebei)
            r.principalPart = 0
            r.interestPart = r.amountCNY
            r.uid = UUID().uuidString
            ins(r)
        }

        // MARK: 借款 4｜中银E贷（3 笔先息后本 + 2 笔等额本金，每月 25 号）
        let cbe = Loan(name: t("中银E贷", "教育ローン", "Student Loan"),
                       lender: t("中国银行", "日本政策金融公庫", "Sallie Mae"),
                       principalCNY: 165_000,
                       monthlyCNY: 780, dueDay: 25,
                       note: t("先息后本 + 等额本金，一年一还本", "在学中は利息のみ・卒業後は元金均等", "interest-only in school, then equal principal"))
        cbe.startDate = cal.date(byAdding: .month, value: -13, to: now)!
        cbe.method = RepayMethod.none.rawValue
        cbe.annualRate = 3.45
        cbe.uid = UUID().uuidString
        ins(cbe)
        // 金额、借了几个月前、总期数、方式
        let cbeDraws: [(Double, Int, Int, RepayMethod)] = [
            (50_000, 13, 12, .interestOnly),
            (30_000, 10, 12, .interestOnly),
            (25_000, 8, 12, .interestOnly),
            (40_000, 6, 24, .equalPrincipal),
            (20_000, 3, 24, .equalPrincipal),
        ]
        for (amt, mAgo, term, method) in cbeDraws {
            let paid = min(mAgo, term)
            let left = term - paid
            let d = LoanDraw(date: day(mAgo, 8 + Int(rnd() * 15)), amountCNY: amt, loan: cbe)
            d.method = method.canonical
            d.annualRate = 3.45
            d.termMonths = term
            d.paidPeriods = paid
            d.periodsLeft = max(0, left)
            let rate = 3.45 / 1200
            switch method {
            case .interestOnly:
                d.principalLeftCNY = amt
                d.interestLeftCNY = r2(amt * rate * Double(left))
            case .equalPrincipal:
                let per = amt / Double(term)
                let leftPrincipal = r2(per * Double(left))
                d.principalLeftCNY = leftPrincipal
                d.interestLeftCNY = r2(rate * per * Double(left) * Double(left + 1) / 2)
            default:
                d.principalLeftCNY = amt
            }
            d.nextDueDate = upcoming(25)
            d.updatedAt = day(0, 3, 21)
            d.uid = UUID().uuidString
            ins(d)
        }
        // 中银E贷 每月 25 号：先息后本的只还利息，等额本金的连本带息
        for m in 1...12 {
            let interest = jitter(320, 0.25)
            let r = Repayment(date: day(m, 25, 10), amountCNY: m <= 6 ? interest : interest + 2_500, note: m <= 6 ? "利息" : "", loan: cbe)
            r.interestPart = interest
            r.principalPart = m <= 6 ? 0 : r2(r.amountCNY - interest)
            r.uid = UUID().uuidString
            ins(r)
        }

        // MARK: 借款 5｜已经还清的闪电贷（列表里标「已还清」）
        let flash = Loan(name: t("闪电贷", "自動車ローン", "Auto Loan"),
                         lender: t("招商银行", "トヨタファイナンス", "Toyota Financial"),
                         principalCNY: 88_000,
                         monthlyCNY: 0, dueDay: 6,
                         note: t("已结清，留个记录", "完済済み・記録用", "paid off, kept for records"))
        flash.startDate = cal.date(byAdding: .month, value: -34, to: now)!
        flash.isClosed = true
        flash.method = RepayMethod.annuity.rawValue
        flash.annualRate = 6.8
        flash.termMonths = 36
        flash.uid = UUID().uuidString
        ins(flash)
        // 闪电贷以前每月还的（36 期已还完，留 24 条记录）
        do {
            let r0 = flash.annualRate / 1200
            let pay = LoanDraw.annuityPayment(principal: 88_000, monthlyRate: r0, periods: 36)
            var bal = 88_000.0
            for k in 1...36 {
                let interest = r2(bal * r0)
                var principalPart = r2(pay - interest)
                if k == 36 { principalPart = r2(bal) }
                let r = Repayment(date: day(37 - k, 6, 9), amountCNY: r2(principalPart + interest), note: "", loan: flash)
                r.interestPart = interest
                r.principalPart = principalPart
                r.uid = UUID().uuidString
                ins(r)
                bal = max(0, bal - principalPart)
            }
        }

        // MARK: 信用卡（本期账单）
        let cards: [(String, String, Double, Int, Bool)] = [
            (t("招商银行", "三井住友カード", "Chase"), "6225", 3_268.50, 12, false),
            (t("中国银行", "楽天カード", "American Express"), "8613", 1_024.18, 15, false),
            (t("交通银行", "JCBカード", "Citi"), "4409", 5_680.00, 23, false),
            (t("中信银行", "エポスカード", "Capital One"), "7712", 2_145.30, 25, true),
            (t("光大银行", "三菱UFJカード", "Discover"), "0918", 892.60, 26, false),
        ]
        for (bank, last4, amount, dueDay, paid) in cards {
            let c = CreditCard(bank: bank, last4: last4, amountCNY: amount, dueDate: nextDay(0, dueDay), note: "")
            c.isPaid = paid
            c.paidDate = paid ? day(0, 5) : .distantPast
            c.source = "shot"
            c.uid = UUID().uuidString
            ins(c)
        }

        // MARK: 记账（日元）
        // 每月固定的几项（同一个 seriesID，界面上是「每月固定」）
        let fixed: [(String, String, Double, Int)] = [
            (t("房租", "家賃", "Rent"), "家賃", 85_000, 27),
            (t("水电网费", "水道光熱費", "Utilities"), "電気・ガス・水道", 13_400, 15),
            (t("话费", "通信費", "Phone & Internet"), "携帯・ネット", 6_980, 8),
            (t("保险税费", "社会保険", "Insurance"), "国民健康保険", 4_200, 20),
            (t("订阅", "サブスク", "Subscriptions"), "サブスク（Netflix など）", 2_180, 5),
        ]
        for (cat, memo, amount, d) in fixed {
            let series = "demo-series-" + cat
            for m in 0..<12 {
                let e = LedgerEntry(date: day(m, d, 20), amount: jitter(amount, 0.06), currency: "JPY", kind: 0,
                                    category: cat, account: "楽天銀行", memo: memo)
                e.seriesID = series
                e.uid = UUID().uuidString
                ins(e)
            }
        }
        // 工资（每月 25 号到账，有点波动）
        for m in 0..<12 {
            let e = LedgerEntry(date: day(m, 25, 9), amount: 286_000 + Double((m % 3) * 4_000) + jitter(0, 300),
                                currency: "JPY", kind: 1, category: t("工资", "給与", "Salary"), account: "三菱UFJ", memo: "給与")
            e.uid = UUID().uuidString
            ins(e)
        }
        // 奖金（6 月和 12 月）
        for m in [6, 0] {
            let e = LedgerEntry(date: day(m, 10, 9), amount: m == 0 ? 428_000 : 396_000, currency: "JPY",
                                kind: 1, category: t("奖金", "賞与", "Bonus"), account: "三菱UFJ", memo: "賞与")
            e.uid = UUID().uuidString
            ins(e)
        }
        // 日常开销：最近 200 天，每天 0~3 笔，看起来像真人记的
        let daily: [(String, Double, Double, [String])] = [
            (t("餐饮", "外食", "Dining"), 750, 2_200, ["ランチ", "晩ごはん", "社食", "牛丼", "ラーメン", "定食", "回転寿司"]),
            (t("超市购物", "スーパー", "Groceries"), 1_800, 6_500, ["スーパー", "イオン", "ライフ", "業務スーパー", "コンビニ", "成城石井"]),
            (t("咖啡饮料", "カフェ", "Coffee"), 380, 720, ["コーヒー", "ドトール", "スタバ", "自販機", "タリーズ"]),
            (t("交通", "交通費", "Transport"), 210, 1_200, ["電車", "バス", "タクシー", "定期券", "新幹線"]),
            (t("日用品", "日用品", "Household"), 500, 3_200, ["ドラッグストア", "洗剤", "ティッシュ", "100均", "マスク"]),
            (t("娱乐", "娯楽", "Entertainment"), 1_200, 5_800, ["映画", "カラオケ", "ゲーム", "書籍", "ライブ"]),
            (t("医疗", "医療", "Health"), 700, 3_000, ["内科", "薬局", "歯科", "人間ドック"]),
        ]
        for back in 0..<365 {
            let d = cal.date(byAdding: .day, value: -back, to: now)!
            let count = back % 9 == 0 ? 0 : (back % 3 == 0 ? 3 : (back % 2 == 0 ? 2 : 1))
            for k in 0..<count {
                let t = daily[Int(rnd() * Double(daily.count)) % daily.count]
                let amount = ((t.1 + rnd() * (t.2 - t.1)) / 10).rounded() * 10
                let memo = t.3[Int(rnd() * Double(t.3.count)) % t.3.count]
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
            ("9983", "ファーストリテイリング", "JP", "特定", 10, 45_200, 52_180, 51_640),
            ("7974", "任天堂", "JP", "NISA成長投資枠", 60, 8_450, 9_720, 9_810),
            ("8316", "三井住友フィナンシャルグループ", "JP", "特定", 100, 2_960, 3_548, 3_521),
            ("AAPL", "Apple", "US", "特定", 20, 205.6, 246.8, 244.1),
            ("MSFT", "Microsoft", "US", "特定", 8, 412.3, 468.9, 471.2),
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

        // MARK: 持仓快照（近 10 个月，走势图用）
        let totals: [(Double, Double, Double)] = [
            // 市值, 成本, 当日涨跌
            (2_845_000, 2_610_000, -6_400), (2_980_000, 2_640_000, 12_400),
            (3_120_000, 2_690_000, -8_600), (3_045_000, 2_710_000, 6_200),
            (3_260_000, 2_760_000, 15_800), (3_410_000, 2_800_000, -4_100),
            (3_385_000, 2_820_000, 7_900), (3_520_000, 2_860_000, 18_200),
            (3_468_000, 2_880_000, -11_300), (3_614_000, 2_900_000, 9_400),
        ]
        for (i, t) in totals.enumerated() {
            let snap = StockSnapshot(date: day(9 - i, 28, 18))
            snap.totalValueJPY = t.0
            snap.totalCostJPY = t.1
            snap.totalPnlJPY = t.0 - t.1
            snap.dayChangeJPY = t.2
            snap.uid = UUID().uuidString
            ins(snap)
            let lineSpecs: [(String, String, Double)] = [
                ("7203", "トヨタ自動車", 0.11), ("6758", "ソニーグループ", 0.08),
                ("8306", "三菱UFJ", 0.15), ("8058", "三菱商事", 0.09),
                ("9432", "日本電信電話", 0.06), ("3382", "セブン＆アイ", 0.07),
                ("9983", "ファーストリテイリング", 0.09), ("7974", "任天堂", 0.08),
                ("AAPL", "Apple", 0.07), ("MSFT", "Microsoft", 0.05),
                ("VOO", "Vanguard S&P 500 ETF", 0.06), ("FUND-SP500", "eMAXIS Slim 米国株式", 0.09),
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
            ("9983", "ファーストリテイリング", 8, 400, 10), ("8316", "三井住友FG", 9, 90, 100),
            ("7203", "トヨタ自動車", 3, 90, 100), ("8306", "三菱UFJ", 3, 30, 300),
            ("7974", "任天堂", 3, 120, 60), ("AAPL", "Apple", 4, 0.25, 20),
            ("MSFT", "Microsoft", 4, 0.83, 8), ("VOO", "Vanguard S&P 500 ETF", 6, 1.74, 8),
        ]
        for (code, name, mAgo, per, shares) in divs {
            let d = Dividend(codeKey: code, name: name, recordDate: day(mAgo, 27), perShare: per, shares: shares)
            d.amountJPY = per * shares
            d.grossJPY = d.amountJPY * (["AAPL", "MSFT", "VOO"].contains(code) ? fx : 1)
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
            ("7267", "本田技研工業", 11, 100, 158_000, 21_400),
            ("9984", "ソフトバンクグループ", 10, 50, 412_000, -36_800),
            ("KO", "Coca-Cola", 9, 30, 264_000, 18_900),
            ("6954", "ファナック", 8, 100, 385_000, 42_600),
            ("7974", "任天堂", 7, 20, 158_000, -12_400),
            ("MSFT", "Microsoft", 6, 10, 623_000, 31_200),
            ("4502", "武田薬品工業", 5, 100, 428_000, 9_800),
            ("VOO", "Vanguard S&P 500 ETF", 4, 2, 172_000, 8_600),
            ("6758", "ソニーグループ", 3, 30, 96_500, 14_200),
            ("8306", "三菱UFJ", 2, 200, 302_000, 26_400),
            ("AAPL", "Apple", 1, 10, 315_000, 21_800),
            ("7203", "トヨタ自動車", 1, 100, 268_000, -4_600),
        ]
        for (code, name, mAgo, qty, cost, profit) in sells {
            let market = ["KO", "MSFT", "VOO", "AAPL"].contains(code) ? "US" : "JP"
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

        // 借款口径自检：还剩 = 未还本金 + 剩余利息
        func f(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
        let loans = (try? ctx.fetch(FetchDescriptor<Loan>())) ?? []
        for l in loans {
            print("DEMO   [\(l.name)] 借入 \(f(l.borrowedCNY)) 已还 \(f(l.paidCNY)) 还剩 \(f(l.remainingCNY)) = 本金 \(f(l.drawsPrincipalTotal)) + 利息 \(f(l.drawsInterestTotal)) · 明细 \(l.drawOwedRows.count) · 计划 \(l.upcomingDues().count) 期")
        }
        // 灌完就退（截图/核对时用，避免 App 一直挂着）
        if UserDefaults.standard.bool(forKey: "demoExit") { exit(0) }
    }

    /// 清空整个库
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
