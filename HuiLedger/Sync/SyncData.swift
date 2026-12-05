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

struct LoanDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var name: String, lender: String, principalCNY: Double, monthlyCNY: Double, dueDay: Int
    var startDate: Date, note: String, isClosed: Bool, createdAt: Date
    var balanceCNY: Double?, balancePrincipal: Double?, balanceDate: Date?   // 后加的字段
    var method: Int?, annualRate: Double?, termMonths: Int?, remainingMonths: Int?, rateResetDate: Date?
}

struct LoanDrawDTO: SyncDTO {
    var uid: String, updatedAt: Date
    var date: Date, amountCNY: Double, status: Int, owedCNY: Double, method: String, periodsLeft: Int, loanUID: String?
    var annualRate: Double?, nextDueDate: Date?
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
              rateResetDate: rateResetDate)
    }
    func apply(_ d: LoanDTO, env: MergeEnv) {
        name = d.name; lender = d.lender; principalCNY = d.principalCNY; monthlyCNY = d.monthlyCNY; dueDay = d.dueDay
        startDate = d.startDate; note = d.note; isClosed = d.isClosed; createdAt = d.createdAt
        balanceCNY = d.balanceCNY ?? -1; balancePrincipal = d.balancePrincipal ?? -1; balanceDate = d.balanceDate ?? .distantPast
        method = d.method ?? 0; annualRate = d.annualRate ?? 0; termMonths = d.termMonths ?? 0
        remainingMonths = d.remainingMonths ?? 0; rateResetDate = d.rateResetDate ?? .distantPast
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
              annualRate: annualRate, nextDueDate: nextDueDate)
    }
    func apply(_ d: LoanDrawDTO, env: MergeEnv) {
        date = d.date; amountCNY = d.amountCNY; status = d.status; owedCNY = d.owedCNY; method = d.method; periodsLeft = d.periodsLeft
        annualRate = d.annualRate ?? -1; nextDueDate = d.nextDueDate ?? .distantPast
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

@MainActor
enum SyncStore {
    /// 正在写入对方发来的数据：这时不要自动改修改时间、不要生成删除记录。
    /// 用计数而不是布尔值：两台同时发起同步时两个合并可能交叠
    private static var applyingDepth = 0
    static var applyingRemote: Bool { applyingDepth > 0 }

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
            dues: try ctx.fetch(FetchDescriptor<LoanDue>()).map(\.dto))
    }

    /// 把对方的快照合并进本机，返回有变化的条数
    @discardableResult
    static func merge(_ s: SyncSnapshot, into ctx: ModelContext) throws -> Int {
        applyingDepth += 1
        defer { applyingDepth -= 1 }

        // 删除记录：两边取较晚的
        var tombs: [String: Date] = [:]
        let localTombs = try ctx.fetch(FetchDescriptor<Tombstone>())
        for t in localTombs { tombs[t.uid] = max(tombs[t.uid] ?? .distantPast, t.deletedAt) }
        var localTombByUID = Dictionary(localTombs.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for t in s.tombs {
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
        try run(Exchange.self, s.exchanges)
        try run(LedgerEntry.self, s.ledger)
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
