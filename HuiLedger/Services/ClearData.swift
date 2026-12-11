import Foundation
import SwiftData

/// 「清空所有数据」：把 App 里录入的全部记录删掉（兑换、借款、明细、还款、计划、
/// 信用卡、记账、股票、快照、配当、已实现损益、入金出金）。
///
/// 注意两件事：
/// 1. **不碰 Tombstone 的历史**，反而要保留：删掉的每条都会由 `SyncHooks` 自动留下删除记录，
///    这样局域网里的另一台设备同步过来时会跟着删，而不是把数据又推回来。
/// 2. 只删数据，不动设置（语言、同步开关、提醒天数和各种「已导入」标记都保留）。
@MainActor
enum ClearData {
    /// 各表还有多少条，给确认弹窗显示用
    struct Counts {
        var exchange = 0
        var loan = 0
        var draw = 0
        var due = 0
        var repayment = 0
        var card = 0
        var cardPayment = 0
        var ledger = 0
        var stock = 0
        var snapshot = 0
        var dividend = 0
        var realized = 0
        var cashFlow = 0

        /// 总条数（持仓快照里的每只明细也算进去了，和「数据库里有多少条」对得上）
        var total: Int {
            exchange + loan + draw + due + repayment + card + cardPayment + ledger
            + stock + snapshot + dividend + realized + cashFlow
        }
        var isEmpty: Bool { total == 0 }
    }

    static func counts(_ ctx: ModelContext) -> Counts {
        func n<T: PersistentModel>(_ t: T.Type) -> Int { (try? ctx.fetchCount(FetchDescriptor<T>())) ?? 0 }
        var c = Counts()
        c.exchange = n(Exchange.self)
        c.loan = n(Loan.self)
        c.draw = n(LoanDraw.self)
        c.due = n(LoanDue.self)
        c.repayment = n(Repayment.self)
        c.card = n(CreditCard.self)
        c.cardPayment = n(CardPayment.self)
        c.ledger = n(LedgerEntry.self)
        c.stock = n(Stock.self)
        c.snapshot = n(StockSnapshot.self)
        c.dividend = n(Dividend.self)
        c.realized = n(RealizedPL.self)
        c.cashFlow = n(CashFlow.self)
        return c
    }

    /// 真正清空。返回删掉的条数。
    ///
    /// 删除顺序按「先子后父」来：借款、快照在模型里配了级联删除，先把子记录删掉，
    /// 再删父记录时就不会重复删同一批对象（重复删同一个 SwiftData 对象会崩）。
    @discardableResult
    static func wipe(_ ctx: ModelContext) -> Int {
        let before = counts(ctx).total

        func del<T: PersistentModel>(_ t: T.Type) {
            let all = (try? ctx.fetch(FetchDescriptor<T>())) ?? []
            for o in all { ctx.delete(o) }
        }

        // 持仓快照的明细 → 快照本身
        del(StockSnapshotLine.self)
        del(StockSnapshot.self)
        del(Stock.self)
        // 借款的子记录 → 借款本身
        del(Repayment.self)
        del(LoanDue.self)
        del(LoanDraw.self)
        del(Loan.self)
        // 其余独立表
        del(CreditCard.self)
        del(CardPayment.self)
        del(Exchange.self)
        del(LedgerEntry.self)
        del(Dividend.self)
        del(RealizedPL.self)
        del(CashFlow.self)

        // 保存：SyncHooks 会在这里给每条被删的记录补一条删除记录，
        // 然后安排一次局域网同步，让另一台设备也删掉
        try? ctx.save()

        return before
    }

    /// 一句话概括「要删哪些东西」，放在确认弹窗里
    static func summary(_ c: Counts) -> String {
        var parts: [String] = []
        if c.exchange > 0 { parts.append(L("兑换 %lld 笔", c.exchange)) }
        if c.loan > 0 { parts.append(L("借款 %lld 笔", c.loan)) }
        if c.repayment > 0 { parts.append(L("还款记录 %lld 笔", c.repayment)) }
        if c.card > 0 { parts.append(L("信用卡 %lld 张", c.card)) }
        if c.ledger > 0 { parts.append(L("记账 %lld 笔", c.ledger)) }
        if c.stock > 0 { parts.append(L("持仓 %lld 只", c.stock)) }
        if c.dividend > 0 { parts.append(L("配当 %lld 笔", c.dividend)) }
        if c.realized > 0 { parts.append(L("已实现损益 %lld 笔", c.realized)) }
        if c.cashFlow > 0 { parts.append(L("入金出金 %lld 笔", c.cashFlow)) }
        return parts.joined(separator: "、")
    }
}
