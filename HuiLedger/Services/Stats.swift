import Foundation

/// 按月汇总
struct MonthSummary: Identifiable {
    var id: Date { month }
    let month: Date                  // 当月 1 号
    var exchangeJPY: Double = 0
    var exchangeCNY: Double = 0
    var exchangeFeeJPY: Double = 0
    var exchangeCount = 0
    var repaidCNY: Double = 0
    var repayCount = 0
    var expenseJPY: Double = 0
    var expenseCNY: Double = 0
    var incomeJPY: Double = 0
    var incomeCNY: Double = 0

    /// 加权平均汇率 = 总日元 / 总人民币
    var avgRate: Double { exchangeCNY > 0 ? exchangeJPY / exchangeCNY : 0 }
    /// 换来的人民币减去还款，剩余（负数表示不够）
    var cnyLeft: Double { exchangeCNY - repaidCNY }
}

enum Stats {
    static func monthStart(_ d: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: d)?.start ?? d
    }

    static func monthly(exchanges: [Exchange], repayments: [Repayment], entries: [LedgerEntry]) -> [MonthSummary] {
        var map: [Date: MonthSummary] = [:]
        func edit(_ d: Date, _ f: (inout MonthSummary) -> Void) {
            let k = monthStart(d)
            var s = map[k] ?? MonthSummary(month: k)
            f(&s)
            map[k] = s
        }
        for e in exchanges {
            edit(e.date) { $0.exchangeJPY += e.jpyAmount; $0.exchangeCNY += e.cnyAmount; $0.exchangeFeeJPY += e.feeJPY; $0.exchangeCount += 1 }
        }
        for r in repayments {
            edit(r.date) { $0.repaidCNY += r.amountCNY; $0.repayCount += 1 }
        }
        for e in entries {
            edit(e.date) {
                switch (e.kind, e.currency) {
                case (0, "CNY"): $0.expenseCNY += e.amount
                case (0, _): $0.expenseJPY += e.amount
                case (_, "CNY"): $0.incomeCNY += e.amount
                default: $0.incomeJPY += e.amount
                }
            }
        }
        return map.values.sorted { $0.month > $1.month }
    }

    /// 一段时间内的加权平均汇率
    static func avgRate(_ exchanges: [Exchange], since: Date? = nil) -> Double {
        let xs = exchanges.filter { since == nil || $0.date >= since! }
        let c = xs.reduce(0) { $0 + $1.cnyAmount }
        let j = xs.reduce(0) { $0 + $1.jpyAmount }
        return c > 0 ? j / c : 0
    }
}
