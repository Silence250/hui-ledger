import Foundation

// MARK: - 同步前的变化一览（0.38）
//
// 同步不再自动合并：先把两边的快照拿来逐条对比，按和合并完全一样的规则（谁新用谁、删除记录、恢复保护）
// 算出「同步后本机 / 对方各会新增、修改、删除哪些」，用户逐条勾选（还可以标成「两边都删掉」）之后，
// 只把勾上的那部分做成两份精简快照，分别交给两边的 SyncStore.merge 执行。

/// 一条变化
struct SyncChange: Identifiable, Codable, Hashable {
    enum Side: String, Codable { case mine, theirs }       // 哪台设备会被改
    enum Action: String, Codable { case add, update, delete }

    var side: Side
    var action: Action
    var kind: String          // 和 Tombstone.kind 一样：Loan / Repayment / CreditCard …
    var uid: String           // 记录的 uid（股票是来源那份的 uid）
    var key: String           // 对比用的键：一般就是 uid，股票是「代码/名字」
    var title: String
    var detail: String
    var fingerprint: String   // 这条变化的「版本」：记住「上次没勾」时用，数据又改过就当新变化
    var parentID: String?     // 依赖的另一条变化（还款 → 它所属借款的「新增」）
    var date: Date            // 排序用

    var id: String { side.rawValue + "|" + kind + "|" + key }
    /// 股票按身份合并、两边 uid 可能不同，删不准，不提供「两边都删」
    var deletable: Bool { kind != "Stock" }
}

struct SyncDiffResult {
    var peerID: String
    var peerName: String
    var changes: [SyncChange]
    var mine: SyncSnapshot
    var theirs: SyncSnapshot
    var at = Date()
}

/// 已经执行过的一次同步（「同步记录」里看）
struct SyncLogEntry: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var peer: String
    var byMe: Bool            // true = 在这台上确认的；false = 在对方上确认、这台照做
    var applied: [String]
    var skipped: [String]
    var deleted: [String]
    var changed: Int = 0
}

@MainActor
enum SyncDiff {
    static let kindOrder = ["Loan", "Repayment", "LoanDraw", "LoanDue", "CreditCard", "CardPayment",
                            "LedgerEntry", "Exchange", "Stock", "StockSnapshot", "Dividend", "RealizedPL", "CashFlow"]

    static func kindName(_ k: String) -> String {
        switch k {
        case "Loan": L("借款 / 固定支出")
        case "Repayment": L("还款记录")
        case "LoanDraw": L("借款明细")
        case "LoanDue": L("还款计划")
        case "CreditCard": L("信用卡")
        case "CardPayment": L("信用卡还款")
        case "LedgerEntry": L("记账")
        case "Exchange": L("兑换")
        case "Stock": L("股票")
        case "StockSnapshot": L("持仓快照")
        case "Dividend": L("配当金")
        case "RealizedPL": L("已实现损益")
        case "CashFlow": L("入金出金")
        default: k
        }
    }

    // MARK: 记录 → 统一的样子

    struct Rec {
        var kind: String, uid: String, key: String, updatedAt: Date
        var title: String, detail: String, date: Date
        var parentUID: String?
    }

    private static func d(_ date: Date) -> String { Fmt.monthDay(date) + " " + date.formatted(Date.FormatStyle(locale: L10n.locale).year()) }
    private static func money(_ v: Double, _ cur: String) -> String {
        cur == "CNY" ? Fmt.cny(v) : L("%@ 円", v.formatted(.number.precision(.fractionLength(0...2))))
    }

    static func records(_ s: SyncSnapshot, loanNames: [String: String]) -> [Rec] {
        var out: [Rec] = []
        func loanName(_ u: String?) -> String { u.flatMap { loanNames[$0] } ?? L("（借款已删除）") }
        for x in s.loans {
            let t = (x.isFixed ?? false) ? L("固定支出 %@", x.name) : L("借款 %@", x.name)
            var parts: [String] = []
            if x.principalCNY > 0 { parts.append(L("本金 %@", Fmt.cny(x.principalCNY))) }
            if x.monthlyCNY > 0 { parts.append(L("每月 %@", Fmt.cny(x.monthlyCNY))) }
            if x.dueDay > 0 { parts.append(L("每月 %lld 号", x.dueDay)) }
            if x.isClosed { parts.append(L("已还清")) }
            out.append(Rec(kind: "Loan", uid: x.uid, key: x.uid, updatedAt: x.updatedAt, title: t,
                           detail: parts.joined(separator: " · "), date: x.createdAt))
        }
        for x in s.repayments {
            out.append(Rec(kind: "Repayment", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("还款 %@", loanName(x.loanUID)),
                           detail: d(x.date) + " · " + Fmt.cny(x.amountCNY) + (x.note.isEmpty ? "" : " · " + x.note),
                           date: x.date, parentUID: x.loanUID))
        }
        for x in s.draws ?? [] {
            out.append(Rec(kind: "LoanDraw", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("借款明细 %@", loanName(x.loanUID)),
                           detail: d(x.date) + " · " + Fmt.cny(x.amountCNY) + " · " + L("还欠 %@", Fmt.cny(x.owedCNY)),
                           date: x.date, parentUID: x.loanUID))
        }
        for x in s.dues ?? [] {
            out.append(Rec(kind: "LoanDue", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("还款计划 %@", loanName(x.loanUID)),
                           detail: d(x.date) + " · " + Fmt.cny(x.amountCNY), date: x.date, parentUID: x.loanUID))
        }
        for x in s.creditCards ?? [] {
            out.append(Rec(kind: "CreditCard", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("信用卡 %@", x.bank + " " + x.last4),
                           detail: Fmt.cny(x.amountCNY) + " · " + L("到期 %@", d(x.dueDate)) + " · " + (x.isPaid ? L("已还") : L("未还")),
                           date: x.dueDate))
        }
        for x in s.cardPayments ?? [] {
            out.append(Rec(kind: "CardPayment", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("信用卡还款 %@", x.bank + " " + x.last4),
                           detail: d(x.date) + " · " + Fmt.cny(x.amountCNY), date: x.date))
        }
        for x in s.ledger {
            let sign = x.kind == 1 ? "+" : "−"
            out.append(Rec(kind: "LedgerEntry", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("记账 %@", x.category),
                           detail: d(x.date) + " · " + sign + money(x.amount, x.currency) + (x.memo.isEmpty ? "" : " · " + x.memo),
                           date: x.date))
        }
        for x in s.exchanges {
            out.append(Rec(kind: "Exchange", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("兑换 %@", d(x.date)),
                           detail: Fmt.cny(x.cnyAmount) + " ← " + money(x.jpyAmount, "JPY"), date: x.date))
        }
        for x in s.stocks ?? [] {
            out.append(Rec(kind: "Stock", uid: x.uid, key: StockIdentity.key(code: x.code, name: x.name), updatedAt: x.updatedAt,
                           title: L("股票 %@", x.code.isEmpty ? x.name : x.code + " " + x.name),
                           detail: L("%@ 股", x.shares.formatted()) + " · " + money(x.valueJPY, "JPY") + (x.isClosed ? " · " + L("已清仓") : ""),
                           date: x.snapshotDate))
        }
        for x in s.stockSnapshots ?? [] {
            out.append(Rec(kind: "StockSnapshot", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("持仓快照 %@", d(x.date)), detail: money(x.totalValueJPY, "JPY"), date: x.date))
        }
        for x in s.dividends ?? [] {
            out.append(Rec(kind: "Dividend", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("配当金 %@", x.name), detail: d(x.payDate) + " · " + money(x.amountJPY, "JPY"), date: x.payDate))
        }
        for x in s.realizedPLs ?? [] {
            out.append(Rec(kind: "RealizedPL", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("已实现损益 %@", x.name), detail: d(x.tradeDate) + " · " + money(x.profitJPY, "JPY"), date: x.tradeDate))
        }
        for x in s.cashFlows ?? [] {
            out.append(Rec(kind: "CashFlow", uid: x.uid, key: x.uid, updatedAt: x.updatedAt,
                           title: L("入金出金 %@", d(x.date)), detail: money(x.amountJPY, "JPY") + (x.note.isEmpty ? "" : " · " + x.note), date: x.date))
        }
        return out
    }

    // MARK: 对比

    /// 和 SyncStore.merge 同一套规则，分别算「本机合并对方」和「对方合并本机」之后的结果
    static func compute(mine: SyncSnapshot, theirs: SyncSnapshot) -> [SyncChange] {
        var names: [String: String] = [:]
        for l in theirs.loans { names[l.uid] = l.name }
        for l in mine.loans { names[l.uid] = l.name }
        let myRecs = records(mine, loanNames: names)
        let theirRecs = records(theirs, loanNames: names)
        let myUIDs = mine.allUIDs, theirUIDs = theirs.allUIDs

        // 本机合并时生效的删除记录：本机的（对方恢复过的作废）+ 对方的（本机恢复之前的不认）
        func tombMap(own: [TombDTO], ownVoidBefore: Date?, otherRecordUIDs: Set<String>,
                     other: [TombDTO], otherIgnoreBefore: Date?) -> [String: Date] {
            var m: [String: Date] = [:]
            for t in own {
                if let r = ownVoidBefore, t.deletedAt <= r, otherRecordUIDs.contains(t.uid) { continue }
                m[t.uid] = max(m[t.uid] ?? .distantPast, t.deletedAt)
            }
            for t in other {
                if let sh = otherIgnoreBefore, t.deletedAt <= sh { continue }
                m[t.uid] = max(m[t.uid] ?? .distantPast, t.deletedAt)
            }
            return m
        }
        let tMine = tombMap(own: mine.tombs, ownVoidBefore: theirs.restoredAt, otherRecordUIDs: theirUIDs,
                            other: theirs.tombs, otherIgnoreBefore: mine.restoredAt)
        let tTheirs = tombMap(own: theirs.tombs, ownVoidBefore: mine.restoredAt, otherRecordUIDs: myUIDs,
                              other: mine.tombs, otherIgnoreBefore: theirs.restoredAt)

        func index(_ rs: [Rec]) -> [String: Rec] {
            var m: [String: Rec] = [:]
            for r in rs {
                let k = r.kind + "|" + r.key
                if let o = m[k], o.updatedAt >= r.updatedAt { continue }
                m[k] = r
            }
            return m
        }
        let a = index(myRecs), b = index(theirRecs)
        var changes: [SyncChange] = []
        let fmtTime = { (t: Date) in String(Int(t.timeIntervalSince1970 * 1000)) }

        /// local 被 remote 合并后会怎样
        func outcome(side: SyncChange.Side, local: Rec?, remote: Rec?, tombs: [String: Date]) {
            let remoteOK: Bool = {
                guard let r = remote else { return false }
                if let t = tombs[r.uid], t >= r.updatedAt { return false }
                return true
            }()
            if let l = local {
                if remoteOK, let r = remote, r.updatedAt > l.updatedAt {
                    let detail = r.title == l.title && r.detail == l.detail
                        ? L("内容相同，只是修改时间更新") : L("改前：%@\n改后：%@", l.title + " · " + l.detail, r.title + " · " + r.detail)
                    changes.append(SyncChange(side: side, action: .update, kind: r.kind, uid: r.uid, key: r.key,
                                              title: r.title, detail: detail, fingerprint: fmtTime(r.updatedAt),
                                              parentID: nil, date: r.date))
                } else if let t = tombs[l.uid], t >= l.updatedAt {
                    changes.append(SyncChange(side: side, action: .delete, kind: l.kind, uid: l.uid, key: l.key,
                                              title: l.title, detail: l.detail, fingerprint: "del:" + fmtTime(t),
                                              parentID: nil, date: l.date))
                }
            } else if remoteOK, let r = remote {
                changes.append(SyncChange(side: side, action: .add, kind: r.kind, uid: r.uid, key: r.key,
                                          title: r.title, detail: r.detail, fingerprint: fmtTime(r.updatedAt),
                                          parentID: nil, date: r.date))
            }
        }
        for k in Set(a.keys).union(b.keys) {
            outcome(side: .mine, local: a[k], remote: b[k], tombs: tMine)
            outcome(side: .theirs, local: b[k], remote: a[k], tombs: tTheirs)
        }

        // 依赖：还款 / 明细 / 计划要新增到某台，而那台连所属借款都没有、借款也正要新增 → 绑在一起
        let loanAdds = Dictionary(changes.filter { $0.kind == "Loan" && $0.action == .add }.map { ($0.side.rawValue + "|" + $0.uid, $0.id) },
                                  uniquingKeysWith: { x, _ in x })
        let parentOf: [String: String] = {
            var m: [String: String] = [:]
            for r in myRecs + theirRecs { if let p = r.parentUID { m[r.kind + "|" + r.uid] = p } }
            return m
        }()
        for i in changes.indices where changes[i].action != .delete {
            guard let p = parentOf[changes[i].kind + "|" + changes[i].uid] else { continue }
            changes[i].parentID = loanAdds[changes[i].side.rawValue + "|" + p]
        }

        let order = Dictionary(uniqueKeysWithValues: kindOrder.enumerated().map { ($1, $0) })
        return changes.sorted {
            if $0.side != $1.side { return $0.side == .mine }
            let ka = order[$0.kind] ?? 99, kb = order[$1.kind] ?? 99
            if ka != kb { return ka < kb }
            return $0.date > $1.date
        }
    }

    // MARK: 按勾选做成精简快照

    /// `source` 里只留下 keepUIDs 里的记录，再带上要执行的删除记录
    static func filtered(_ src: SyncSnapshot, keep: Set<String>, tombs: [TombDTO], restoredAt: Date?) -> SyncSnapshot {
        func f<T: SyncDTO>(_ a: [T]) -> [T] { a.filter { keep.contains($0.uid) } }
        func g<T: SyncDTO>(_ a: [T]?) -> [T] { (a ?? []).filter { keep.contains($0.uid) } }
        return SyncSnapshot(deviceID: src.deviceID, deviceName: src.deviceName,
                            exchanges: f(src.exchanges), loans: f(src.loans), repayments: f(src.repayments),
                            ledger: f(src.ledger), tombs: tombs, draws: g(src.draws), dues: g(src.dues),
                            stocks: g(src.stocks), stockSnapshots: g(src.stockSnapshots), dividends: g(src.dividends),
                            realizedPLs: g(src.realizedPLs), cashFlows: g(src.cashFlows),
                            creditCards: g(src.creditCards), cardPayments: g(src.cardPayments), restoredAt: restoredAt)
    }

    struct Plan {
        var forMine: SyncSnapshot      // 交给本机 merge
        var forTheirs: SyncSnapshot    // 发给对方 merge
        var appliedMine: [SyncChange]
        var appliedTheirs: [SyncChange]
        var deleted: [SyncChange]
        var skipped: [SyncChange]
    }

    /// selected：要同步的变化 id；deleting：要在两台设备上都删掉的变化 id（优先于 selected）
    static func plan(_ r: SyncDiffResult, selected: Set<String>, deleting: Set<String>, now: Date = Date()) -> Plan {
        var keepFromTheirs = Set<String>(), keepFromMine = Set<String>()
        var tombsMine: [TombDTO] = [], tombsTheirs: [TombDTO] = []
        var appliedMine: [SyncChange] = [], appliedTheirs: [SyncChange] = [], deleted: [SyncChange] = [], skipped: [SyncChange] = []
        let allTombs = Dictionary((r.mine.tombs + r.theirs.tombs).map { ($0.uid, $0) }, uniquingKeysWith: { x, y in x.deletedAt >= y.deletedAt ? x : y })
        var deletedUIDs = Set<String>()
        for c in r.changes {
            if deleting.contains(c.id), c.deletable {
                if deletedUIDs.insert(c.uid).inserted {
                    let t = TombDTO(uid: c.uid, kind: c.kind, deletedAt: now)
                    tombsMine.append(t); tombsTheirs.append(t)
                    deleted.append(c)
                }
                continue
            }
            guard selected.contains(c.id) else { skipped.append(c); continue }
            switch (c.side, c.action) {
            case (.mine, .delete):
                if let t = allTombs[c.uid] { tombsMine.append(t) }
                appliedMine.append(c)
            case (.theirs, .delete):
                if let t = allTombs[c.uid] { tombsTheirs.append(t) }
                appliedTheirs.append(c)
            case (.mine, _):
                keepFromTheirs.insert(c.uid); appliedMine.append(c)
            case (.theirs, _):
                keepFromMine.insert(c.uid); appliedTheirs.append(c)
            }
        }
        // 同一条记录要删掉的，就不要再同步过去
        keepFromTheirs.subtract(deletedUIDs); keepFromMine.subtract(deletedUIDs)
        return Plan(forMine: filtered(r.theirs, keep: keepFromTheirs, tombs: tombsMine, restoredAt: r.theirs.restoredAt),
                    forTheirs: filtered(r.mine, keep: keepFromMine, tombs: tombsTheirs, restoredAt: r.mine.restoredAt),
                    appliedMine: appliedMine, appliedTheirs: appliedTheirs, deleted: deleted, skipped: skipped)
    }

    /// 仅测试用：两个调试实例共用一套设置，按 -debugDeviceID 分开存
    private static var debugPrefix: String {
        #if DEBUG
        if let id = UserDefaults.standard.string(forKey: "debugDeviceID") { return "dbg_\(id)_" }
        #endif
        return ""
    }

    // MARK: 记住「上次没勾」

    private static var skipKey: String { debugPrefix + "syncSkippedChanges" }
    static var skippedMemory: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: skipKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: skipKey) }
    }
    /// 上次没勾、而且之后没再改过的
    static func wasSkipped(_ c: SyncChange) -> Bool { skippedMemory[c.id] == c.fingerprint }
    static func defaultSelection(_ cs: [SyncChange]) -> Set<String> {
        Set(cs.filter { !wasSkipped($0) }.map(\.id))
    }
    static func remember(skipped: [SyncChange], handled: [SyncChange]) {
        var m = skippedMemory
        for c in handled { m[c.id] = nil }
        for c in skipped { m[c.id] = c.fingerprint }
        if m.count > 3000 { m = Dictionary(uniqueKeysWithValues: m.prefix(3000).map { ($0.key, $0.value) }) }
        skippedMemory = m
    }

    // MARK: 同步记录

    private static var logKey: String { debugPrefix + "syncHistoryLog" }
    static var history: [SyncLogEntry] {
        guard let d = UserDefaults.standard.data(forKey: logKey) else { return [] }
        return (try? JSONDecoder().decode([SyncLogEntry].self, from: d)) ?? []
    }
    static func addHistory(_ e: SyncLogEntry) {
        var h = history
        h.insert(e, at: 0)
        if h.count > 20 { h = Array(h.prefix(20)) }
        if let d = try? JSONEncoder().encode(h) { UserDefaults.standard.set(d, forKey: logKey) }
    }

    /// 一行文字：「本机 ＋ 信用卡 中国银行 2353（¥67.55 …）」
    static func line(_ c: SyncChange, mineName: String, theirName: String) -> String {
        let who = c.side == .mine ? mineName : theirName
        let act: String = switch c.action { case .add: "＋"; case .update: "✎"; case .delete: "−" }
        let detail = c.action == .update ? "" : "（" + c.detail + "）"
        return who + " " + act + " " + c.title + detail
    }
}
