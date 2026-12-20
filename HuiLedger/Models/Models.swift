import Foundation
import SwiftData

// 注意：为了以后能开 iCloud 同步（CloudKit），所有属性都带默认值、关系都是可选的、不用 unique 约束。

/// 一笔日元 → 人民币兑换（Revolut 汇到支付宝）
@Model final class Exchange {
    var date: Date = Date()
    var cnyAmount: Double = 0        // 收到的人民币
    var jpyAmount: Double = 0        // 实际付出的日元（含手续费）
    var feeJPY: Double = 0
    var quotedRate: Double = 0       // 截图上的汇率（1 元 = x 日元），手动录入可为 0
    var note: String = ""
    var source: String = "manual"    // manual / screenshot
    var createdAt: Date = Date()
    // 局域网同步用：每条记录一个固定 ID + 最后修改时间（新的覆盖旧的）
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, cnyAmount: Double, jpyAmount: Double, feeJPY: Double = 0, quotedRate: Double = 0, note: String = "", source: String = "manual") {
        self.date = date
        self.cnyAmount = cnyAmount
        self.jpyAmount = jpyAmount
        self.feeJPY = feeJPY
        self.quotedRate = quotedRate
        self.note = note
        self.source = source
        self.uid = UUID().uuidString
    }

    /// 实际汇率：1 元人民币花了多少日元（越低越划算）
    var effectiveRate: Double { cnyAmount > 0 ? jpyAmount / cnyAmount : 0 }
}

/// 一笔借款
@Model final class Loan {
    var name: String = ""            // 例如：招行信用卡分期、借呗、找某某借的
    var lender: String = ""
    var principalCNY: Double = 0     // 借款总额（或当前需还总额）
    var monthlyCNY: Double = 0       // 每月大约还多少（不固定可填 0）
    var dueDay: Int = 0              // 每月几号还款，0 = 不固定
    var startDate: Date = Date()
    var note: String = ""
    var isClosed: Bool = false
    var createdAt: Date = Date()
    // 局域网同步用：每条记录一个固定 ID + 最后修改时间（新的覆盖旧的）
    var uid: String = ""
    var updatedAt: Date = Date()
    @Relationship(deleteRule: .cascade, inverse: \Repayment.loan) var repayments: [Repayment]? = []
    // 平台型借款（微粒贷等）：每借一次一条明细；还款计划；平台给出的"现在还欠多少"
    @Relationship(deleteRule: .cascade, inverse: \LoanDraw.loan) var draws: [LoanDraw]? = []
    @Relationship(deleteRule: .cascade, inverse: \LoanDue.loan) var dues: [LoanDue]? = []
    var balanceCNY: Double = -1          // 平台显示的现在还欠（含利息），-1 = 没有
    var balancePrincipal: Double = -1    // 其中剩余本金，-1 = 不知道
    var balanceDate: Date = Date.distantPast
    // 按固定方式还的贷款（房贷、分期等）：还款方式、年利率、期数
    var method: Int = 0                  // 见 RepayMethod
    var annualRate: Double = 0           // 年利率 %，如 3.2
    var termMonths: Int = 0              // 总期数
    var remainingMonths: Int = 0         // 截图那天剩余期数
    var rateResetDate: Date = Date.distantPast   // 浮动利率下次调整日（重定价日）
    /// 每月固定支出（会钱之类）：没有本金和利息，每月 dueDay 号交 monthlyCNY；
    /// termMonths > 0 = 从 startDate 那个月起一共交几个月，0 = 一直交
    var isFixed: Bool = false

    init(name: String, lender: String = "", principalCNY: Double, monthlyCNY: Double = 0, dueDay: Int = 0, note: String = "") {
        self.name = name
        self.lender = lender
        self.principalCNY = principalCNY
        self.monthlyCNY = monthlyCNY
        self.dueDay = dueDay
        self.note = note
        self.uid = UUID().uuidString
    }

    var paidCNY: Double { (repayments ?? []).reduce(0) { $0 + $1.amountCNY } }
    /// 固定支出一共要交多少（不知道期数 = 0）
    var fixedTotalCNY: Double { isFixed && termMonths > 0 ? monthlyCNY * Double(termMonths) : 0 }
    /// 固定支出：这个月是不是在交费期内（开始月份之前、期数交完之后都不算）
    func fixedActive(inMonth monthStart: Date) -> Bool {
        guard isFixed, !isClosed else { return false }
        let first = Stats.monthStart(startDate)
        if monthStart < first { return false }
        if termMonths > 0, let last = Calendar.current.date(byAdding: .month, value: termMonths, to: first),
           monthStart >= last { return false }
        return true
    }
    var hasDraws: Bool { !(draws ?? []).isEmpty }
    var hasBalance: Bool { balanceCNY >= 0 }
    /// 累计借了多少：有明细就按明细加总
    var borrowedCNY: Double { hasDraws ? (draws ?? []).reduce(0) { $0 + $1.amountCNY } : principalCNY }
    /// 截图那天之后又还的钱
    var paidAfterBalance: Double {
        (repayments ?? []).filter { $0.date > balanceDate }
            .reduce(0) { $0 + ($1.principalPart >= 0 ? $1.principalPart : $1.amountCNY) }
    }
    /// 有小笔明细的平台借款（微粒贷、借呗这类）：还剩、利息都按明细逐笔算
    ///
    /// 只要有明细就按明细算，**不看整笔的还款方式**——以前要求「还款方式=不固定」，
    /// 用户给某一笔勾了先息后本（整笔方式跟着变成先息后本）之后，明细就失效了，
    /// 改明细页上的数字、借款总数却一直不动。
    var usesDrawLedger: Bool { hasDraws }
    /// 还在还的明细，按借款日从前到后
    var activeDraws: [LoanDraw] { (draws ?? []).filter { !$0.isPaidOff }.sorted { $0.date < $1.date } }
    /// 每一笔的还剩 = 未还本金 ＋ 剩余需支付利息（估算）
    ///
    /// 期数会随还款日自动递减（`periodsLeftNow`），利息也跟着按剩下的期数重算，
    /// 所以这里**不再**按「截图之后还过的钱」去扣——扣了就是重复计算，
    /// 还会让先息后本的本金莫名其妙变小（先息后本平时只还利息，本金不该动）。
    var drawOwedRows: [DrawOwed] {
        activeDraws.map { d in
            guard let p = d.principalLeft else {
                return DrawOwed(draw: d, principal: -1, interest: -1, owed: -1)   // 这笔的还剩不知道
            }
            let i = max(0, d.interestLeft ?? 0)
            return DrawOwed(draw: d, principal: p.rounded(to: 2), interest: i.rounded(to: 2),
                            owed: (p + i).rounded(to: 2))
        }
    }
    /// 某一笔现在的样子（和列表上显示的一致）
    func drawOwed(_ d: LoanDraw) -> DrawOwed? { drawOwedRows.first { $0.draw === d } }
    /// 每笔的还剩都算得出来（算不出来就只能用平台给的数字）
    var drawsOwedKnown: Bool { let rows = drawOwedRows; return !rows.isEmpty && rows.allSatisfy { $0.owed >= 0 } }
    var drawsOwedTotal: Double { drawOwedRows.reduce(0) { $0 + max(0, $1.owed) }.rounded(to: 2) }
    var drawsPrincipalTotal: Double { drawOwedRows.reduce(0) { $0 + max(0, $1.principal) }.rounded(to: 2) }
    var drawsInterestTotal: Double { drawOwedRows.reduce(0) { $0 + max(0, $1.interest) }.rounded(to: 2) }

    /// 还剩 = 未还本金 + 剩余需支付利息（估算）
    /// 有明细就按明细加起来（改一笔，这里立刻跟着变）；否则用平台给的数字；再否则 借款总额 − 已还
    var remainingCNY: Double {
        if isClosed { return 0 }
        if isFixed { return fixedTotalCNY > 0 ? max(0, fixedTotalCNY - paidCNY) : 0 }
        if usesDrawLedger, drawsOwedKnown {
            // 平台给了把本金全部排完的还款计划（微粒贷、借呗、中银E贷、房贷），就按计划加起来，最准
            if let plan = planRemaining { return plan }
            return max(0, drawsOwedTotal)
        }
        if hasBalance { return max(0, balanceCNY - paidAfterBalance) }
        return max(0, principalCNY - paidCNY)
    }
    /// 今天以后的还款计划加起来。计划要能把未还本金全部还完才算数
    /// （只导了几期、或者计划过期了，就返回 nil，回到按利率估算）
    var planRemaining: Double? {
        let up = upcomingDues()
        guard !up.isEmpty else { return nil }
        let sum = up.reduce(0) { $0 + $1.amountCNY }.rounded(to: 2)
        guard sum >= drawsPrincipalTotal - 1 else { return nil }
        return sum
    }
    /// 进度：知道本金/利息拆分就按本金算（房贷利息比本金多，按总额算会虚高）
    var progress: Double {
        if isFixed { return fixedTotalCNY > 0 ? min(1, paidCNY / fixedTotalCNY) : 0 }
        if paidPrincipal > 0, borrowedCNY > 0 { return min(1, paidPrincipal / borrowedCNY) }
        if hasBalance { let t = paidCNY + remainingCNY; return t > 0 ? min(1, paidCNY / t) : 0 }
        return principalCNY > 0 ? min(1, paidCNY / principalCNY) : 0
    }
    /// 估算利息 = 累计已付利息 + 剩余需支付利息（估算）
    var interestEstimate: Double? {
        guard let future = interestLeftEstimate else { return nil }
        let paid = cumulativeInterest ?? (paidInterest > 0 ? paidInterest.rounded(to: 2) : 0)
        let v = (paid + future).rounded(to: 2)
        return v > 0 ? v : nil
    }
    /// 剩余需支付利息（估算）：有还款计划的按计划；多笔明细的按每笔算；其余用「还剩 − 剩余本金」
    var interestLeftEstimate: Double? {
        if isFixed { return nil }   // 固定支出没有利息
        if isClosed { return 0 }
        // 按明细算的借款：和「还剩」用同一套数，保证「还剩 = 未还本金 + 剩余利息」对得上
        if usesDrawLedger, drawsOwedKnown {
            if let plan = planRemaining { return max(0, (plan - drawsPrincipalTotal).rounded(to: 2)) }
            return drawsInterestTotal
        }
        let plan = upcomingDues().filter { $0.interestPart >= 0 }
        if !plan.isEmpty { return plan.reduce(0) { $0 + $1.interestPart }.rounded(to: 2) }
        if let left = principalLeftNow { return max(0, (remainingCNY - left).rounded(to: 2)) }
        return nil
    }
    /// 已还 + 还剩 比借的还少：说明还款记录没导全
    var repaymentsLookIncomplete: Bool {
        hasBalance && hasDraws && paidCNY + remainingCNY < borrowedCNY - 1
    }

    var repayMethod: RepayMethod { RepayMethod(rawValue: method) ?? .none }
    /// 本期该付的利息（不含以前期数已经付掉的）
    /// 1) 有还款计划且知道本金/利息拆分 → 下一期里的利息
    /// 2) 平台数字里「还欠」比「剩余本金」多出来的那部分 → 就是截至今天算上的利息
    /// 3) 有年利率和剩余本金 → 剩余本金 × 月利率
    var currentPeriodInterest: Double? {
        if let d = upcomingDues().first(where: { $0.interestPart > 0 }) { return d.interestPart }
        if usesDrawLedger {
            let active = activeDraws
            if !active.isEmpty, active.allSatisfy({ $0.periodInterest != nil }) {
                return active.compactMap { $0.periodInterest }.reduce(0, +).rounded(to: 2)
            }
        }
        if hasBalance, balancePrincipal >= 0, balanceCNY > balancePrincipal + 0.005 {
            return (balanceCNY - balancePrincipal).rounded(to: 2)
        }
        if annualRate > 0, let p = principalLeftNow, p > 0 {
            return (p * annualRate / 1200).rounded(to: 2)
        }
        return nil
    }
    /// 现在还剩多少本金：多笔明细的按每笔加起来，否则用平台给的
    var principalLeftNow: Double? {
        if isClosed { return 0 }
        if usesDrawLedger, drawsOwedKnown { return drawsPrincipalTotal }
        if balancePrincipal > 0 {
            let after = paidAfterBalance
            return max(0, (balancePrincipal - after).rounded(to: 2))
        }
        let left = activeDraws.compactMap { $0.principalLeft }.filter { $0 >= 0 }
        if !left.isEmpty, left.count == activeDraws.count { return left.reduce(0, +).rounded(to: 2) }
        return nil
    }
    /// 累计已付利息 = 已还总额 −（借入 − 现在还剩的本金）
    /// 平台给了本金/利息拆分（房贷这类）就直接用银行给的
    var cumulativeInterest: Double? {
        if paidInterest > 0 { return paidInterest.rounded(to: 2) }
        guard hasDraws, borrowedCNY > 0, paidCNY > 0, let left = principalLeftNow else { return nil }
        let principalRepaid = borrowedCNY - left
        let v = paidCNY - principalRepaid
        return v >= 0 ? v.rounded(to: 2) : nil
    }
    /// 已还的利息（只算知道本金/利息拆分的还款）
    var paidInterest: Double { (repayments ?? []).filter { $0.interestPart >= 0 }.reduce(0) { $0 + $1.interestPart } }
    var paidPrincipal: Double { (repayments ?? []).filter { $0.principalPart >= 0 }.reduce(0) { $0 + $1.principalPart } }
    /// 已还了几期：有银行给的还款记录就数条数，否则用总期数 − 剩余期数
    var paidPeriods: Int? {
        let bank = (repayments ?? []).filter { $0.interestPart >= 0 }.count
        if bank > 0 { return bank }
        if termMonths > 0, remainingMonths > 0 { return max(0, termMonths - remainingMonths) }
        return nil
    }
    /// 按计划以后还要付的利息
    var futureInterest: Double { upcomingDues().filter { $0.interestPart >= 0 }.reduce(0) { $0 + $1.interestPart } }

    /// 每月大约要还多少（不管哪种借款都用这个兜底）：
    /// 1) 有还款计划 → 下一期计划金额
    /// 2) 平台给的「每月大约还」
    /// 3) 都没有 → 按剩余本金和利率估：先息后本只还利息，其余按剩余期数平摊
    var monthlyEstimateCNY: Double {
        if let d = upcomingDues().first, d.amountCNY > 0 { return d.amountCNY }
        if monthlyCNY > 0 { return monthlyCNY }
        guard let left = principalLeftNow, left > 0 else { return 0 }
        if let months = remainingPeriods, months > 0 {
            let rate = annualRate > 0 ? annualRate : 0
            if repayMethod == .interestOnly {
                return (left * rate / 1200).rounded(to: 2)
            }
            // 等额本息 / 等额本金都按「本金 ÷ 期数 + 月息」估，够贴近就够用
            let principalPart = left / Double(months)
            let interestPart = left * rate / 1200
            return (principalPart + interestPart).rounded(to: 2)
        }
        if annualRate > 0 { return (left * annualRate / 1200).rounded(to: 2) }
        return 0
    }

    /// 还剩几期：平台数字优先，其次数还款计划里未来的期数
    var remainingPeriods: Int? {
        if remainingMonths > 0 { return remainingMonths }
        let n = upcomingDues().count
        return n > 0 ? n : nil
    }

    /// 还款计划里今天及以后的几期
    func upcomingDues(after now: Date = Date()) -> [LoanDue] {
        let today = Calendar.current.startOfDay(for: now)
        return (dues ?? []).filter { $0.date >= today }.sorted { $0.date < $1.date }
    }

    /// 下一次还款日：有还款计划用计划，否则按每月还款日
    func nextDueDate(after now: Date = Date()) -> Date? {
        guard !isClosed else { return nil }
        if let d = upcomingDues(after: now).first { return d.date }
        guard dueDay > 0 else { return nil }
        return Self.nextDate(day: dueDay, after: now)
    }

    /// 某个还款日要还多少：有计划用计划金额，否则用"每月大约还"
    func dueAmount(on date: Date? = nil) -> Double {
        let cal = Calendar.current
        let list = upcomingDues()
        if let date, let d = list.first(where: { cal.isDate($0.date, inSameDayAs: date) }) { return d.amountCNY }
        if date == nil, let d = list.first { return d.amountCNY }
        return monthlyCNY
    }

    /// 这个月是否已经还过
    func paidThisMonth(_ now: Date = Date()) -> Bool {
        let cal = Calendar.current
        return (repayments ?? []).contains { cal.isDate($0.date, equalTo: now, toGranularity: .month) }
    }

    static func nextDate(day: Int, after now: Date) -> Date? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        for offset in 0..<3 {
            guard let monthDate = cal.date(byAdding: .month, value: offset, to: today) else { continue }
            var c = cal.dateComponents([.year, .month], from: monthDate)
            let range = cal.range(of: .day, in: .month, for: monthDate) ?? 1..<29
            c.day = min(day, range.count)   // 31 号在小月里按月末算
            if let d = cal.date(from: c), d >= today { return d }
        }
        return nil
    }
}

/// 平台型借款的一笔借款明细（例如微粒贷每借一次一条）
@Model final class LoanDraw {
    var date: Date = Date()
    var amountCNY: Double = 0
    var status: Int = 0              // 0 还款中，1 已还清
    var owedCNY: Double = -1         // 平台显示这笔现在还欠多少（提前还清页的"应还"/剩余本金），-1 = 不知道
    var method: String = ""          // 还款方式，如"先息后本"
    var periodsLeft: Int = -1        // 还剩几期，-1 = 不知道
    var annualRate: Double = -1      // 这笔的年利率 %，-1 = 不知道（先息后本用）
    var termMonths: Int = 0          // 总期数，0 = 不知道
    var paidPeriods: Int = 0         // 已还几期，0 = 不知道
    var principalLeftCNY: Double = -1 // 这笔还剩多少本金，-1 = 不知道
    var interestLeftCNY: Double = -1  // 手工填的「剩余需支付利息（估算）」，-1 = 按利率自动算
    var nextDueDate: Date = Date.distantPast   // 这笔下一期什么时候还
    var loan: Loan?
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, amountCNY: Double, loan: Loan?) {
        self.date = date
        self.amountCNY = amountCNY
        self.loan = loan
        self.uid = UUID().uuidString
    }
    var isPaidOff: Bool { status == 1 }
}

/// 一笔借款明细的还剩：未还本金 + 剩余需支付利息（估算）
struct DrawOwed: Identifiable {
    let draw: LoanDraw
    let principal: Double
    let interest: Double
    let owed: Double
    var id: String { draw.uid.isEmpty ? String(describing: draw.persistentModelID) : draw.uid }
}

// MARK: - 每笔借款的「还剩」
// 还剩 = 未还本金 + 剩余需支付利息（估算）。全 App 的借款统计都从这里算，改一笔就全跟着变。
extension LoanDraw {
    /// 总期数：截图里有总期数就用它，否则 已还 + 剩余
    var termTotal: Int? {
        if termMonths > 0 { return termMonths }
        if paidPeriods > 0, periodsLeft > 0 { return paidPeriods + periodsLeft }
        return nil
    }
    /// 每月几号还款：先看这笔自己的「下一期还款日」，否则用借款的还款日
    var dueDayOfMonth: Int? {
        let cal = Calendar.current
        if nextDueDate > Date.distantPast { return cal.component(.day, from: nextDueDate) }
        if let d = loan?.dueDay, d > 0 { return d }
        return nil
    }

    /// 从录入（最近一次更新）那天到今天，已经过了几个还款日。
    /// 例：12 月 6 日录入「还剩 4 期」、还款日 7 号 → 12 月 8 日算过了 1 期。
    func dueDatesPassed(now: Date = Date()) -> Int {
        guard periodsLeft > 0, let day = dueDayOfMonth else { return 0 }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        // 录入那天之后第一个还款日
        var cursor = Self.firstDueDate(day: day, after: cal.startOfDay(for: updatedAt)) ?? today
        var n = 0
        // 最长期数也就 360 期，卡住上限防止死循环
        while cursor < today && n < 400 {
            guard let next = cal.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = Self.advance(day: day, from: next)
            n += 1
        }
        return n
    }

    /// 今天的剩余期数：录入时的期数 − 之后已经过的还款日。过了还款日自然少一期。
    var periodsLeftNow: Int? {
        if isPaidOff { return 0 }
        guard periodsLeft >= 0 else { return nil }
        return max(0, periodsLeft - dueDatesPassed())
    }

    /// 还剩几期（随还款日自动递减）
    var periodsRemaining: Int? {
        if isPaidOff { return 0 }
        if periodsLeft >= 0 { return periodsLeftNow }
        if let t = termTotal, paidPeriods > 0 { return max(0, t - paidPeriods) }
        if let t = termTotal { return t }
        // 明细自己没给期数时，用这笔借款的还款计划（房贷这类银行把全部计划都给全了）
        if let l = loan, (l.draws ?? []).count <= 1 {
            if l.remainingMonths > 0 { return l.remainingMonths }
            let n = l.upcomingDues().count
            if n > 0 { return n }
        }
        return nil
    }

    /// 把某个日期挪到当月（或之后最近的）还款日
    static func advance(day: Int, from date: Date) -> Date {
        let cal = Calendar.current
        let range = cal.range(of: .day, in: .month, for: date) ?? 1..<29
        var c = cal.dateComponents([.year, .month], from: date)
        c.day = min(day, range.count)
        return cal.date(from: c) ?? date
    }

    /// 某个日期之后（不含当天）的第一个还款日
    static func firstDueDate(day: Int, after date: Date) -> Date? {
        let cal = Calendar.current
        let sameMonth = advance(day: day, from: date)
        if sameMonth > date { return sameMonth }
        guard let next = cal.date(byAdding: .month, value: 1, to: date) else { return nil }
        return advance(day: day, from: next)
    }
    var isInterestOnly: Bool { RepayMethod.from(method) == .interestOnly }
    var isEqualPrincipal: Bool { RepayMethod.from(method) == .equalPrincipal }

    /// 月利率（小数）：这笔没抓到利率时，用「借了多少 + 已还几期 + 现在还欠多少本金」反推
    var monthlyRateEstimate: Double? {
        if annualRate > 0 { return annualRate / 1200 }
        if let t = termTotal, principalLeftCNY >= 0, paidPeriods > 0, !isInterestOnly,
           let r = Self.rateFromBalance(principal: amountCNY, periods: t, paid: paidPeriods, balance: principalLeftCNY) {
            return r / 1200
        }
        if let l = loan {
            if l.repayMethod != .none, l.annualRate > 0 { return l.annualRate / 1200 }
            // 先息后本：平台每月只还利息 → 用「每月还的 ÷ 剩余本金」反推月利率
            if isInterestOnly, l.monthlyCNY > 0, l.balancePrincipal > 0 { return l.monthlyCNY / l.balancePrincipal }
        }
        return nil
    }

    /// 未还本金：截图里给了就用它，否则按还款方式算；先息后本本金等到最后一期才还
    var principalLeft: Double? {
        if isPaidOff { return 0 }
        if principalLeftCNY >= 0 {
            // 等额本金：每期还掉固定的一摞本金 → 过了还款日，本金自己变小
            if isEqualPrincipal, periodsLeft > 0, let now = periodsLeftNow, now < periodsLeft {
                return (principalLeftCNY * Double(now) / Double(periodsLeft)).rounded(to: 2)
            }
            return principalLeftCNY.rounded(to: 2)
        }
        guard amountCNY > 0 else { return nil }
        if isInterestOnly { return amountCNY }
        guard let n = termTotal, n > 0, paidPeriods > 0, paidPeriods < n else { return nil }
        if isEqualPrincipal { return (amountCNY * Double(n - paidPeriods) / Double(n)).rounded(to: 2) }
        guard let m = monthlyRateEstimate else { return nil }
        let per = Self.annuityPayment(principal: amountCNY, monthlyRate: m, periods: n)
        return max(0, LoanScreenParser.annuityBalance(principal: amountCNY, monthlyRate: m, paid: paidPeriods, payment: per)).rounded(to: 2)
    }

    /// 剩余需支付利息（估算）：手工填过就用填的
    var interestLeft: Double? {
        if isPaidOff { return 0 }
        if interestLeftCNY >= 0 {
            // 导入时按那天的期数算好的：过了还款日按比例一起减
            // （先息后本和等额本金的剩余利息跟剩余期数基本是线性的）
            if periodsLeft > 0, let now = periodsLeftNow, now < periodsLeft {
                return (interestLeftCNY * Double(now) / Double(periodsLeft)).rounded(to: 2)
            }
            return interestLeftCNY.rounded(to: 2)
        }
        // 银行给了完整还款计划（房贷这类）→ 直接用计划里剩下的利息，最准
        if let l = loan, (l.draws ?? []).count <= 1 {
            let plan = l.upcomingDues().filter { $0.interestPart >= 0 }
            if !plan.isEmpty { return plan.reduce(0) { $0 + $1.interestPart }.rounded(to: 2) }
        }
        guard let p = principalLeft, p > 0, let r = periodsRemaining, r > 0, let m = monthlyRateEstimate else { return nil }
        if isInterestOnly { return (p * m * Double(r)).rounded(to: 2) }
        if isEqualPrincipal, let n = termTotal, n > 0 {
            return (m * (amountCNY / Double(n)) * Double(r) * Double(r + 1) / 2).rounded(to: 2)
        }
        // 等额本息：剩下的本金按同样的利率摊到剩下的期数上，多出来的就是利息
        let per = Self.annuityPayment(principal: p, monthlyRate: m, periods: r)
        return max(0, per * Double(r) - p).rounded(to: 2)
    }

    /// 这笔现在还欠多少 = 未还本金 + 剩余需支付利息（估算）
    var owedTotal: Double? {
        if isPaidOff { return 0 }
        guard let p = principalLeft else { return nil }
        return (p + (interestLeft ?? 0)).rounded(to: 2)
    }

    /// 这一期要付的利息（未还本金 × 月利率）
    var periodInterest: Double? {
        guard !isPaidOff, let p = principalLeft, p > 0, let m = monthlyRateEstimate else { return nil }
        return (p * m).rounded(to: 2)
    }

    /// 等额本息每期还多少
    static func annuityPayment(principal: Double, monthlyRate m: Double, periods: Int) -> Double {
        guard principal > 0, periods > 0 else { return 0 }
        if m < 1e-9 { return principal / Double(periods) }
        let g = pow(1 + m, Double(periods))
        return principal * m * g / (g - 1)
    }

    /// 已知借了多少、已还几期、现在还欠多少本金 → 反推年利率（%）
    static func rateFromBalance(principal: Double, periods: Int, paid: Int, balance: Double) -> Double? {
        guard principal > 0, periods > 1, paid > 0, paid < periods, balance > 0, balance < principal else { return nil }
        func f(_ m: Double) -> Double {
            if m < 1e-9 { return principal - principal / Double(periods) * Double(paid) - balance }
            let per = annuityPayment(principal: principal, monthlyRate: m, periods: periods)
            return LoanScreenParser.annuityBalance(principal: principal, monthlyRate: m, paid: paid, payment: per) - balance
        }
        var lo = 1e-6, hi = 0.05
        guard f(lo) * f(hi) < 0 else { return nil }
        for _ in 0..<80 {
            let mid = (lo + hi) / 2
            if f(lo) * f(mid) <= 0 { hi = mid } else { lo = mid }
        }
        return ((lo + hi) / 2 * 12 * 100 * 100).rounded() / 100
    }
}

/// 还款方式
enum RepayMethod: Int, CaseIterable, Identifiable {
    case none = 0, annuity = 1, equalPrincipal = 2, interestOnly = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .none: L("不固定")
        case .annuity: L("等额本息")
        case .equalPrincipal: L("等额本金")
        case .interestOnly: L("先息后本")
        }
    }
    /// 存进数据库用的规范写法：**不翻译**，换界面语言也不会变
    /// （以前存的是界面语言，日文界面下存成「利息先払い」，中文的判断就认不出来了）
    var canonical: String {
        switch self {
        case .none: ""
        case .annuity: "等额本息"
        case .equalPrincipal: "等额本金"
        case .interestOnly: "先息后本"
        }
    }
    /// 从截图里的文字认出来（中 / 日 / 英都认）
    static func from(_ text: String) -> RepayMethod? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let low = t.lowercased()
        if t.contains("等额本息") || t.contains("元利均等") || low.contains("annuity") { return .annuity }
        if t.contains("等额本金") || t.contains("元金均等") { return .equalPrincipal }
        if t.contains("先息后本") || t.contains("按月付息") || t.contains("按月还息") || t.contains("利息先払")
            || t.contains("利息のみ") || t.contains("利息毎月") || low.contains("interest-only")
            || low.contains("interest only") || (t.contains("还息") && t.contains("到期还本")) { return .interestOnly }
        return nil
    }
    /// 界面显示用：规范写法翻译成本地语言，认不出来的照原样显示
    static func display(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return from(text)?.title ?? text
    }
}

/// 还款计划里的一期（平台显示的将来某天要还多少）
@Model final class LoanDue {
    var date: Date = Date()
    var amountCNY: Double = 0
    var principalPart: Double = -1       // 其中本金，-1 = 不知道
    var interestPart: Double = -1        // 其中利息
    var loan: Loan?
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, amountCNY: Double, loan: Loan?) {
        self.date = date
        self.amountCNY = amountCNY
        self.loan = loan
        self.uid = UUID().uuidString
    }
}

/// 一次还款（人民币）
@Model final class Repayment {
    var date: Date = Date()
    var amountCNY: Double = 0
    var note: String = ""
    var loan: Loan?
    var principalPart: Double = -1       // 其中本金，-1 = 不知道
    var interestPart: Double = -1        // 其中利息
    // 局域网同步用：每条记录一个固定 ID + 最后修改时间（新的覆盖旧的）
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, amountCNY: Double, note: String = "", loan: Loan?) {
        self.date = date
        self.amountCNY = amountCNY
        self.note = note
        self.loan = loan
        self.uid = UUID().uuidString
    }
}

/// 一张信用卡的本期账单（不是分期借贷，所以单独一类，不混进借款的统计）
/// 数据来源：手动添加，或者导入云闪付 / 支付宝 / 微信的「信用卡还款」截图
@Model final class CreditCard {
    var bank: String = ""            // 中国银行
    var last4: String = ""           // 卡号后 4 位（用来认出同一张卡）
    var amountCNY: Double = 0        // 本期应还
    var dueDate: Date = Date()       // 本期到期还款日
    var minimumCNY: Double = -1      // 最低还款额，-1 = 不知道
    var isPaid: Bool = false         // 本期已经还了
    var paidDate: Date = Date.distantPast
    var note: String = ""
    var source: String = "manual"    // manual / screenshot
    var createdAt: Date = Date()
    // 局域网同步用：每条记录一个固定 ID + 最后修改时间（新的覆盖旧的）
    var uid: String = ""
    var updatedAt: Date = Date()

    init(bank: String, last4: String = "", amountCNY: Double = 0, dueDate: Date = Date(), note: String = "") {
        self.bank = bank
        self.last4 = last4
        self.amountCNY = amountCNY
        self.dueDate = dueDate
        self.note = note
        self.uid = UUID().uuidString
    }

    /// 「中国银行 2353」——列表和合并时都用这个当身份
    var title: String { last4.isEmpty ? bank : L("%@ %@", bank, last4) }
    /// 同一张卡：银行名和卡号后 4 位都一样
    var key: String { bank + "#" + last4 }
    /// 还有几天到期（今天到期 = 0，逾期 < 0）
    var daysLeft: Int {
        Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                        to: Calendar.current.startOfDay(for: dueDate)).day ?? 0
    }

    /// 这一期账单对应的还款记录 uid：同一张卡、同一个到期日只有一条（两台设备各标一次也不会变两笔）
    func paymentUID(due: Date? = nil) -> String {
        "cardpay:\(key):\(StockSnapshot.dayKey(due ?? dueDate))"
    }

    /// 标「已还」/「未还」之后调用：已还 → 记一笔信用卡还款（「按月份」页统计用）；未还 → 删掉这一期的那笔。
    /// `previousDue`：改了到期日的话，把旧到期日那一笔也删掉，免得一期账单留两笔
    func syncPaymentRecord(context: ModelContext, previousDue: Date? = nil) {
        let all = (try? context.fetch(FetchDescriptor<CardPayment>())) ?? []
        if let p = previousDue, paymentUID(due: p) != paymentUID() {
            for x in all where x.uid == paymentUID(due: p) { context.delete(x) }
        }
        let uid = paymentUID()
        let existing = all.first { $0.uid == uid }
        if isPaid, amountCNY > 0 {
            let x = existing ?? {
                let n = CardPayment(date: paidDate > .distantPast ? paidDate : Date(), amountCNY: amountCNY,
                                    bank: bank, last4: last4)
                n.uid = uid
                context.insert(n)
                return n
            }()
            x.amountCNY = amountCNY
            x.dueDate = dueDate
            x.bank = bank
            x.last4 = last4
            if paidDate > .distantPast { x.date = paidDate }
        } else if let x = existing {
            context.delete(x)
        }
    }

    /// 标了「已还」却没有还款记录的卡补一笔（0.36 以前标的、截图导入时就是已还的、别的设备同步过来的），
    /// 这样「按月份」能算进去。已经有记录的不动；uid 固定，两台设备各补一次也只有一笔
    static func backfillPayments(_ context: ModelContext) {
        guard let cards = try? context.fetch(FetchDescriptor<CreditCard>()) else { return }
        let have = Set(((try? context.fetch(FetchDescriptor<CardPayment>())) ?? []).map(\.uid))
        for c in cards where c.isPaid && c.amountCNY > 0 && !have.contains(c.paymentUID()) {
            c.syncPaymentRecord(context: context)
        }
        if context.hasChanges { try? context.save() }
    }
}

/// 一笔信用卡还款（标「本期已还」时自动记下）。
/// 信用卡本身只存「本期账单」，下个月新账单进来就覆盖了；还款历史存在这里，「按月份」页按月统计。
@Model final class CardPayment {
    var date: Date = Date()          // 还款那天
    var amountCNY: Double = 0
    var bank: String = ""
    var last4: String = ""
    var dueDate: Date = Date()       // 是哪一期账单（到期日）
    var note: String = ""
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, amountCNY: Double, bank: String, last4: String) {
        self.date = date
        self.amountCNY = amountCNY
        self.bank = bank
        self.last4 = last4
        self.uid = UUID().uuidString
    }

    var title: String { last4.isEmpty ? bank : L("%@ %@", bank, last4) }
}

/// 日常记账（替代随手记）
@Model final class LedgerEntry {
    var date: Date = Date()
    var amount: Double = 0
    var currency: String = "JPY"     // JPY / CNY
    var kind: Int = 0                // 0 支出，1 收入
    var category: String = "其他支出"
    var account: String = "现金"
    var memo: String = ""
    var sourceKey: String = ""       // 导入来源标识，防止重复导入，如 "mymoney:12345"
    var seriesID: String = ""        // 每月固定开销：同一项的各月记录共用一个 ID，方便一起改/删
    // 局域网同步用：每条记录一个固定 ID + 最后修改时间（新的覆盖旧的）
    var uid: String = ""
    var updatedAt: Date = Date()

    init(date: Date, amount: Double, currency: String, kind: Int = 0, category: String = "其他支出", account: String = "现金", memo: String = "", sourceKey: String = "") {
        self.date = date
        self.amount = amount
        self.currency = currency
        self.kind = kind
        self.category = category
        self.account = account
        self.memo = memo
        self.sourceKey = sourceKey
        // 导入的记录用来源标识做 ID：两台设备各自导入同一份随手记也不会变成两份
        self.uid = sourceKey.isEmpty ? UUID().uuidString : sourceKey
    }

    var isExpense: Bool { kind == 0 }
}

/// 一只持仓：日本股 / 美国股 / 投资信托
@Model final class Stock {
    var code: String = ""            // 证券代码 3382、美股代码 WEC、基金没有代码就用名字
    var name: String = ""
    var market: String = "JP"        // JP / US / FUND
    var account: String = ""         // 特定 / NISA成長投資枠
    var shares: Double = 0           // 持有数量（股 / 口）
    var avgCost: Double = 0          // 平均取得价（原币）
    var currency: String = "JPY"     // JPY / USD
    var price: Double = 0            // 现在的价格（原币）
    var prevPrice: Double = -1       // 前一日价格，-1 = 不知道
    var valueJPY: Double = 0         // 券商给的市值（时价评价额），0 = 券商没给，自己算
    var pnlJPY: Double = 0           // 券商给的盈亏（评价损益）
    var dayChangeJPY: Double = 0     // 券商给的前日比（日元）
    var fxRate: Double = 0           // 1 美元 = 多少日元（美股换算用），0 = 还没学到
    var snapshotDate: Date = Date.distantPast   // 这组数字是截图那天的
    var note: String = ""
    var isClosed: Bool = false       // 已经卖掉
    // 局域网同步用
    var uid: String = ""
    var updatedAt: Date = Date()

    init(code: String, name: String, market: String = "JP", currency: String = "JPY") {
        self.code = code
        self.name = name
        self.market = market
        self.currency = currency
        self.uid = UUID().uuidString
        self.codeKey = code.isEmpty ? name : code
    }
    var codeKey: String = ""         // 用来认「是同一只股票」，老数据为空时用 code 补

    /// 美元股用的汇率：先用联网自动更新到的现价，拿不到才用截图上学到的，再不行按 160 估
    var fx: Double {
        guard currency == "USD" else { return 1 }
        let live = FxRate.usdJpy
        if live > 0 { return live }
        return fxRate > 0 ? fxRate : 160
    }
    /// 投资信托按「每 1 万口」报价：数量和单价都要除以 10000
    var shareScale: Double { market == "FUND" ? 0.0001 : 1 }
    var costJPY: Double { avgCost * shares * shareScale * fx }
    /// 券商给了市值就用它的（它自己换算得更准），没给就自己算
    var marketValueJPY: Double { valueJPY > 0 ? valueJPY : price * shares * shareScale * fx }
    var hasBrokerValue: Bool { valueJPY > 0 }
    /// 盈亏：券商给了就用，没给就 市值 − 成本
    var profitJPY: Double { hasBrokerValue ? pnlJPY : marketValueJPY - costJPY }
    /// 盈亏百分比（按成本算）
    var profitPct: Double { let c = costJPY; return c > 0 ? profitJPY / c : 0 }

    // MARK: 原币金额（美股就用美元，「直接显示美元」）

    /// 市值（原币）：日元股就是日元，美股是美元
    var marketValueNative: Double {
        guard currency == "USD" else { return marketValueJPY }
        return fx > 0 ? marketValueJPY / fx : price * shares * shareScale
    }
    /// 成本（原币）
    var costNative: Double { avgCost * shares * shareScale }
    /// 盈亏（原币）：券商给的日元盈亏按汇率折回去，没给就算差价
    var profitNative: Double {
        guard currency == "USD" else { return profitJPY }
        return hasBrokerValue && fx > 0 ? pnlJPY / fx : marketValueNative - costNative
    }
    /// 今天涨跌（原币）
    var dayChangeNative: Double {
        guard currency == "USD" else { return dayChange }
        if fx > 0 { return dayChange / fx }
        if prevPrice > 0 { return (price - prevPrice) * shares * shareScale }
        return 0
    }
    /// 今天涨跌了多少日元
    var dayChange: Double {
        if dayChangeJPY != 0 { return dayChangeJPY }
        if prevPrice > 0 { return (price - prevPrice) * shares * shareScale * fx }
        return 0
    }
    /// 今日涨跌是不是真的知道：券商给了前日比，或者最近联网取到了前日收盘价
    /// （以前都不知道时显示成 0，合计只剩基金的一两円，看起来像「一直涨 1 块」）
    var dayChangeKnown: Bool {
        if dayChangeJPY != 0 { return true }
        return prevPrice > 0 && (market == "FUND" || LiveQuote.isFresh)
    }
    /// 今天的涨跌百分比
    var dayChangePct: Double {
        let base = marketValueJPY - dayChange
        return base > 1 ? dayChange / base : 0
    }
    var marketTitle: String {
        switch market {
        case "US": L("美股")
        case "FUND": L("基金")
        default: L("日股")
        }
    }
}

/// 某一天的持仓快照（每次导入截图存一天，用来画每天的走势）
@Model final class StockSnapshot {
    var date: Date = Date()
    var totalValueJPY: Double = 0    // 总市值
    var totalCostJPY: Double = 0     // 总成本
    var totalPnlJPY: Double = 0      // 总盈亏
    var dayChangeJPY: Double = 0     // 当天合计涨跌
    var uid: String = ""
    var updatedAt: Date = Date()
    @Relationship(deleteRule: .cascade, inverse: \StockSnapshotLine.snapshot) var lines: [StockSnapshotLine]? = []

    init(date: Date) {
        self.date = date
        self.uid = "stock-snap:\(Self.dayKey(date))"
    }
    static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// 快照里总盈亏为 0 而成本有效时，说明是老快照没存（用市值−成本补）
    var pnl: Double { totalPnlJPY != 0 ? totalPnlJPY : totalValueJPY - totalCostJPY }
}

/// 快照里的一只股票
@Model final class StockSnapshotLine {
    var codeKey: String = ""
    var name: String = ""
    var valueJPY: Double = 0
    var pnlJPY: Double = 0
    var snapshot: StockSnapshot?
    var uid: String = ""
    var updatedAt: Date = Date()

    init(codeKey: String, name: String, valueJPY: Double, pnlJPY: Double) {
        self.codeKey = codeKey
        self.name = name
        self.valueJPY = valueJPY
        self.pnlJPY = pnlJPY
        self.uid = UUID().uuidString
    }
}

/// 入金 / 出金：往证券账户追加的钱，或取出来的钱。
/// 有了它，持仓曲线的「涨跌」才能和「我自己加的钱」分开算——
/// 不然今天追 10 万买股票，曲线会显示成「涨了 10 万」。
@Model final class CashFlow {
    var uid: String = ""
    var date: Date = Date()
    var amountJPY: Double = 0        // 正数 = 入金，负数 = 出金
    var note: String = ""
    var source: String = "manual"    // manual / auto（以后可以自动从成交记录推）
    var updatedAt: Date = Date()

    init(date: Date, amountJPY: Double, note: String = "") {
        self.date = date
        self.amountJPY = amountJPY
        self.note = note
        self.uid = "cash:\(StockSnapshot.dayKey(date)):\(Int(amountJPY.rounded())):\(UUID().uuidString.prefix(8))"
    }

    var isDeposit: Bool { amountJPY >= 0 }
}

/// 已实现损益：一条 = 卖出一笔（或买入一笔）的成交记录，来自券商的「実現損益」CSV
@Model final class RealizedPL {
    var uid: String = ""
    var tradeDate: Date = Date()             // 約定日
    var settleDate: Date = Date.distantPast  // 受渡日
    var code: String = ""
    var name: String = ""
    var market: String = "JP"                // JP / US / FUND
    var account: String = ""                 // 特定 / NISA成長投資枠 / NISAつみたて投資枠
    var side: Int = 1                        // 0 买入，1 卖出
    var quantity: Double = 0
    var priceNative: Double = 0              // 売却/取得単価（美股是美元）
    var currency: String = "JPY"             // JPY / USD
    var amountJPY: Double = 0                // 売却/取得金額（日元）
    var costJPY: Double = 0                  // 取得金額（日元）
    var profitJPY: Double = 0                // 損益（日元，券商给的）
    var fxRate: Double = 0                   // 美股：円換算用的汇率
    var source: String = "csv"
    var note: String = ""
    var codeKey: String = ""
    var updatedAt: Date = Date()

    init(tradeDate: Date, code: String, name: String, market: String = "JP", side: Int = 1, quantity: Double, profitJPY: Double) {
        self.tradeDate = tradeDate
        self.code = code
        self.name = name
        self.market = market
        self.side = side
        self.quantity = quantity
        self.profitJPY = profitJPY
        self.uid = UUID().uuidString
        self.codeKey = code.isEmpty ? name : code
    }

    /// 「同一笔买卖」怎么认：市场 + 代码 + 日期 + 数量 + 金额 + 损益，用来在重复导入时跳过
    var dedupeKey: String {
        RealizedPL.dedupeKey(market: market, codeKey: codeKey, code: code, date: tradeDate,
                             quantity: quantity, amountJPY: amountJPY, profitJPY: profitJPY)
    }
    static func dedupeKey(market: String, codeKey: String, code: String, date: Date,
                          quantity: Double, amountJPY: Double, profitJPY: Double) -> String {
        "\(market)|\(codeKey.isEmpty ? code : codeKey)|\(StockSnapshot.dayKey(date))|\(quantity)|\(Int(amountJPY.rounded()))|\(Int(profitJPY.rounded()))"
    }

    var isSell: Bool { side == 1 }
    /// 买入没有损益，卖出才算
    var countedProfit: Double { isSell ? profitJPY : 0 }
    var sideTitle: String { isSell ? L("卖出") : L("买入") }
    /// 涨跌颜色按损益
    var ratio: Double { isSell && costJPY > 0 ? profitJPY / costJPY : 0 }
}

/// 配当金（分红）：一条 = 某个権利確定日的一次分红
@Model final class Dividend {
    var codeKey: String = ""         // 对应 Stock.codeKey
    var name: String = ""
    var recordDate: Date = Date()    // 権利確定日
    var perShare: Double = 0         // 一株あたり（日元，税前）
    var shares: Double = 0           // 那时持有多少股
    var amountJPY: Double = 0        // 税前合计（赚到的钱），= perShare × shares
    var payDate: Date = Date.distantPast   // 入金日，.distantPast = 还不知道
    var status: Int = 0              // 0 预计 / 1 已确定 / 2 已入金
    var note: String = ""
    var uid: String = ""
    var updatedAt: Date = Date()

    // ---- 券商 CSV 导入时才有（截图导入留空） ----
    var kind: String = ""            // 種別：国内株式 / 米国株式 / 投資信託 …
    var account: String = ""         // 口座：特定 / NISA成長投資枠 / NISAつみたて投資枠
    var currency: String = "JPY"     // 原币
    var grossJPY: Double = 0         // 配当金等合計（税引前）
    var foreignTaxJPY: Double = 0    // 外国税額
    var taxJPY: Double = 0           // 日本分の税金
    var netJPY: Double = 0           // 手取り（税引后，实际到账）
    var recordDateKnown: Bool = true // CSV 只有入金日，権利確定日是不知道的
    var source: String = ""          // "csv" / "shot"（个股截图推算）/ 空（手动）
    var needsReview: Bool = false    // 系统从截图推算的，等用户点「确认」
    var perYearJPY: Double = 0       // 年間一株あたり配当（推算时的依据，只做显示用）

    /// 「同一笔配当」怎么认：代码 + 记录日 + 税前金额，重复导入时跳过
    var dedupeKey: String { Dividend.dedupeKey(codeKey: codeKey, name: name, date: recordDate, amountJPY: amountJPY) }
    static func dedupeKey(codeKey: String, name: String, date: Date, amountJPY: Double) -> String {
        "\(codeKey.isEmpty ? name : codeKey)|\(StockSnapshot.dayKey(date))|\(Int(amountJPY.rounded()))"
    }

    init(codeKey: String, name: String, recordDate: Date, perShare: Double, shares: Double) {
        self.codeKey = codeKey
        self.name = name
        self.recordDate = recordDate
        self.perShare = perShare
        self.shares = shares
        self.amountJPY = perShare * shares
        self.uid = "dividend:\(codeKey):\(StockSnapshot.dayKey(recordDate))"
    }

    /// 日本的分红要扣 20.315% 的税（CSV 导入的有实际到手金额就用它）
    var afterTaxJPY: Double { netJPY > 0 ? netJPY : amountJPY * (1 - 0.20315) }
    /// 税金合计（外国税 + 日本分）
    var totalTaxJPY: Double { foreignTaxJPY + taxJPY }
    /// 入金日是截图/手填的（false = 还不知道，得推算）
    var payDateKnown: Bool { payDate != .distantPast }
    var statusTitle: String {
        if needsReview { return L("未确认") }
        switch status {
        case 1: return L("已确定")
        case 2: return L("已入金")
        default: return L("预计")
        }
    }
    /// 已经到手的钱
    var received: Bool { status == 2 || (status == 1 && payDate != .distantPast && payDate <= Date()) }
}

/// 配当金什么时候到账：截图上有入金日就用它；没有就照这只股票以前「権利確定日 → 入金日」差多少天来推，
/// 一次都没入过金的就按日本的惯例（大概 3 个月后）估
enum DividendPlan {
    /// 预计入金日
    static func payDate(_ d: Dividend, all: [Dividend]) -> Date {
        d.payDateKnown ? d.payDate : estimate(recordDate: d.recordDate, codeKey: d.codeKey, all: all)
    }

    /// 推算：照这只股票以前「権利確定日 → 入金日」隔的平均天数，没历史就按 3 个月
    static func estimate(recordDate: Date, codeKey: String, all: [Dividend]) -> Date {
        let cal = Calendar.current
        if let n = learnedDelay(codeKey: codeKey, all: all),
           let x = cal.date(byAdding: .day, value: n, to: recordDate) { return x }
        return cal.date(byAdding: .month, value: 3, to: recordDate) ?? recordDate
    }

    /// 同一只股票以前「権利確定日 → 入金日」隔了几天（取平均）
    static func learnedDelay(codeKey: String, all: [Dividend]) -> Int? {
        let cal = Calendar.current
        let days = all.filter { $0.codeKey == codeKey && $0.payDateKnown }
            .compactMap { x -> Int? in
                guard let n = cal.dateComponents([.day], from: cal.startOfDay(for: x.recordDate),
                                                 to: cal.startOfDay(for: x.payDate)).day,
                      n > 0, n < 200 else { return nil }
                return n
            }
        guard !days.isEmpty else { return nil }
        return days.reduce(0, +) / days.count
    }

    /// 还没到手的配当，预计入金日从近到远
    static func pending(_ all: [Dividend]) -> [Dividend] {
        all.filter { !$0.received }.map { ($0, payDate($0, all: all)) }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// 下一次入金：优先还没到、最近的那条；都已经过日子的就退回最近过期的那条
    static func next(_ all: [Dividend]) -> Dividend? {
        let today = Calendar.current.startOfDay(for: Date())
        let p = pending(all)
        return p.first { Calendar.current.startOfDay(for: payDate($0, all: all)) >= today } ?? p.last
    }

    /// 「还有 12 天」/「就是今天」；已经过了返回 nil
    static func daysText(_ date: Date) -> String? {
        let cal = Calendar.current
        let n = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day
        guard let n, n >= 0 else { return nil }
        return n == 0 ? L("就是今天") : L("还有 %lld 天", n)
    }

    /// 配当清单里那行「権利 8月31日 · 入金 11月13日」（CSV 导入的不知道権利確定日，只显示入金）
    static func recordLine(_ d: Dividend, all: [Dividend]) -> String {
        d.recordDateKnown ? L("権利 %@ · %@", Fmt.monthDay(d.recordDate), payLine(d, all: all)) : payLine(d, all: all)
    }

    /// 「预计 5月26日 · 还有 172 天」这一行
    static func payLine(_ d: Dividend, all: [Dividend]) -> String {
        let date = payDate(d, all: all)
        let day = Fmt.monthDay(date)
        let head = d.payDateKnown ? L("入金 %@", day) : L("预计 %@ 入金", day)
        guard let days = daysText(date) else {
            return d.payDateKnown ? head : L("%@（预计已过）", head)
        }
        return "\(head) · \(days)"
    }
}

/// 删除记录：同步时告诉另一台设备「这条已经删了」
@Model final class Tombstone {
    var uid: String = ""
    var kind: String = ""            // Exchange / Loan / Repayment / LedgerEntry
    var deletedAt: Date = Date()

    init(uid: String, kind: String, deletedAt: Date = Date()) {
        self.uid = uid
        self.kind = kind
        self.deletedAt = deletedAt
    }
}

enum Currency: String, CaseIterable, Identifiable {
    case jpy = "JPY", cny = "CNY"
    var id: String { rawValue }
    var symbol: String { self == .jpy ? L("円") : L("元") }
    var label: String { self == .jpy ? L("日元") : L("人民币") }
}

enum Fmt {
    /// 只带 ¥ 的日元数字（后面接「円」的地方由翻译决定要不要加）
    static func jpy(_ v: Double) -> String { "¥" + v.formatted(.number.precision(.fractionLength(0))) }
    /// 完整的日元金额：中文「¥1,000 円」，日语/英语「¥1,000」
    static func yen(_ v: Double) -> String { L("¥%@ 円", v.formatted(.number.precision(.fractionLength(0)))) }
    /// 人民币：中文「¥1,000 元」，日语「1,000 元」，英语「CN¥1,000」
    static func cny(_ v: Double) -> String { L("¥%@ 元", v.formatted(.number.precision(.fractionLength(0...2)))) }
    static func money(_ v: Double, _ currency: String) -> String { currency == "CNY" ? cny(v) : yen(v) }
    static func rate(_ v: Double) -> String { v > 0 ? v.formatted(.number.precision(.fractionLength(4))) : "-" }
    static func month(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: L10n.locale).year().month(.wide)) }
    static func day(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: L10n.locale).month().day().weekday(.abbreviated)) }
    /// 只有月日：「12月26日」
    static func monthDay(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: L10n.locale).month().day()) }
    /// 带年份：「2025年12月26日」
    static func fullDay(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: L10n.locale).year().month().day()) }
    /// 「2026 年」/「2026年」/「2026」
    static func year(_ y: Int) -> String { L("%@ 年", String(y)) }
    /// 只有月份：「3月」/「Mar」
    static func monthOnly(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: L10n.locale).month(.abbreviated)) }
    /// 分类、账户名在数据库里存的是中文，显示时翻译
    static func category(_ c: String) -> String { L(c) }

    /// 带正负号的金额：+¥1,234 / −¥1,234
    static func signedYen(_ v: Double) -> String {
        let n = v.formatted(.number.precision(.fractionLength(0)))
        return (v > 0 ? "+¥" : v < 0 ? "−¥" : "¥") + n.replacingOccurrences(of: "-", with: "")
    }
    /// 美元：$1,234.56
    static func usd(_ v: Double) -> String {
        "$" + v.formatted(.number.precision(.fractionLength(2)))
    }
    /// 带正负号的美元：+$1,234.56 / −$1,234.56
    static func signedUSD(_ v: Double) -> String {
        let n = abs(v).formatted(.number.precision(.fractionLength(2)))
        return (v > 0 ? "+$" : v < 0 ? "−$" : "$") + n
    }
    /// 按币种显示：美股 $1,234.56，其它 ¥1,234
    static func native(_ v: Double, _ currency: String) -> String {
        currency == "USD" ? usd(v) : jpy(v)
    }
    /// 按币种带正负号
    static func signedNative(_ v: Double, _ currency: String) -> String {
        currency == "USD" ? signedUSD(v) : signedYen(v)
    }

    /// 百分比：+4.2% / −1.45%
    static func pct(_ v: Double, digits: Int = 1) -> String {
        let n = abs(v * 100).formatted(.number.precision(.fractionLength(digits)))
        return (v > 0 ? "+" : v < 0 ? "−" : "") + n + "%"
    }
    /// 不带正负号的百分比（胜率这类）：75.0%
    static func ratio(_ v: Double, digits: Int = 1) -> String {
        abs(v * 100).formatted(.number.precision(.fractionLength(digits))) + "%"
    }
    /// 股票数量：股票按「股」，基金按「口」
    static func shares(_ v: Double, market: String) -> String {
        let n = v.formatted(.number.precision(.fractionLength(0...2)))
        return market == "FUND" ? L("%@ 口", n) : L("%@ 股", n)
    }
}

extension Double {
    /// 保留几位小数（金额一律两位）
    func rounded(to digits: Int) -> Double {
        let m = pow(10.0, Double(digits))
        return (self * m).rounded() / m
    }
}
