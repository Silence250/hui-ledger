import Foundation

// MARK: - 银行贷款截图识别（房贷这类：概要页 + 剩余还款计划 + 历史还款记录）
//
// 概要页能直接看出：贷款金额、总期数、剩余期数、利率、还款方式、本期应还、下次还款日、剩余本金。
// 有了这些就不用把 360 期一期一期截下来——剩下的期数按"贷款试算"的算法自己算，
// 再和银行给的每月数字对一遍（用截图里「本期应还」当银行定的月供，算出来一分不差）。
//
// 列表页（剩余 / 历史）每行是：日期 + 应还/已还金额 + 本金|利息。
// 历史页的每行都会录成一条还款记录，带上本金和利息，这样"已付利息"是银行给的准确数字。

struct BankInstallment {
    var date: Date
    var amount: Double?          // 已还 / 应还 金额（截图被挡到时可能没有）
    var principal: Double?
    var interest: Double?
    var paid: Bool               // 历史页（已还）
    var index: Int?              // 行首的期数序号
}

struct LoanBankResult {
    var title: String = ""            // 例如：个人住房贷款
    var loanAmount: Double?
    var termMonths: Int?
    var remainingMonths: Int?
    var rate: Double?                 // 年利率 %
    var floating: Bool?
    var rateResetDate: Date?
    var payment: Double?              // 本期应还（银行定的月供）
    var nextDate: Date?               // 下次还款日
    var method: Int?                  // RepayMethod.rawValue
    var startDate: Date?              // 贷款日期范围开始
    var endDate: Date?
    var remainingPrincipal: Double?
    var installments: [BankInstallment] = []
    var pages: [String] = []

    /// 概要页的信息齐不齐（齐了才能自己算出剩余计划）
    var hasSummary: Bool {
        loanAmount != nil || remainingPrincipal != nil || remainingMonths != nil
    }

    var isEmpty: Bool {
        loanAmount == nil && termMonths == nil && remainingMonths == nil && payment == nil
            && remainingPrincipal == nil && installments.isEmpty
    }

    /// 已还的期数：能数出已还记录就数（最准），否则用 总期数 − 剩余期数
    var paidCount: Int? {
        let n = installments.filter { $0.paid && $0.amount != nil }.count
        if n > 0 { return n }
        if let t = termMonths, let r = remainingMonths, t > r { return t - r }
        return nil
    }

    var paidInstallments: [BankInstallment] {
        installments.filter(\.paid).sorted { $0.date < $1.date }
    }
}

enum LoanBankParser {
    static var cal: Calendar = LoanScreenParser.cal

    static func parse(lines raw: [String], now: Date = Date()) -> LoanBankResult {
        let lines = raw.map(LoanScreenParser.normalize)
        var r = LoanBankResult()
        var lastDateLine: Int? = nil      // 最近一条列表行的下标（本金|利息 行挂在它后面）

        func amount(_ s: String) -> Double? {
            // 必须带两位小数：截断的"6,10"不能当 610
            guard let m = LoanScreenParser.match(s, #"([\d,]+\.\d{2})"#) else { return nil }
            return LoanScreenParser.num(m[1])
        }
        func date(_ s: String) -> Date? {
            guard let m = LoanScreenParser.match(s, #"(20\d{2})\s*/\s*(\d{1,2})\s*/\s*(\d{1,2})"#) else { return nil }
            return LoanScreenParser.make(Int(m[1])!, Int(m[2])!, Int(m[3])!)
        }
        func addPage(_ p: String) { if !r.pages.contains(p) { r.pages.append(p) } }

        for (i, s) in lines.enumerated() {
            let next = i + 1 < lines.count ? lines[i + 1] : ""

            // 标题
            if s.contains("个人住房贷款") || s.contains("住房贷款") { r.title = L("个人住房贷款"); addPage(L("贷款概要")) }

            // 贷款金额（人民币元） + 下一行数字
            if s.contains("贷款金额") {
                r.loanAmount = amount(s) ?? amount(next)
                addPage(L("贷款概要"))
            }
            // 期限 360个月 / 剩余期数 252个月
            if let m = LoanScreenParser.match(s, #"期限\s*(\d{1,3})\s*个月"#) { r.termMonths = Int(m[1]) }
            if let m = LoanScreenParser.match(s, #"剩余期数\s*(\d{1,3})\s*个月"#) { r.remainingMonths = Int(m[1]) }
            if let m = LoanScreenParser.match(s, #"^利率\s*([\d.]+)\s*%"#) { r.rate = Double(m[1]) }
            if s.contains("浮动利率") { r.floating = true } else if s.contains("固定利率") { r.floating = false }
            if s.contains("重定价日期") { r.rateResetDate = date(s) ?? date(next) }
            if s.contains("本期应还") { r.payment = amount(s) ?? amount(next) }
            if let m = LoanScreenParser.match(s, #"还款日\s*(20\d{2}\s*/\s*\d{1,2}\s*/\s*\d{1,2})"#), let d = date(m[1]) {
                r.nextDate = d; addPage(L("贷款概要"))
            }
            if s.contains("还款方式") {
                if let m = LoanScreenParser.match(s, #"按月等额本息|等额本息|等额本金|先息后本|按月付息"#) {
                    r.method = RepayMethod.from(m[0])?.rawValue
                }
                addPage(L("贷款概要"))
            }
            if s.contains("贷款日期范围") {
                let ds = LoanScreenParser.match(s, #"(20\d{2}\s*/\s*\d{1,2}\s*/\s*\d{1,2})\s*[-–~]\s*(20\d{2}\s*/\s*\d{1,2}\s*/\s*\d{1,2})"#)
                r.startDate = ds.flatMap { date($0[1]) }
                r.endDate = ds.flatMap { date($0[2]) }
                addPage(L("贷款概要"))
            }
            if s.contains("剩余应还本金") {
                r.remainingPrincipal = amount(s) ?? amount(next)
                addPage(L("贷款概要"))
            }

            // 列表行：1 2026/11/20 已还6,169.48 ／ 10 2027/09/20 应还款6,169.48
            if let m = LoanScreenParser.match(s, #"(?<![\d,.])(\d{1,3})?\s*(20\d{2}\s*/\s*\d{1,2}\s*/\s*\d{1,2})\s*(应还款?|已还)?"#),
               let d = date(m[2]) {
                let kind = m[3]
                if kind.isEmpty {
                    // 只有数字的行（期数序号），跳过
                } else {
                    var ins = BankInstallment(date: d, amount: nil, paid: kind.contains("已"))
                    if let a = LoanScreenParser.match(s, #"[还]\s*([\d,]+\.\d{2})"#) { ins.amount = LoanScreenParser.num(a[1]) }
                    if !m[1].isEmpty { ins.index = Int(m[1]) }
                    r.installments.append(ins)
                    lastDateLine = r.installments.count - 1
                    addPage(ins.paid ? L("已还记录") : L("剩余还款计划"))
                    continue
                }
            }

            // 本金3,153.33 | 利息3,016.15（挂在上一行后面；"|"有时被认成 1 或 l）
            // 截图上有遮挡时会少了其中一项，那就只填认得出来的那个，后面再补
            if s.contains("本金"), let idx = lastDateLine {
                if let m = LoanScreenParser.match(s, #"本金\s*([\d,]+\.\d{2})"#) {
                    r.installments[idx].principal = LoanScreenParser.num(m[1])
                }
                if let m = LoanScreenParser.match(s, #"利息\s*([\d,]+\.\d{2})"#) {
                    r.installments[idx].interest = LoanScreenParser.num(m[1])
                }
                if let p = r.installments[idx].principal, let it = r.installments[idx].interest {
                    // 合计被挡/认错时，用本金 + 利息 补上
                    if let a = r.installments[idx].amount, abs(a - (p + it)) < 0.02 {
                        // 对得上，保持原样
                    } else {
                        r.installments[idx].amount = ((p + it) * 100).rounded() / 100
                    }
                }
            }
        }

        // 标题里的"还款记录"也当一页
        if lines.contains(where: { $0.contains("还款记录") }) { addPage(L("还款记录")) }
        return r
    }

    /// 多张截图合起来。列表行按"日期 + 是不是已还"去重，重复的保留信息更全的那条
    static func merge(_ input: [LoanBankResult]) -> LoanBankResult? {
        var out = LoanBankResult()
        var any = false
        var map: [String: Int] = [:]
        func key(_ x: BankInstallment) -> String {
            let c = cal.dateComponents([.year, .month, .day], from: x.date)
            return String(format: "%04d%02d%02d:%d", c.year!, c.month!, c.day!, x.paid ? 1 : 0)
        }
        // 按截图顺序看不出先后：剩余计划取期数序号最小的那张当准，其余用第一个非空值
        for r in input {
            if !r.title.isEmpty { out.title = r.title }
            out.loanAmount = r.loanAmount ?? out.loanAmount
            out.termMonths = r.termMonths ?? out.termMonths
            out.remainingMonths = r.remainingMonths ?? out.remainingMonths
            out.rate = r.rate ?? out.rate
            out.floating = r.floating ?? out.floating
            out.rateResetDate = r.rateResetDate ?? out.rateResetDate
            out.payment = r.payment ?? out.payment
            out.nextDate = r.nextDate ?? out.nextDate
            out.method = r.method ?? out.method
            out.startDate = r.startDate ?? out.startDate
            out.endDate = r.endDate ?? out.endDate
            out.remainingPrincipal = r.remainingPrincipal ?? out.remainingPrincipal
            for p in r.pages where !out.pages.contains(p) { out.pages.append(p) }

            var seen: [String: Int] = [:]
            for x in r.installments {
                let k = key(x)
                if let idx = map[k] {
                    // 同一条在别的截图里又出现：补上缺的信息（同一屏里两次出现的不合）
                    if seen[k] == nil {
                        seen[k] = 1
                        if out.installments[idx].amount == nil { out.installments[idx].amount = x.amount }
                        if out.installments[idx].principal == nil { out.installments[idx].principal = x.principal }
                        if out.installments[idx].interest == nil { out.installments[idx].interest = x.interest }
                    }
                } else {
                    seen[k] = 1
                    map[k] = out.installments.count
                    out.installments.append(x)
                }
            }
            any = true
        }
        if !any { return nil }
        out.installments.sort { $0.date < $1.date }
        fillMissingParts(&out)
        return out.isEmpty ? nil : out
    }

    /// 有遮挡的行只认出一半：能用合计减出来就算，算不出来就按前后两期插值（本金每月只涨一点点）
    static func fillMissingParts(_ r: inout LoanBankResult) {
        for i in r.installments.indices {
            let x = r.installments[i]
            if let a = x.amount {
                if let p = x.principal, x.interest == nil {
                    r.installments[i].interest = ((a - p) * 100).rounded() / 100
                } else if let it = x.interest, x.principal == nil {
                    r.installments[i].principal = ((a - it) * 100).rounded() / 100
                }
            }
        }
        for i in r.installments.indices where r.installments[i].principal == nil {
            guard let a = r.installments[i].amount else { continue }
            let before = (0..<i).reversed().first { r.installments[$0].principal != nil && r.installments[$0].paid == r.installments[i].paid }
            let after = ((i + 1)..<r.installments.count).first { r.installments[$0].principal != nil && r.installments[$0].paid == r.installments[i].paid }
            let p: Double?
            switch (before, after) {
            case let (b?, a?): p = (r.installments[b].principal! + r.installments[a].principal!) / 2
            case let (b?, nil): p = r.installments[b].principal
            case let (nil, a?): p = r.installments[a].principal
            default: p = nil
            }
            if let p {
                r.installments[i].principal = (p * 100).rounded() / 100
                r.installments[i].interest = ((a - p) * 100).rounded() / 100
            }
        }
    }
}
