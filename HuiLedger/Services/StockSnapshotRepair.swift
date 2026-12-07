import Foundation
import SwiftData

// MARK: - 让曲线上的数字和「持仓合计」永远一致
//
// 曲线上的「总资产 / 累计盈亏 / 当日涨跌」都是从「当天快照」里读的，
// 而顶部「持仓合计」是直接从现在的持仓算的。两边一旦不同步就会对不上：
//   ① 旧版本导入时同一只被算成两行（9531 東京瓦斯算了两遍，总资产多出 361,700）
//   ② 局域网同步过来的旧快照盖掉了本机的
//   ③ 手动删掉一只持仓，但那天已经存下的快照还带着它
//
// 所以每次启动都拿「现在的持仓」校对最新那张快照，不一致就按现在的重写。
// 另外顺手清一次之前调试时 -seedChart 造进真实库里的假数据。

enum StockSnapshotRepair {

    /// 现在持有中的（同一只的多条先合并成一条）
    static func liveStocks(_ context: ModelContext) -> [Stock] {
        let all = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        return StockDedupe.merged(all.filter { !$0.isClosed && $0.shares > 0 })
    }

    /// 市值 / 成本 / 盈亏 / 今日涨跌（都是日元）
    static func sums(_ stocks: [Stock]) -> (value: Double, cost: Double, pnl: Double, today: Double) {
        (stocks.reduce(0) { $0 + $1.marketValueJPY },
         stocks.reduce(0) { $0 + $1.costJPY },
         stocks.reduce(0) { $0 + $1.profitJPY },
         stocks.reduce(0) { $0 + $1.dayChange })
    }

    /// 最新那张快照和现在的持仓对不上就按现在的持仓重写（日期不变）。返回改没改
    @discardableResult
    static func syncLatest(_ context: ModelContext) -> Bool {
        let snaps = ((try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []).sorted { $0.date < $1.date }
        guard let latest = snaps.last else { return false }
        let live = liveStocks(context)
        let s = sums(live)
        let lines = latest.lines ?? []
        let ok = lines.count == live.count
            && abs(latest.totalValueJPY - s.value) < 1
            && abs(latest.totalCostJPY - s.cost) < 1
            && abs(latest.totalPnlJPY - s.pnl) < 1
            && abs(latest.dayChangeJPY - s.today) < 1
        guard !ok else { return false }

        let key = StockSnapshot.dayKey(latest.date)
        latest.totalValueJPY = s.value
        latest.totalCostJPY = s.cost
        latest.totalPnlJPY = s.pnl
        latest.dayChangeJPY = s.today
        latest.updatedAt = Date()
        StockSnapshotLine.rebuild(latest, lines: live.map {
            .init(uid: "line:\(key):\($0.codeKey)", codeKey: $0.codeKey, name: $0.name,
                  valueJPY: $0.marketValueJPY, pnlJPY: $0.profitJPY)
        }, in: context)
        try? context.save()
        return true
    }

    /// 一次性清掉调试时造进真实库的假数据：
    ///  - `-seedChart` 造的假快照：真导入一定会写明细行，它没有行；当天涨跌每张都固定 1200
    ///  - 同一份假数据里跟着插的入金 / 出金（「追加入金 +100,000」「取出来用 −40,000」，seedChart 跑两次插了 4 条）
    @discardableResult
    static func purgeDebugSeed(_ context: ModelContext) -> Int {
        let ud = UserDefaults.standard
        var n = 0

        // v1：删假快照（≥2 张才动，免得把巧合的一张真快照删掉）
        if !ud.bool(forKey: "stockSeedPurged_v1") {
            ud.set(true, forKey: "stockSeedPurged_v1")
            let snaps = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
            let fakeSnaps = snaps.filter { ($0.lines ?? []).isEmpty && abs($0.dayChangeJPY - 1_200) < 0.5 }
            if fakeSnaps.count >= 2 {
                for s in fakeSnaps {
                    context.delete(s)
                    n += 1
                }
            }
        }

        // v2：假入金 / 出金整笔删掉（用户核对过银行的入出金明细，这两笔根本不存在）。
        // 只认 seedChart 写的那两句备注 + 那两个金额，用户自己记的同类备注不受影响
        if !ud.bool(forKey: "stockSeedPurged_v2") {
            ud.set(true, forKey: "stockSeedPurged_v2")
            let flows = (try? context.fetch(FetchDescriptor<CashFlow>())) ?? []
            for f in flows {
                let seed = (f.note == "追加入金" && abs(f.amountJPY - 100_000) < 0.5)
                    || (f.note == "取出来用" && abs(f.amountJPY + 40_000) < 0.5)
                guard seed, f.source == "manual" else { continue }
                context.delete(f)
                n += 1
            }
        }

        if n > 0 { try? context.save() }
        return n
    }

    /// 启动时调用：先清假数据，再校对最新快照
    static func run(_ context: ModelContext) {
        purgeDebugSeed(context)
        syncLatest(context)
    }
}
