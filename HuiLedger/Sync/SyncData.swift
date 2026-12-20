import Foundation
import SwiftData

// MARK: - 同步数据：快照、合并、自动记录修改时间和删除
//
// 规则很简单：
// - 每条记录有固定的 uid 和最后修改时间 updatedAt，两边都有时保留较新的那份
// - 删除时留一条 Tombstone（删除记录），对方收到后也删掉；删除比修改晚才生效
// - 本机修改时由 SyncHooks 自动更新 updatedAt / 生成 Tombstone，界面代码不用管

/// 能同步的模型
protocol SyncModel: PersistentModel {
    associatedtype DTO: SyncDTO
    var uid: String { get set }
    var updatedAt: Date { get set }
    var dto: DTO { get }
    func apply(_ d: DTO, env: MergeEnv)
    static func make(_ d: DTO, env: MergeEnv) -> Self
    static var kind: String { get }
}

protocol SyncDTO: Codable {
    var uid: String { get }
    var updatedAt: Date { get }
}

/// 合并时的上下文：还款要按 uid 找到对应的借款
final class MergeEnv {
    var loans: [String: Loan] = [:]
}

struct ExchangeDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, cnyAmount: Double, jpyAmount: Double, feeJPY: Double, quotedRate: Double
    var note: String, source: String, createdAt: Date
}

struct CreditCardDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var bank: String, last4: String, amountCNY: Double, dueDate: Date
    var minimumCNY: Double?, isPaid: Bool, paidDate: Date?, note: String, source: String, createdAt: Date
}

struct CardPaymentDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountCNY: Double, bank: String, last4: String, dueDate: Date, note: String
}

struct LoanDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var name: String, lender: String, principalCNY: Double, monthlyCNY: Double, dueDay: Int
    var startDate: Date, note: String, isClosed: Bool, createdAt: Date
    var balanceCNY: Double?, balancePrincipal: Double?, balanceDate: Date?   // 后加的字段
    var method: Int?, annualRate: Double?, termMonths: Int?, remainingMonths: Int?, rateResetDate: Date?
    var isFixed: Bool? = nil   // 每月固定支出（0.37 加的；旧版本没有这个键）
}

struct LoanDrawDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountCNY: Double, status: Int, owedCNY: Double, method: String, periodsLeft: Int, loanUID: String?
    var annualRate: Double?, nextDueDate: Date?
    // 后加的字段（同步时带过去，老版本的记录里没有就当不知道）
    var termMonths: Int?, paidPeriods: Int?, principalLeftCNY: Double?, interestLeftCNY: Double?
}

struct LoanDueDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountCNY: Double, loanUID: String?
    var principalPart: Double?, interestPart: Double?
}

struct RepaymentDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountCNY: Double, note: String, loanUID: String?
    var principalPart: Double?, interestPart: Double?
}

struct LedgerDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amount: Double, currency: String, kind: Int
    var category: String, account: String, memo: String, sourceKey: String
    var seriesID: String?            // 后加的字段，旧备份里没有
}

struct StockDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var code: String, name: String, market: String, account: String
    var shares: Double, avgCost: Double, currency: String, price: Double
    var valueJPY: Double, pnlJPY: Double, snapshotDate: Date, note: String, isClosed: Bool
    var codeKey: String?
    var prevPrice: Double?, dayChangeJPY: Double?, fxRate: Double?
}

struct StockSnapshotDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, totalValueJPY: Double, totalCostJPY: Double, totalPnlJPY: Double
    var dayChangeJPY: Double?, lines: [StockLineDTO]?
}

struct StockLineDTO: Codable {
    var uid: String, codeKey: String, name: String, valueJPY: Double, pnlJPY: Double
}

struct RealizedPLDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var tradeDate: Date, settleDate: Date
    var code: String, name: String, market: String, account: String, side: Int
    var quantity: Double, priceNative: Double, currency: String
    var amountJPY: Double, costJPY: Double, profitJPY: Double, fxRate: Double
    var source: String, note: String, codeKey: String?
}

struct DividendDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var codeKey: String, name: String, recordDate: Date, perShare: Double, shares: Double
    var amountJPY: Double, payDate: Date, status: Int, note: String
    // 0.34 起：以前同步 / 备份只带上面这些，税后金额、币种、来源等都丢了（恢复后「税后」只能按估算）。
    // 全是可选：老版本的备份和同步数据没有这些字段，照样能读
    var kind: String?, account: String?, currency: String?
    var grossJPY: Double?, foreignTaxJPY: Double?, taxJPY: Double?, netJPY: Double?
    var recordDateKnown: Bool?, source: String?, needsReview: Bool?, perYearJPY: Double?
}

struct CashFlowDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountJPY: Double, note: String, source: String
}

struct TombDTO: Codable {
    var uid: String, kind: String, deletedAt: Date
}

struct SyncSnapshot: Codable {
    var deviceID: String
    var deviceName: String
    var exchanges: [ExchangeDTO]
    var loans: [LoanDTO]
    var repayments: [RepaymentDTO]
    var ledger: [LedgerDTO]
    var tombs: [TombDTO]
    var draws: [LoanDrawDTO]? = nil     // 后加的，旧备份里没有
    var dues: [LoanDueDTO]? = nil
    var stocks: [StockDTO]? = nil       // 股票（更新版本加的）
    var stockSnapshots: [StockSnapshotDTO]? = nil
    var dividends: [DividendDTO]? = nil
    var realizedPLs: [RealizedPLDTO]? = nil   // 已实现损益（更新版本加的）
    var cashFlows: [CashFlowDTO]? = nil       // 入金 / 出金（更新版本加的）
    var creditCards: [CreditCardDTO]? = nil   // 信用卡账单（更新版本加的）
    var cardPayments: [CardPaymentDTO]? = nil // 信用卡还款记录（0.36 加的）
    /// 这台设备上一次「从备份恢复」的时间（0.38 加的）。对方收到后，自己在这之前留下的、
    /// 针对这份快照里现有记录的删除记录作废——否则一台恢复过、另一台还拿旧的删除记录拒收，两边永远对不上
    var restoredAt: Date? = nil

    /// 这份快照里所有记录的 uid
    var allUIDs: Set<String> {
        var u = Set<String>()
        u.formUnion(exchanges.map(\.uid)); u.formUnion(loans.map(\.uid)); u.formUnion(repayments.map(\.uid))
        u.formUnion(ledger.map(\.uid)); u.formUnion((draws ?? []).map(\.uid)); u.formUnion((dues ?? []).map(\.uid))
        u.formUnion((stocks ?? []).map(\.uid)); u.formUnion((stockSnapshots ?? []).map(\.uid))
        u.formUnion((dividends ?? []).map(\.uid)); u.formUnion((realizedPLs ?? []).map(\.uid))
        u.formUnion((cashFlows ?? []).map(\.uid)); u.formUnion((creditCards ?? []).map(\.uid))
        u.formUnion((cardPayments ?? []).map(\.uid))
        return u
    }
}

extension CardPayment: SyncModel {
    static var kind: String { "CardPayment" }
    var dto: CardPaymentDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amountCNY: amountCNY, bank: bank, last4: last4,
              dueDate: dueDate, note: note)
    }
    func apply(_ d: CardPaymentDTO, env: MergeEnv) {
        date = d.date; amountCNY = d.amountCNY; bank = d.bank; last4 = d.last4; dueDate = d.dueDate; note = d.note
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: CardPaymentDTO, env: MergeEnv) -> CardPayment {
        let x = CardPayment(date: d.date, amountCNY: d.amountCNY, bank: d.bank, last4: d.last4)
        x.apply(d, env: env)
        return x
    }
}

extension CreditCard: SyncModel {
    static var kind: String { "CreditCard" }
    var dto: CreditCardDTO {
        .init(uid: uid, updatedAt: updatedAt, bank: bank, last4: last4, amountCNY: amountCNY, dueDate: dueDate,
              minimumCNY: minimumCNY, isPaid: isPaid, paidDate: paidDate, note: note, source: source, createdAt: createdAt)
    }
    func apply(_ d: CreditCardDTO, env: MergeEnv) {
        bank = d.bank; last4 = d.last4; amountCNY = d.amountCNY; dueDate = d.dueDate
        minimumCNY = d.minimumCNY ?? -1; isPaid = d.isPaid; paidDate = d.paidDate ?? .distantPast
        note = d.note; source = d.source; createdAt = d.createdAt
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: CreditCardDTO, env: MergeEnv) -> CreditCard {
        let c = CreditCard(bank: d.bank, last4: d.last4)
        c.apply(d, env: env)
        return c
    }
}

extension Exchange: SyncModel {
    static var kind: String { "Exchange" }
    var dto: ExchangeDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, cnyAmount: cnyAmount, jpyAmount: jpyAmount, feeJPY: feeJPY,
              quotedRate: quotedRate, note: note, source: source, createdAt: createdAt)
    }
    func apply(_ d: ExchangeDTO, env: MergeEnv) {
        date = d.date; cnyAmount = d.cnyAmount; jpyAmount = d.jpyAmount; feeJPY = d.feeJPY
        quotedRate = d.quotedRate; note = d.note; source = d.source; createdAt = d.createdAt
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: ExchangeDTO, env: MergeEnv) -> Exchange {
        let e = Exchange(date: d.date, cnyAmount: d.cnyAmount, jpyAmount: d.jpyAmount)
        e.apply(d, env: env)
        return e
    }
}

extension Loan: SyncModel {
    static var kind: String { "Loan" }
    var dto: LoanDTO {
        .init(uid: uid, updatedAt: updatedAt, name: name, lender: lender, principalCNY: principalCNY, monthlyCNY: monthlyCNY,
              dueDay: dueDay, startDate: startDate, note: note, isClosed: isClosed, createdAt: createdAt,
              balanceCNY: balanceCNY, balancePrincipal: balancePrincipal, balanceDate: balanceDate,
              method: method, annualRate: annualRate, termMonths: termMonths, remainingMonths: remainingMonths,
              rateResetDate: rateResetDate, isFixed: isFixed)
    }
    func apply(_ d: LoanDTO, env: MergeEnv) {
        name = d.name; lender = d.lender; principalCNY = d.principalCNY; monthlyCNY = d.monthlyCNY; dueDay = d.dueDay
        startDate = d.startDate; note = d.note; isClosed = d.isClosed; createdAt = d.createdAt
        balanceCNY = d.balanceCNY ?? -1; balancePrincipal = d.balancePrincipal ?? -1; balanceDate = d.balanceDate ?? .distantPast
        method = d.method ?? 0; annualRate = d.annualRate ?? 0; termMonths = d.termMonths ?? 0
        remainingMonths = d.remainingMonths ?? 0; rateResetDate = d.rateResetDate ?? .distantPast
        // 旧版本发来的没有这个键：保留本机的，不要被旧版本改回普通借款
        if let f = d.isFixed { isFixed = f }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: LoanDTO, env: MergeEnv) -> Loan {
        let l = Loan(name: d.name, principalCNY: d.principalCNY)
        l.apply(d, env: env)
        return l
    }
}

extension Repayment: SyncModel {
    static var kind: String { "Repayment" }
    var dto: RepaymentDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amountCNY: amountCNY, note: note, loanUID: loan?.uid,
              principalPart: principalPart, interestPart: interestPart)
    }
    func apply(_ d: RepaymentDTO, env: MergeEnv) {
        date = d.date; amountCNY = d.amountCNY; note = d.note
        principalPart = d.principalPart ?? -1; interestPart = d.interestPart ?? -1
        loan = d.loanUID.flatMap { env.loans[$0] }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: RepaymentDTO, env: MergeEnv) -> Repayment {
        let r = Repayment(date: d.date, amountCNY: d.amountCNY, loan: nil)
        r.apply(d, env: env)
        return r
    }
}

extension LoanDraw: SyncModel {
    static var kind: String { "LoanDraw" }
    var dto: LoanDrawDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amountCNY: amountCNY, status: status, owedCNY: owedCNY,
              method: method, periodsLeft: periodsLeft, loanUID: loan?.uid,
              annualRate: annualRate, nextDueDate: nextDueDate,
              termMonths: termMonths, paidPeriods: paidPeriods,
              principalLeftCNY: principalLeftCNY, interestLeftCNY: interestLeftCNY)
    }
    func apply(_ d: LoanDrawDTO, env: MergeEnv) {
        date = d.date; amountCNY = d.amountCNY; status = d.status; owedCNY = d.owedCNY; method = d.method; periodsLeft = d.periodsLeft
        annualRate = d.annualRate ?? -1; nextDueDate = d.nextDueDate ?? .distantPast
        termMonths = d.termMonths ?? 0; paidPeriods = d.paidPeriods ?? 0
        principalLeftCNY = d.principalLeftCNY ?? -1; interestLeftCNY = d.interestLeftCNY ?? -1
        loan = d.loanUID.flatMap { env.loans[$0] }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: LoanDrawDTO, env: MergeEnv) -> LoanDraw {
        let x = LoanDraw(date: d.date, amountCNY: d.amountCNY, loan: nil)
        x.apply(d, env: env)
        return x
    }
}

extension LoanDue: SyncModel {
    static var kind: String { "LoanDue" }
    var dto: LoanDueDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amountCNY: amountCNY, loanUID: loan?.uid,
              principalPart: principalPart, interestPart: interestPart)
    }
    func apply(_ d: LoanDueDTO, env: MergeEnv) {
        date = d.date; amountCNY = d.amountCNY
        principalPart = d.principalPart ?? -1; interestPart = d.interestPart ?? -1
        loan = d.loanUID.flatMap { env.loans[$0] }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: LoanDueDTO, env: MergeEnv) -> LoanDue {
        let x = LoanDue(date: d.date, amountCNY: d.amountCNY, loan: nil)
        x.apply(d, env: env)
        return x
    }
}

extension LedgerEntry: SyncModel {
    static var kind: String { "LedgerEntry" }
    var dto: LedgerDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amount: amount, currency: currency, kind: kind,
              category: category, account: account, memo: memo, sourceKey: sourceKey, seriesID: seriesID)
    }
    func apply(_ d: LedgerDTO, env: MergeEnv) {
        date = d.date; amount = d.amount; currency = d.currency; kind = d.kind
        category = d.category; account = d.account; memo = d.memo; sourceKey = d.sourceKey
        seriesID = d.seriesID ?? ""
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: LedgerDTO, env: MergeEnv) -> LedgerEntry {
        let e = LedgerEntry(date: d.date, amount: d.amount, currency: d.currency)
        e.apply(d, env: env)
        return e
    }
}

extension Stock: SyncModel {
    static var kind: String { "Stock" }
    var dto: StockDTO {
        .init(uid: uid, updatedAt: updatedAt, code: code, name: name, market: market, account: account,
              shares: shares, avgCost: avgCost, currency: currency, price: price,
              valueJPY: valueJPY, pnlJPY: pnlJPY, snapshotDate: snapshotDate, note: note, isClosed: isClosed,
              codeKey: codeKey, prevPrice: prevPrice, dayChangeJPY: dayChangeJPY, fxRate: fxRate)
    }
    func apply(_ d: StockDTO, env: MergeEnv) {
        code = d.code; name = d.name; market = d.market; account = d.account
        shares = d.shares; avgCost = d.avgCost; currency = d.currency; price = d.price
        valueJPY = d.valueJPY; pnlJPY = d.pnlJPY; snapshotDate = d.snapshotDate; note = d.note; isClosed = d.isClosed
        codeKey = d.codeKey ?? (d.code.isEmpty ? d.name : d.code)
        prevPrice = d.prevPrice ?? -1; dayChangeJPY = d.dayChangeJPY ?? 0; fxRate = d.fxRate ?? 0
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: StockDTO, env: MergeEnv) -> Stock {
        let s = Stock(code: d.code, name: d.name, market: d.market, currency: d.currency)
        s.apply(d, env: env)
        return s
    }
}

extension StockSnapshot: SyncModel {
    static var kind: String { "StockSnapshot" }
    var dto: StockSnapshotDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, totalValueJPY: totalValueJPY, totalCostJPY: totalCostJPY,
              totalPnlJPY: totalPnlJPY, dayChangeJPY: dayChangeJPY,
              lines: (lines ?? []).map { StockLineDTO(uid: $0.uid, codeKey: $0.codeKey, name: $0.name, valueJPY: $0.valueJPY, pnlJPY: $0.pnlJPY) })
    }
    func apply(_ d: StockSnapshotDTO, env: MergeEnv) {
        date = d.date; totalValueJPY = d.totalValueJPY; totalCostJPY = d.totalCostJPY
        totalPnlJPY = d.totalPnlJPY; dayChangeJPY = d.dayChangeJPY ?? 0
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: StockSnapshotDTO, env: MergeEnv) -> StockSnapshot {
        let s = StockSnapshot(date: d.date)
        s.apply(d, env: env)
        return s
    }
}

extension StockSnapshotLine {
    /// 快照里的明细跟着快照一起同步：快照更新时整体重建（明细本身不带时间戳，单独合并没有意义）
    static func rebuild(_ snap: StockSnapshot, lines: [StockLineDTO], in ctx: ModelContext) {
        for old in snap.lines ?? [] { ctx.delete(old) }
        snap.lines = lines.map { l in
            let x = StockSnapshotLine(codeKey: l.codeKey, name: l.name, valueJPY: l.valueJPY, pnlJPY: l.pnlJPY)
            x.uid = l.uid
            x.snapshot = snap
            ctx.insert(x)
            return x
        }
    }
}

extension Dividend: SyncModel {
    static var kind: String { "Dividend" }
    var dto: DividendDTO {
        .init(uid: uid, updatedAt: updatedAt, codeKey: codeKey, name: name, recordDate: recordDate,
              perShare: perShare, shares: shares, amountJPY: amountJPY, payDate: payDate, status: status, note: note,
              kind: kind, account: account, currency: currency,
              grossJPY: grossJPY, foreignTaxJPY: foreignTaxJPY, taxJPY: taxJPY, netJPY: netJPY,
              recordDateKnown: recordDateKnown, source: source, needsReview: needsReview, perYearJPY: perYearJPY)
    }
    func apply(_ d: DividendDTO, env: MergeEnv) {
        codeKey = d.codeKey; name = d.name; recordDate = d.recordDate; perShare = d.perShare; shares = d.shares
        amountJPY = d.amountJPY; payDate = d.payDate; status = d.status; note = d.note
        if let v = d.kind { kind = v }
        if let v = d.account { account = v }
        if let v = d.currency { currency = v }
        if let v = d.grossJPY { grossJPY = v }
        if let v = d.foreignTaxJPY { foreignTaxJPY = v }
        if let v = d.taxJPY { taxJPY = v }
        if let v = d.netJPY { netJPY = v }
        if let v = d.recordDateKnown { recordDateKnown = v }
        if let v = d.source { source = v }
        if let v = d.needsReview { needsReview = v }
        if let v = d.perYearJPY { perYearJPY = v }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: DividendDTO, env: MergeEnv) -> Dividend {
        let x = Dividend(codeKey: d.codeKey, name: d.name, recordDate: d.recordDate, perShare: d.perShare, shares: d.shares)
        x.apply(d, env: env)
        return x
    }
}

extension RealizedPL: SyncModel {
    static var kind: String { "RealizedPL" }
    var dto: RealizedPLDTO {
        .init(uid: uid, updatedAt: updatedAt, tradeDate: tradeDate, settleDate: settleDate,
              code: code, name: name, market: market, account: account, side: side,
              quantity: quantity, priceNative: priceNative, currency: currency,
              amountJPY: amountJPY, costJPY: costJPY, profitJPY: profitJPY, fxRate: fxRate,
              source: source, note: note, codeKey: codeKey)
    }
    func apply(_ d: RealizedPLDTO, env: MergeEnv) {
        tradeDate = d.tradeDate; settleDate = d.settleDate
        code = d.code; name = d.name; market = d.market; account = d.account; side = d.side
        quantity = d.quantity; priceNative = d.priceNative; currency = d.currency
        amountJPY = d.amountJPY; costJPY = d.costJPY; profitJPY = d.profitJPY; fxRate = d.fxRate
        source = d.source; note = d.note
        if let k = d.codeKey { codeKey = k } else if codeKey.isEmpty { codeKey = code.isEmpty ? name : code }
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: RealizedPLDTO, env: MergeEnv) -> RealizedPL {
        let x = RealizedPL(tradeDate: d.tradeDate, code: d.code, name: d.name, market: d.market,
                           side: d.side, quantity: d.quantity, profitJPY: d.profitJPY)
        x.apply(d, env: env)
        return x
    }
}

extension CashFlow: SyncModel {
    static var kind: String { "CashFlow" }
    var dto: CashFlowDTO {
        .init(uid: uid, updatedAt: updatedAt, date: date, amountJPY: amountJPY, note: note, source: source)
    }
    func apply(_ d: CashFlowDTO, env: MergeEnv) {
        date = d.date; amountJPY = d.amountJPY; note = d.note; source = d.source
        uid = d.uid; updatedAt = d.updatedAt
    }
    static func make(_ d: CashFlowDTO, env: MergeEnv) -> CashFlow {
        let f = CashFlow(date: d.date, amountJPY: d.amountJPY, note: d.note)
        f.apply(d, env: env)
        return f
    }
}

@MainActor
enum SyncStore {
    /// 正在写入对方发来的数据：这时不要自动改修改时间、不要生成删除记录。
    /// 用计数而不是布尔值：两台同时发起同步时两个合并可能交叠
    private static var applyingDepth = 0
    static var applyingRemote: Bool { applyingDepth > 0 }

    /// 「从备份恢复」发生时的时间点。比它更早的删除记录不再参与判断，
    /// 免得已经被清空过的另一台设备同步回来，把刚恢复的数据又删一遍。
    static let restoreShieldKey = "restoreShieldAt"
    static var restoreShield: Date? {
        #if DEBUG
        // 仅测试用：两个调试实例共用一套设置，用 -debugShield 分别指定（none = 没恢复过）
        if let v = UserDefaults.standard.string(forKey: "debugShield") {
            return v == "none" ? nil : ISO8601DateFormatter().date(from: v)
        }
        #endif
        return UserDefaults.standard.object(forKey: restoreShieldKey) as? Date
    }

    /// 老数据（加同步功能之前存的）补上 uid
    static func backfill(_ ctx: ModelContext) {
        func fill<M: SyncModel>(_ t: M.Type, _ id: (M) -> String) {
            guard let items = try? ctx.fetch(FetchDescriptor<M>()) else { return }
            for m in items where m.uid.isEmpty { m.uid = id(m) }
        }
        fill(Exchange.self) { _ in UUID().uuidString }
        fill(Loan.self) { _ in UUID().uuidString }
        fill(Repayment.self) { _ in UUID().uuidString }
        fill(LoanDraw.self) { _ in UUID().uuidString }
        fill(LoanDue.self) { _ in UUID().uuidString }
        fill(LedgerEntry.self) { $0.sourceKey.isEmpty ? UUID().uuidString : $0.sourceKey }
        fill(Stock.self) { $0.codeKey.isEmpty ? ($0.code.isEmpty ? $0.name : $0.code) : $0.codeKey }
        fill(StockSnapshot.self) { StockSnapshot.dayKey($0.date).isEmpty ? UUID().uuidString : "stock-snap:\(StockSnapshot.dayKey($0.date))" }
        fill(Dividend.self) { "dividend:\($0.codeKey):\(StockSnapshot.dayKey($0.recordDate))" }
        fill(RealizedPL.self) { _ in UUID().uuidString }
        fill(CreditCard.self) { _ in UUID().uuidString }
        fill(CardPayment.self) { _ in UUID().uuidString }
        if ctx.hasChanges { try? ctx.save() }
    }

    static func snapshot(_ ctx: ModelContext, deviceID: String, deviceName: String) throws -> SyncSnapshot {
        SyncSnapshot(
            deviceID: deviceID, deviceName: deviceName,
            exchanges: try ctx.fetch(FetchDescriptor<Exchange>()).map(\.dto),
            loans: try ctx.fetch(FetchDescriptor<Loan>()).map(\.dto),
            repayments: try ctx.fetch(FetchDescriptor<Repayment>()).map(\.dto),
            ledger: try ctx.fetch(FetchDescriptor<LedgerEntry>()).map(\.dto),
            tombs: try ctx.fetch(FetchDescriptor<Tombstone>()).map { TombDTO(uid: $0.uid, kind: $0.kind, deletedAt: $0.deletedAt) },
            draws: try ctx.fetch(FetchDescriptor<LoanDraw>()).map(\.dto),
            dues: try ctx.fetch(FetchDescriptor<LoanDue>()).map(\.dto),
            stocks: try ctx.fetch(FetchDescriptor<Stock>()).map(\.dto),
            stockSnapshots: try ctx.fetch(FetchDescriptor<StockSnapshot>()).map(\.dto),
            dividends: try ctx.fetch(FetchDescriptor<Dividend>()).map(\.dto),
            realizedPLs: try ctx.fetch(FetchDescriptor<RealizedPL>()).map(\.dto),
            cashFlows: try ctx.fetch(FetchDescriptor<CashFlow>()).map(\.dto),
            creditCards: try ctx.fetch(FetchDescriptor<CreditCard>()).map(\.dto),
            cardPayments: try ctx.fetch(FetchDescriptor<CardPayment>()).map(\.dto),
            restoredAt: restoreShield)
    }

    /// 把对方的快照合并进本机，返回有变化的条数
    ///
    /// - 局域网同步：`force: false`。删除记录必须生效，否则「清空所有数据」传不到另一台。
    /// - 从备份文件恢复：`force: true`。这是用户主动把数据要回来，本机在这份备份之后
    ///   留下的删除记录不能挡路 —— 否则刚点过「清空所有数据」就再也恢复不出任何东西。
    @discardableResult
    static func merge(_ s: SyncSnapshot, into ctx: ModelContext, force: Bool = false) throws -> Int {
        applyingDepth += 1
        defer { applyingDepth -= 1 }

        // 从备份恢复：先把这份备份里「有记录」的 uid 找出来，
        // 这些 uid 在本机留下的删除记录要作废（用户就是要它们回来）
        var resurrected = Set<String>()
        if force {
            for d in s.exchanges { resurrected.insert(d.uid) }
            for d in s.loans { resurrected.insert(d.uid) }
            for d in s.repayments { resurrected.insert(d.uid) }
            for d in s.ledger { resurrected.insert(d.uid) }
            for d in s.draws ?? [] { resurrected.insert(d.uid) }
            for d in s.dues ?? [] { resurrected.insert(d.uid) }
            for d in s.stocks ?? [] { resurrected.insert(d.uid) }
            for d in s.stockSnapshots ?? [] { resurrected.insert(d.uid) }
            for d in s.dividends ?? [] { resurrected.insert(d.uid) }
            for d in s.realizedPLs ?? [] { resurrected.insert(d.uid) }
            for d in s.cashFlows ?? [] { resurrected.insert(d.uid) }
            for d in s.creditCards ?? [] { resurrected.insert(d.uid) }
            // 恢复 = 把「备份那一刻的状态」当成现在的样子。
            // 所以本机在恢复之前留下的删除记录全部作废：
            // 备份里没有的记录本来就没恢复，备份里有的记录不该再被删。
            // 留着它们只会挡住另一台设备传回来的数据。
            for t in try ctx.fetch(FetchDescriptor<Tombstone>()) { ctx.delete(t) }
            // 记下「恢复时间」。别的设备要是也被清空过，它同步过来时会带着同一批删除记录，
            // 那些删除都早于这个时间点、而且备份里已经体现过了，不能再用来删刚恢复的数据。
            UserDefaults.standard.set(Date(), forKey: SyncStore.restoreShieldKey)
        }

        // 删除记录：两边取较晚的
        var tombs: [String: Date] = [:]
        let localTombs = try ctx.fetch(FetchDescriptor<Tombstone>())
        for t in localTombs {
            if resurrected.contains(t.uid) { continue }   // 已作废，别再挡路
            tombs[t.uid] = max(tombs[t.uid] ?? .distantPast, t.deletedAt)
        }
        // 对方恢复过备份：本机在它恢复之前留下的、针对它现有记录的删除记录作废（并删掉，免得以后继续挡路）
        if !force, let r = s.restoredAt {
            let remoteUIDs = s.allUIDs
            for t in localTombs where t.deletedAt <= r && remoteUIDs.contains(t.uid) {
                tombs[t.uid] = nil
                ctx.delete(t)
            }
        }
        var localTombByUID = Dictionary(localTombs.filter { !$0.isDeleted }.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for t in s.tombs {
            // 恢复保护：比上一次「从备份恢复」更早的删除，一律不认。
            // 那些删除在备份里已经体现过了；认了就会把刚恢复的数据再删一遍
            // （典型场景：本机清空过、另一台设备也同步到那批删除记录，同步回来互相打架）
            if let shield = SyncStore.restoreShield, t.deletedAt <= shield { continue }
            if let old = localTombByUID[t.uid] {
                if t.deletedAt > old.deletedAt { old.deletedAt = t.deletedAt }
            } else {
                let n = Tombstone(uid: t.uid, kind: t.kind, deletedAt: t.deletedAt)
                ctx.insert(n)
                localTombByUID[t.uid] = n
            }
            tombs[t.uid] = max(tombs[t.uid] ?? .distantPast, t.deletedAt)
        }

        let env = MergeEnv()
        var changed = 0
        func run<M: SyncModel>(_ t: M.Type, _ remote: [M.DTO], after: ([M]) -> Void = { _ in }) throws {
            let local = try ctx.fetch(FetchDescriptor<M>())
            var byUID = Dictionary(local.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for r in remote {
                if let d = tombs[r.uid], d >= r.updatedAt { continue }
                if let l = byUID[r.uid] {
                    if r.updatedAt > l.updatedAt { l.apply(r, env: env); changed += 1 }
                } else {
                    let m = M.make(r, env: env)
                    ctx.insert(m)
                    byUID[r.uid] = m
                    changed += 1
                }
            }
            // 本机还留着、但对方删过（且删除晚于本机最后修改）的，删掉
            for (uid, m) in byUID {
                if let d = tombs[uid], d >= m.updatedAt { ctx.delete(m); byUID[uid] = nil; changed += 1 }
            }
            after(Array(byUID.values))
        }
        try run(Loan.self, s.loans) { loans in env.loans = Dictionary(loans.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a }) }
        try run(Repayment.self, s.repayments)
        try run(LoanDraw.self, s.draws ?? [])
        try run(LoanDue.self, s.dues ?? [])
        try run(CreditCard.self, s.creditCards ?? [])
        try run(CardPayment.self, s.cardPayments ?? [])
        try run(Exchange.self, s.exchanges)
        try run(LedgerEntry.self, s.ledger)

        // 股票和配当
        // 股票按「身份」（代码 / 规范化名字）合并，不按 uid：两台机各导一次同一只股票时
        // uid 不同，按 uid 认就会互相插一条，越同步越多
        do {
            let local = try ctx.fetch(FetchDescriptor<Stock>())
            var byID = Dictionary(local.map { (StockIdentity.key($0), $0) }, uniquingKeysWith: { a, b in
                a.updatedAt >= b.updatedAt ? a : b
            })
            for r in s.stocks ?? [] {
                if let d = tombs[r.uid], d >= r.updatedAt { continue }
                let ident = StockIdentity.key(code: r.code, name: r.name)
                if let l = byID[ident] {
                    if r.updatedAt > l.updatedAt {
                        let keepUID = l.uid
                        l.apply(r, env: env)
                        l.uid = keepUID          // uid 不乱漂，免得两台机一直互发
                        l.codeKey = ident
                        changed += 1
                    }
                } else {
                    let m = Stock.make(r, env: env)
                    m.codeKey = ident
                    ctx.insert(m)
                    byID[ident] = m
                    changed += 1
                }
            }
        }
        try run(Dividend.self, s.dividends ?? [])
        try run(RealizedPL.self, s.realizedPLs ?? [])
        try run(CashFlow.self, s.cashFlows ?? [])
        // 快照的明细（每只股票那天的市值）跟着快照走：先记下哪些快照会被更新，合并完再整体重建明细
        let localSnaps = try ctx.fetch(FetchDescriptor<StockSnapshot>())
        let localSnapByUID = Dictionary(localSnaps.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        let snapNeedsLines = (s.stockSnapshots ?? []).filter { d in
            if let t = tombs[d.uid], t >= d.updatedAt { return false }
            guard let l = localSnapByUID[d.uid] else { return true }
            return d.updatedAt > l.updatedAt
        }
        try run(StockSnapshot.self, s.stockSnapshots ?? [])
        if !snapNeedsLines.isEmpty {
            let all = try ctx.fetch(FetchDescriptor<StockSnapshot>())
            let byUID = Dictionary(all.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for d in snapNeedsLines {
                guard let snap = byUID[d.uid], let lines = d.lines else { continue }
                StockSnapshotLine.rebuild(snap, lines: lines, in: ctx)
            }
        }
        try ctx.save()
        return changed
    }
}

/// 本机保存前：改过的记录更新修改时间，删掉的记录留下删除记录；保存后安排一次同步
@MainActor
enum SyncHooks {
    static func install() {
        NotificationCenter.default.addObserver(forName: ModelContext.willSave, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard !SyncStore.applyingRemote, let ctx = note.object as? ModelContext else { return }
                let now = Date()
                for case let m as any SyncModel in ctx.changedModelsArray { touch(m, now) }
                for case let m as any SyncModel in ctx.deletedModelsArray where !m.uid.isEmpty {
                    ctx.insert(Tombstone(uid: m.uid, kind: type(of: m).kind, deletedAt: now))
                }
            }
        }
        NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                guard !SyncStore.applyingRemote else { return }
                SyncService.shared.scheduleSync(after: 3)
            }
        }
    }

    private static func touch<M: SyncModel>(_ m: M, _ now: Date) {
        var m = m
        m.updatedAt = now
    }
}
