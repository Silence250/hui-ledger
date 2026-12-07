import Foundation
import SwiftData

/// 按还款方式、利率、期数算出以后每期要还多少（和银行"贷款试算"的算法一样）
enum LoanSchedule {
    struct Item {
        var date: Date
        var amount: Double
        var principal: Double
        var interest: Double
    }

    /// - principal: 现在剩余本金
    /// - annualRate: 年利率，百分数（3.2 表示 3.2%）
    /// - months: 剩余期数
    /// - method: 1 等额本息，2 等额本金，3 先息后本
    /// - firstDate: 下一期还款日（之后每月同一天，小月按月末）
    /// - payment: 等额本息时银行给的月供（截图上的"本期应还"）。银行在利率调整时定下月供、之后不变，
    ///   用它推算和银行的计划一分不差；不给就按公式算
    static func generate(principal: Double, annualRate: Double, months: Int, method: Int, firstDate: Date,
                         payment: Double? = nil, calendar: Calendar = .current) -> [Item] {
        guard principal > 0, months > 0 else { return [] }
        let r = annualRate / 100 / 12
        let day = calendar.component(.day, from: firstDate)
        func date(_ k: Int) -> Date {
            guard let m = calendar.date(byAdding: .month, value: k, to: firstDate) else { return firstDate }
            var c = calendar.dateComponents([.year, .month, .hour], from: m)
            let n = calendar.range(of: .day, in: .month, for: m)?.count ?? 28
            c.day = min(day, n)
            return calendar.date(from: c) ?? m
        }
        func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

        var out: [Item] = []
        var bal = principal
        switch method {
        case 1:   // 等额本息：每期金额相同，利息 = 剩余本金 × 月利率
            let pmt = payment.flatMap { $0 > principal * r ? $0 : nil } ?? (r > 0 ? round2(principal * r * pow(1 + r, Double(months)) / (pow(1 + r, Double(months)) - 1))
                            : round2(principal / Double(months)))
            for k in 0..<months {
                let interest = round2(bal * r)
                var p = round2(pmt - interest)
                if k == months - 1 { p = round2(bal) }
                bal = round2(bal - p)
                out.append(Item(date: date(k), amount: round2(p + interest), principal: p, interest: interest))
            }
        case 2:   // 等额本金：每期还一样多的本金，利息越来越少
            let each = round2(principal / Double(months))
            for k in 0..<months {
                let interest = round2(bal * r)
                let p = k == months - 1 ? round2(bal) : each
                bal = round2(bal - p)
                out.append(Item(date: date(k), amount: round2(p + interest), principal: p, interest: interest))
            }
        case 3:   // 先息后本：每期只还利息，最后一期连本带息
            for k in 0..<months {
                let interest = round2(principal * r)
                let p = k == months - 1 ? round2(principal) : 0
                out.append(Item(date: date(k), amount: round2(p + interest), principal: p, interest: interest))
            }
        default:
            return []
        }
        return out
    }
}

extension Loan {
    /// 用来算剩余计划的本金：优先用平台给的"剩余本金"
    var planPrincipal: Double {
        if balancePrincipal >= 0 { return balancePrincipal }
        return max(0, borrowedCNY - paidPrincipal)
    }

    /// 剩下的期数：优先用截图里的"剩余期数"，否则按还款日往后数到贷款结束
    var planMonths: Int {
        if remainingMonths > 0 { return remainingMonths }
        guard let end = loanEndDate else { return 0 }
        let c = Calendar.current.dateComponents([.month], from: Date(), to: end)
        return max(0, (c.year ?? 0) * 12 + (c.month ?? 0))
    }

    var loanEndDate: Date? {
        guard termMonths > 0, startDate > Date.distantPast else { return nil }
        return Calendar.current.date(byAdding: .month, value: termMonths, to: startDate)
    }

    /// 按还款方式 + 利率 + 期数自己算出的剩余每期（房贷这类不用一期一期截图）
    func scheduledPlan(calendar: Calendar = .current) -> [LoanSchedule.Item] {
        // 先息后本：通常是每一笔借款各自算，利息 = 这笔本金 × 月利率，最后一期连本带利
        if repayMethod == .interestOnly, hasDraws {
            let items = drawsBySchedule(calendar: calendar)
            if !items.isEmpty { return items }
        }
        guard repayMethod != .none, annualRate > 0, planMonths > 0, planPrincipal > 0 else { return [] }
        let today = calendar.startOfDay(for: Date())
        let first = nextDueDate(after: today) ?? Self.nextDate(day: dueDay > 0 ? dueDay : 1, after: today) ?? today
        return LoanSchedule.generate(principal: planPrincipal, annualRate: annualRate, months: planMonths,
                                     method: method, firstDate: first,
                                     payment: monthlyCNY > 0 ? monthlyCNY : nil, calendar: calendar)
    }

    /// 先息后本：每一笔在还的借款各算各的，同一天的加在一起
    func drawsBySchedule(calendar: Calendar = .current) -> [LoanSchedule.Item] {
        let open = (draws ?? []).filter { !$0.isPaidOff }
        guard !open.isEmpty else { return [] }
        var byDate: [Date: (amount: Double, principal: Double, interest: Double)] = [:]
        for d in open {
            let rate = d.annualRate >= 0 ? d.annualRate : annualRate
            guard rate > 0 else { continue }
            let months = d.periodsLeft > 0 ? d.periodsLeft : planMonths
            guard months > 0 else { continue }
            let first = d.nextDueDate > Date.distantPast ? d.nextDueDate : (nextDueDate() ?? Date())
            for x in LoanSchedule.generate(principal: d.amountCNY, annualRate: rate, months: months,
                                           method: RepayMethod.interestOnly.rawValue, firstDate: first,
                                           calendar: calendar) {
                let key = calendar.startOfDay(for: x.date)
                let old = byDate[key] ?? (0, 0, 0)
                byDate[key] = (old.amount + x.amount, old.principal + x.principal, old.interest + x.interest)
            }
        }
        return byDate.keys.sorted().map { k in
            let v = byDate[k]!
            return LoanSchedule.Item(date: k, amount: r2(v.amount), principal: r2(v.principal), interest: r2(v.interest))
        }
    }

    private func r2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /// 第一期在还的借款明细（房贷只有一笔）
    var firstOpenDraw: LoanDraw? {
        (draws ?? []).filter { !$0.isPaidOff }.min { $0.date < $1.date }
    }

    /// 按还款方式重算还款计划：只换掉今天以后的，以前的还款记录不动
    func rebuildDues(context: ModelContext) {
        // 先算出新计划；算不出来（没填利率/期数）就原样保留，别把平台给的精确计划删了
        let items = scheduledPlan().filter { $0.amount > 0 }
        guard !items.isEmpty else { return }
        // 全部换掉：包括上一次自动算的，也包括从平台截图导进来的精确计划，避免两份叠在一起
        for d in dues ?? [] { context.delete(d) }
        for x in items {
            let d = LoanDue(date: x.date, amountCNY: x.amount, loan: self)
            d.principalPart = x.principal
            d.interestPart = x.interest
            d.uid = "due:\(uid):auto:\(Int(x.date.timeIntervalSince1970))"
            context.insert(d)
        }
        try? context.save()
    }
}

/// 银行自动扣款的贷款（房贷等设了还款方式的）：还款日过了、App 里还没有这一期的记录，就按计划自动记一笔，
/// 这样「已还」「剩余本金」「本月还款」会自己往前走，不用每个月重新截图
@MainActor
enum LoanAutoRecord {
    static let prefix = "auto:"

    @discardableResult
    static func run(loans: [Loan], context: ModelContext, now: Date = Date()) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        // 用户删掉过的自动记录不要再补回来
        let tombs = Set(((try? context.fetch(FetchDescriptor<Tombstone>())) ?? []).map(\.uid))
        var n = 0
        for l in loans where l.repayMethod != .none && !l.isClosed && l.hasBalance {
            let reps = l.repayments ?? []
            for d in l.dues ?? [] where d.date < today && d.date > l.balanceDate {
                let uid = prefix + d.uid
                if tombs.contains(uid) || reps.contains(where: { $0.uid == uid }) { continue }
                // 已经有同金额、日期相近（银行可能晚一两天扣）的记录，就不重复记
                if reps.contains(where: { abs($0.amountCNY - d.amountCNY) < 0.01 && abs($0.date.timeIntervalSince(d.date)) < 4 * 86400 }) { continue }
                let r = Repayment(date: d.date, amountCNY: d.amountCNY, note: L("按还款计划自动记录"), loan: l)
                r.uid = uid
                r.principalPart = d.principalPart
                r.interestPart = d.interestPart
                context.insert(r)
                n += 1
            }
        }
        if n > 0 { try? context.save() }
        return n
    }
}
