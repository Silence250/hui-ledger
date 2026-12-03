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

    init(date: Date, cnyAmount: Double, jpyAmount: Double, feeJPY: Double = 0, quotedRate: Double = 0, note: String = "", source: String = "manual") {
        self.date = date
        self.cnyAmount = cnyAmount
        self.jpyAmount = jpyAmount
        self.feeJPY = feeJPY
        self.quotedRate = quotedRate
        self.note = note
        self.source = source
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
    @Relationship(deleteRule: .cascade, inverse: \Repayment.loan) var repayments: [Repayment]? = []

    init(name: String, lender: String = "", principalCNY: Double, monthlyCNY: Double = 0, dueDay: Int = 0, note: String = "") {
        self.name = name
        self.lender = lender
        self.principalCNY = principalCNY
        self.monthlyCNY = monthlyCNY
        self.dueDay = dueDay
        self.note = note
    }

    var paidCNY: Double { (repayments ?? []).reduce(0) { $0 + $1.amountCNY } }
    var remainingCNY: Double { max(0, principalCNY - paidCNY) }
    var progress: Double { principalCNY > 0 ? min(1, paidCNY / principalCNY) : 0 }

    /// 下一次还款日（只对设置了每月还款日的借款有效）
    func nextDueDate(after now: Date = Date()) -> Date? {
        guard dueDay > 0, !isClosed else { return nil }
        return Self.nextDate(day: dueDay, after: now)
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

/// 一次还款（人民币）
@Model final class Repayment {
    var date: Date = Date()
    var amountCNY: Double = 0
    var note: String = ""
    var loan: Loan?

    init(date: Date, amountCNY: Double, note: String = "", loan: Loan?) {
        self.date = date
        self.amountCNY = amountCNY
        self.note = note
        self.loan = loan
    }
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

    init(date: Date, amount: Double, currency: String, kind: Int = 0, category: String = "其他支出", account: String = "现金", memo: String = "", sourceKey: String = "") {
        self.date = date
        self.amount = amount
        self.currency = currency
        self.kind = kind
        self.category = category
        self.account = account
        self.memo = memo
        self.sourceKey = sourceKey
    }

    var isExpense: Bool { kind == 0 }
}

enum Currency: String, CaseIterable, Identifiable {
    case jpy = "JPY", cny = "CNY"
    var id: String { rawValue }
    var symbol: String { self == .jpy ? "円" : "元" }
    var label: String { self == .jpy ? "日元" : "人民币" }
}

enum Fmt {
    static func jpy(_ v: Double) -> String { "¥" + v.formatted(.number.precision(.fractionLength(0))) }
    static func cny(_ v: Double) -> String { "¥" + v.formatted(.number.precision(.fractionLength(0...2))) + " 元" }
    static func money(_ v: Double, _ currency: String) -> String { currency == "CNY" ? cny(v) : jpy(v) + " 円" }
    static func rate(_ v: Double) -> String { v > 0 ? v.formatted(.number.precision(.fractionLength(4))) : "-" }
    static func month(_ d: Date) -> String { d.formatted(.dateTime.year().month(.wide)) }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.month().day().weekday(.abbreviated)) }
}
