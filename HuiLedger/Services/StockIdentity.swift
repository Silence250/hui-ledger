import Foundation
import SwiftData

// MARK: - 「是同一只股票」怎么认
//
// 同一个持仓会被插成好几条的常见原因：
//  ① 电脑版截图有「特定 / NISA成長投資枠」列，手机版没有 → account 不一样
//  ② 名字太长被 OCR 折行截断（「WECエナ・・・」「セブン＆・・・」），基金更明显
//  ③ 两台机器各导一次，uid 不一样，同步时就互相插一条
//
// 所以身份只认「证券代码」；没有代码的基金才退回用名字（去掉省略号后面的部分）。

enum StockIdentity {

    /// 省略号（OCR 截断的样子）
    private static let ellipsis = ["…", "⋯", "...", "・・・", "…"]

    /// 名字规范化：去省略号及后面、去空白（含全角空格）、去括号里的通用后缀不算
    static func normalizedName(_ raw: String) -> String {
        var s = raw
        for e in ellipsis {
            if let r = s.range(of: e) { s = String(s[..<r.lowerBound]) }
        }
        s = s.replacingOccurrences(of: " ", with: "")
        s = s.replacingOccurrences(of: "\u{3000}", with: "")
        s = s.replacingOccurrences(of: "\n", with: "")
        return s.uppercased()
    }

    /// 身份 key：有代码用代码，没代码用规范化后的名字
    static func key(code: String, name: String) -> String {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !c.isEmpty { return c }
        return normalizedName(name)
    }

    static func key(_ s: Stock) -> String { key(code: s.code, name: s.name) }

    /// 像证券代码（3382、WEC、8316.T）—— 这种只认完全相等，不做包含匹配，免得把两只不同的股票并掉
    private static func looksLikeCode(_ s: String) -> Bool {
        guard s.count <= 6 else { return false }
        return s.allSatisfy { $0.isNumber || $0.isUppercase || $0 == "." || $0 == "-" }
    }

    /// 两个 key 是不是同一只：一样，或者（名字被 OCR 折行截断的基金）一个套在另一个里面
    static func same(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        if looksLikeCode(a) && looksLikeCode(b) { return false }
        // 「ファンド＜購入・換金手数料なし＞」这种是名字折行的碎片：短的整段出现在长的里面才算同一只
        let short = a.count <= b.count ? a : b
        let long = a.count <= b.count ? b : a
        guard short.count >= 8, short != long else { return false }
        if long.contains(short) { return true }
        // OCR 常把「ファ」认成「フェ」、「信託」认成「佶託」：前面一大段一样、只差 1～2 个字也算同一只
        let n1 = normalizedName(a), n2 = normalizedName(b)
        var lcp = 0
        for (x, y) in zip(n1, n2) {
            guard x == y else { break }
            lcp += 1
        }
        return lcp >= 8 && min(n1.count, n2.count) - lcp <= 2
    }

    /// 把一串 key 聚成若干「同一只」的组：返回 代表 key → 这一簇里的所有 key
    static func clusters(_ keys: [String]) -> [String: [String]] {
        var groups: [[String]] = []
        for k in keys where !k.isEmpty {
            var hit: Int?
            // 必须和组里每一条都「是同一只」才并进去。只靠一条碎片（「ファンド＜購入・換金手数料なし＞」）
            // 连起来的话，会把两只不同的ニッセイ基金当成一只（数量直接加起来就错了）
            for i in groups.indices where groups[i].allSatisfy({ same($0, k) }) {
                hit = i
                break
            }
            if let i = hit { groups[i].append(k) } else { groups.append([k]) }
        }
        var out: [String: [String]] = [:]
        for g in groups {
            // 代表取最长（信息最全）的那个，且优先有代码的（短的纯数字/字母代码）
            let rep = g.max { a, b in
                let la = a.count, lb = b.count
                if (la >= 6) != (lb >= 6) { return la >= 6 }   // 名字比代码长，代码优先
                return la < lb
            } ?? g[0]
            out[rep] = g
        }
        return out
    }
}

// MARK: - 把库里重复的持仓合成一条

enum StockDedupe {

    /// 按价格把一簇拆开：同一只股票的几条价格一定差不多；58,967 和 26,523 是两只不同的基金。
    /// 有证券代码的不拆（代码一样就是同一只，价格是不同日期的）
    static func priceGroups(_ stocks: [Stock]) -> [[Stock]] {
        if stocks.contains(where: { !$0.code.trimmingCharacters(in: .whitespaces).isEmpty }) { return [stocks] }
        var groups: [[Stock]] = []
        for s in stocks {
            if let i = groups.firstIndex(where: { g in !g.contains { !pricePairOK($0, s) } }) {
                groups[i].append(s)
            } else {
                groups.append([s])
            }
        }
        return groups
    }

    static func pricePairOK(_ a: Stock, _ b: Stock) -> Bool {
        guard a.price > 0, b.price > 0 else { return true }
        return max(a.price, b.price) / min(a.price, b.price) <= 1.2
    }

    /// 价格差很多就不是同一只（基准价额 58,967 和 26,523 是两只不同的基金）
    static func priceCompatible(_ stocks: [Stock]) -> Bool {
        let prices = stocks.map(\.price).filter { $0 > 0 }
        guard let lo = prices.min(), let hi = prices.max(), hi > 0 else { return true }
        return hi / lo <= 1.2
    }

    /// 合并同一只股票的多条记录，返回删掉的条数（删除会留下同步用的删除记录，两台机器都会收敛）
    @discardableResult
    static func run(_ context: ModelContext) -> Int {
        guard let all = try? context.fetch(FetchDescriptor<Stock>()) else { return 0 }
        var removed = 0

        // 已卖出的不跟持有的合并（否则会把「已卖出」当同一只删掉）
        let alive = all.filter { !$0.isClosed && $0.shares > 0 }
        let groups = StockIdentity.clusters(alive.map { StockIdentity.key($0) })

        for (repKey, keys) in groups {
            let sameKey = alive.filter { keys.contains(StockIdentity.key($0)) }
            guard sameKey.count > 1 else { continue }
            // 价格差很远的肯定是两只不同的基金（OCR 把名字都截成同一段碎片时会撞在一起）：拆成几组分别合
            for members in priceGroups(sameKey) where members.count > 1 {

            // 主记录：有账户名的优先，其次更新得晚的（数字最新）
            let keep = members.sorted { a, b in
                let aa = !a.account.isEmpty, bb = !b.account.isEmpty
                if aa != bb { return aa }
                if a.snapshotDate != b.snapshotDate { return a.snapshotDate > b.snapshotDate }
                return a.updatedAt > b.updatedAt
            }[0]

            // 真正的多账户持仓（特定 + NISA 各有货）少量累加过去；同账户的重复不再翻倍
            var extraShares = 0.0, extraValue = 0.0, extraPnl = 0.0, extraCost = 0.0
            let otherAccounts = Set(members.filter { $0 !== keep && !$0.account.isEmpty && $0.account != keep.account }.map(\.account))
            for acc in otherAccounts {
                if let latest = members.filter({ $0 !== keep && $0.account == acc })
                    .max(by: { $0.snapshotDate < $1.snapshotDate }) {
                    extraShares += latest.shares
                    extraValue += latest.marketValueJPY
                    extraPnl += latest.profitJPY
                    extraCost += latest.costJPY
                }
            }

            let bestKey = members.max { a, b in a.codeKey.count < b.codeKey.count }?.codeKey ?? repKey
            keep.codeKey = bestKey
            if !keep.code.isEmpty { keep.code = keep.code.trimmingCharacters(in: .whitespaces).uppercased() }
            if extraShares > 0 {
                // 日币市值直接加；成本按市值加权
                let totalValue = keep.marketValueJPY + extraValue
                let totalCost = keep.costJPY + extraCost
                keep.shares += extraShares
                if totalValue > 0, keep.shares > 0 {
                    keep.avgCost = totalCost / (keep.shares * keep.shareScale * keep.fx)
                }
                keep.valueJPY = totalValue
                keep.pnlJPY = totalValue - totalCost
            }
            keep.updatedAt = Date()

                for m in members where m !== keep {
                    context.delete(m)
                    removed += 1
                }
            }
        }

        // 顺手修一下过期的 codeKey（碎片的 key 被别的基金用掉之后会串行）
        var fixed = 0
        for s in alive where !StockIdentity.same(s.codeKey, StockIdentity.key(s)) {
            s.codeKey = StockIdentity.key(s)
            fixed += 1
        }
        if removed > 0 || fixed > 0 { try? context.save() }
        return removed
    }

    /// 只用于显示/合计：把同一只的多条合成一个「代表」，不改库
    static func merged(_ stocks: [Stock]) -> [Stock] {
        let keys = stocks.map { StockIdentity.key($0) }
        let groups = StockIdentity.clusters(keys)
        guard groups.contains(where: { $0.value.count > 1 }) else { return stocks }
        var out: [Stock] = []
        var used = Set<String>()
        for s in stocks {
            let k = StockIdentity.key(s)
            guard let group = groups.first(where: { $0.value.contains(k) }) else {
                out.append(s)
                continue
            }
            if used.contains(group.key) { continue }
            // 价格差很远的不是同一只（碎片名撞在一起的两只基金），分开显示
            let members = priceGroups(stocks.filter { group.value.contains(StockIdentity.key($0)) })
                .first { $0.contains { $0 === s } } ?? [s]
            if members.count <= 1 {
                out.append(s)
            } else {
                out.append(members.sorted { a, b in
                    let aa = !a.account.isEmpty, bb = !b.account.isEmpty
                    if aa != bb { return aa }
                    return a.updatedAt > b.updatedAt
                }[0])
            }
            used.insert(group.key)
        }
        return out
    }
}
