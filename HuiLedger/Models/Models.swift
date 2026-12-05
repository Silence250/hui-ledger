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
    var hasDraws: Bool { !(draws ?? []).isEmpty }
    var hasBalance: Bool { balanceCNY >= 0 }
    /// 累计借了多少：有明细就按明细加总
    var borrowedCNY: Double { hasDraws ? (draws ?? []).reduce(0) { $0 + $1.amountCNY } : principalCNY }
    /// 截图那天之后又还的钱
    var paidAfterBalance: Double {
        (repayments ?? []).filter { $0.date > balanceDate }
            .reduce(0) { $0 + ($1.principalPart >= 0 ? $1.principalPart : $1.amountCNY) }
    }
    /// 还剩：有平台给的数字就用它（再减掉之后还的），否则 借款总额 − 已还
    var remainingCNY: Double {
        if isClosed { return 0 }
        if hasBalance { return max(0, balanceCNY - paidAfterBalance) }
        return max(0, principalCNY - paidCNY)
    }
    /// 进度：知道本金/利息拆分就按本金算（房贷利息比本金多，按总额算会虚高）
    var progress: Double {
        if paidPrincipal > 0, borrowedCNY > 0 { return min(1, paidPrincipal / borrowedCNY) }
        if hasBalance { let t = paidCNY + remainingCNY; return t > 0 ? min(1, paidCNY / t) : 0 }
        return principalCNY > 0 ? min(1, paidCNY / principalCNY) : 0
    }
    /// 估算利息 = 已还 + 还欠 − 借的（只有平台给了还欠数字时才算得出）
    /// 房贷这类有本金/利息拆分的，直接就是银行给的已付利息
    var interestEstimate: Double? {
        if paidInterest > 0, repayMethod != .none { return paidInterest }
        guard hasBalance, hasDraws || principalCNY > 0, paidCNY > 0 else { return nil }
        let v = paidCNY + remainingCNY - borrowedCNY
        return v >= 0 ? v : nil
    }
    /// 已还 + 还剩 比借的还少：说明还款记录没导全
    var repaymentsLookIncomplete: Bool {
        hasBalance && hasDraws && paidCNY + remainingCNY < borrowedCNY - 1
    }

    var repayMethod: RepayMethod { RepayMethod(rawValue: method) ?? .none }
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
    /// 从截图里的文字认出来
    static func from(_ text: String) -> RepayMethod? {
        if text.contains("等额本息") { return .annuity }
        if text.contains("等额本金") { return .equalPrincipal }
        if text.contains("先息后本") || text.contains("按月付息") { return .interestOnly }
        return nil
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
}
