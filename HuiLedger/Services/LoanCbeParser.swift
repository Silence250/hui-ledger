import Foundation

// MARK: - 中国银行「中银 E 贷」截图识别
//
// 一个平台下面有好多笔「用款」，每笔用款就是一笔借款。四种页面：
//
// 1. 用款记录（列表）：待还款共 N 笔，每笔一行块
//      2025/11/24用款 / 2026/12/25应还 / 64,000.00 / 5,062.98 / 已续贷 贷款到期日 2027/11/24
//    → 给出「一共几笔」「每笔金额和本期应还」，用来和明细页对账
//
// 2. 用款明细（一笔一屏）：键值对
//      未还本金 / 本期还款日 / 本期截至当前应还利息 / 本期应还金额 / 贷款金额 /
//      年利率（单利）/ 贷款期限 / 还款方式 / 用款日 / 贷款到期日 / 还款账号 / 贷款机构名称
//    → 每一屏就是一笔借款的全部合同信息，是主要数据来源
//
// 3. 还款记录（一笔一屏或几屏）：已还款 / 逾期待还款 两个页签，每行
//      序号 / 2026/11/25 / 已还 90.42 / 本金 0.00｜利息 90.42
//    → 带本金和利息拆分，累计已付利息能算准；列表是倒序，多屏会重叠
//
// 4. 还款计划（一笔一屏）：还款方式 + 共 N 期，每行
//      13期 / ¥5,062.98 / 2026/12/25 / 本金 ¥4,923.08｜利息 ¥139.90
//    → 剩下每期到底还多少利息，直接加总比按利率估更准
//
// 还款记录和还款计划页上没有「用款日」，所以按「还款方式 + 每期本金 / 每期利息」匹配回某笔。
// 匹配上就用截图给的精确数字；没匹配上就退化成按利率估算，数字照样能出来。

/// 一笔用款（= 一笔借款明细）
struct CbeDraw {
    var drawDate: Date
    var amount: Double                // 贷款金额
    var principalLeft: Double         // 未还本金
    var rate: Double                  // 年利率 %（单利）
    var termMonths: Int               // 贷款期限（月）
    var method: Int                   // RepayMethod.rawValue
    var dueDate: Date?                // 本期还款日
    var periodInterest: Double?       // 本期截至当前应还利息
    var periodAmount: Double?         // 本期应还金额
    var maturityDate: Date?           // 贷款到期日
    var account: String = ""          // 还款账号
    var institution: String = ""      // 贷款机构名称
    // 匹配上还款计划以后填
    var periodsLeft: Int?
    var interestLeft: Double?         // 剩余各期利息合计（截图给的）
    var paidPeriods: Int?
}

/// 一条已还记录（带本金/利息拆分）
struct CbeRepay {
    var index: Int = 0            // 页面上的期号（1 = 最新一期），0 = 没认出来
    var date: Date
    var amount: Double
    var principal: Double = -1
    var interest: Double = -1
}

/// 还款计划里的一期
struct CbePlanItem {
    var index: Int
    var date: Date
    var amount: Double
    var principal: Double = -1
    var interest: Double = -1
}

/// 一张「还款计划」截图
struct CbePlan {
    var method: Int
    var items: [CbePlanItem]
}

struct LoanCbeResult {
    var draws: [CbeDraw] = []
    var repayPages: [[CbeRepay]] = []  // 每张「还款记录」截图一组（还没合并）
    var repays: [CbeRepay] = []        // resolve 之后：整平台去重好的还款记录
    var repaysByDraw: [Int: [CbeRepay]] = [:]  // 每笔用款各自的还款记录
    var plans: [CbePlan] = []
    var declaredCount: Int?           // 用款记录页的「待还款，共 N 笔」
    var pages: [String] = []

    var isEmpty: Bool { draws.isEmpty && repayPages.isEmpty }

    /// 匹配还款计划并算出每笔的剩余期数 / 剩余利息；再把还款记录按笔归好
    mutating func resolve() {
        resolvePlans()
        resolveRepays()
    }

    /// 还款记录：先按「期号 + 金额」把同一笔的几屏串成一条链，再把链分给最像的那笔用款
    ///
    /// 期号是页面上印的（1 = 最新一期），跨屏连续。两屏如果在同样的期号上金额也一样，
    /// 就是同一笔的上下屏；金额对不上就是另一笔（同一个平台可能借了好几笔一模一样的）。
    /// 先串链再分笔，是因为同平台其它笔的形制可能很像，单看一屏分不出来。
    private mutating func resolveRepays() {
        let chains = Self.chainPages(repayPages)
        guard !chains.isEmpty, !draws.isEmpty else { return }
        var used = Set<Int>()
        var assigned: [Int: [CbeRepay]] = [:]
        // 按用款日先后一笔笔来，同一套参数的几笔各分一条链（它们本来就各有各的还款）
        for (di, d) in draws.enumerated() {
            var best: (ci: Int, score: Double, near: Double)?
            for (ci, c) in chains.enumerated() where !used.contains(ci) {
                guard let s = Self.chainScore(d, c) else { continue }
                // 距离：链里最靠近用款日的那笔还款隔了几天（借新还旧那一笔就在用款日前后，靠它分开同参数的两笔）
                // 只看月/日：借新还旧那一笔「额外还款」就发生在用款日前后，同参数的两笔靠它分开
                let near = c.map { Self.dayOfYearGap($0.date, d.drawDate) }.min() ?? 999
                if UserDefaults.standard.string(forKey: "testCbe") != nil { print("CBE cand draw=\(d.drawDate) chain#\(ci) s=\(s) near=\(near)") }
                if let b = best {
                    // 误差差不多时，看谁跟用款日更贴
                    if abs(s - b.score) < 0.05 ? (near < b.near - 0.5) : (s < b.score - 1e-9) {
                        best = (ci, s, near)
                    }
                } else {
                    best = (ci, s, near)
                }
            }
            guard let b = best, b.score < 0.5 else { continue }
            used.insert(b.ci)
            assigned[di] = chains[b.ci]
        }
        repaysByDraw = assigned
        repays = assigned.keys.sorted().flatMap { assigned[$0] ?? [] }.sorted { $0.date > $1.date }
    }

    /// 两天的「月/日」差几天（跨年也算最近的那个，只管月日不管年）
    private static func dayOfYearGap(_ a: Date, _ b: Date) -> Double {
        let cal = LoanCbeParser.cal
        func doy(_ x: Date) -> Int {
            var c = DateComponents(); c.year = 2000
            c.month = cal.component(.month, from: x); c.day = cal.component(.day, from: x)
            let d = cal.date(from: c) ?? x
            return cal.ordinality(of: .day, in: .year, for: d) ?? 1
        }
        let gap = abs(Double(doy(a) - doy(b)))
        return min(gap, 365 - gap)
    }

    /// 按期号去重（同一期号留第一条；没期号的按日期+金额去重）
    private static func dedupeByIndex(_ xs: [CbeRepay]) -> [CbeRepay] {
        var out: [CbeRepay] = []
        var seenIndex = Set<Int>()
        for x in xs {
            if x.index > 0 {
                guard !seenIndex.contains(x.index) else { continue }
                seenIndex.insert(x.index)
            } else if out.contains(where: { LoanCbeParser.cal.isDate($0.date, inSameDayAs: x.date) && abs($0.amount - x.amount) < 0.01 }) {
                continue
            }
            out.append(x)
        }
        return out.sorted { $0.date > $1.date }
    }


    /// 把一页页「还款记录」串成若干条链，一条链 = 一笔用款的完整还款记录
    ///
    /// 滚动截图的关系很明确：后一屏的开头就是前一屏的中后段。所以只认「上一屏的尾巴 == 这一屏的开头」
    /// 这种对齐（至少 2 条完全一样）。不能只要「有相同的期号金额就在一起」——同一个平台
    /// 借了几笔一模一样的，不同笔的中间那些期号金额本来就完全相同，那样会把两笔的记录糊成一条。
    static func chainPages(_ pages: [[CbeRepay]]) -> [[CbeRepay]] {
        var chains: [[[CbeRepay]]] = []
        // 先排好序，保证每次跑出来的结果一样（多的、新的在前）
        let sorted = pages.filter { !$0.isEmpty }.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return (a.first?.date ?? .distantPast) > (b.first?.date ?? .distantPast)
        }
        for page in sorted {
            var hit: (ci: Int, len: Int)?
            for (ci, chain) in chains.enumerated() {
                // 这一屏得给这条链补上新的一期，否则就是另一笔了
                // （同一平台借了几笔一样的，中段那些期号金额本来就完全相同，不能靠它们认亲）
                guard extends(chain, page) else { continue }
                for a in chain {
                    let len = tailToHead(a, page)
                    if len >= 2, len > (hit?.len ?? 1) { hit = (ci, len) }
                }
            }
            if let h = hit { chains[h.ci].append(page) } else { chains.append([page]) }
        }
        return chains.map { LoanCbeResult.mergePages($0) }
    }

    /// 这一屏有没有给链补上新的一期（期号没被覆盖，或者没期号的日期+金额没出现过）
    private static func extends(_ chain: [[CbeRepay]], _ page: [CbeRepay]) -> Bool {
        let have = Set(chain.flatMap { $0 }.filter { $0.index > 0 }.map(\.index))
        if page.contains(where: { $0.index > 0 && !have.contains($0.index) }) { return true }
        if page.contains(where: { $0.index == 0 }) {
            let known = chain.flatMap { $0 }.filter { $0.index == 0 }
            return page.contains { p in
                p.index == 0 && !known.contains { LoanCbeParser.cal.isDate($0.date, inSameDayAs: p.date) && abs($0.amount - p.amount) < 0.01 }
            }
        }
        return false
    }

    /// a 的尾巴和 b 的开头能对上几条（日期 + 金额全一样）
    private static func tailToHead(_ a: [CbeRepay], _ b: [CbeRepay]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        for k in 0..<a.count {
            var n = 0
            while k + n < a.count, n < b.count,
                  LoanCbeParser.cal.isDate(a[k + n].date, inSameDayAs: b[n].date),
                  abs(a[k + n].amount - b[n].amount) < 0.01 { n += 1 }
            if n >= 2 { return n }
        }
        return 0
    }

    /// 同一笔的几屏合并：有期号按期号，没期号按日期+金额
    static func mergePages(_ pages: [[CbeRepay]]) -> [CbeRepay] {
        var all: [CbeRepay] = []
        for p in pages { all += p }
        return dedupeByIndex(all)
    }

    /// 拿来判断「几笔用款其实一模一样」的依据
    private static func signature(_ d: CbeDraw) -> String {
        String(format: "%d|%.2f|%.2f|%.2f", d.method, d.amount, d.principalLeft, d.rate)
    }

    /// 这一屏还款记录像不像这笔用款（0 = 一模一样）。用众数，别被续贷那两期的异常值带偏
    private static func chainScore(_ d: CbeDraw, _ c: [CbeRepay]) -> Double? {
        // 还没借出来就还款的记录，肯定不是这一笔（同一个平台借了好几笔、金额利率都一样时靠这个分开）
        if c.contains(where: { $0.date < d.drawDate.addingTimeInterval(-86400) }) { return nil }
        if d.method == RepayMethod.equalPrincipal.rawValue {
            // 等额本金：记录里有本金，且每期本金 ≈ 未还本金 / 剩余期数
            guard let actual = LoanCbeParser.mode(c.map { $0.principal }.filter { $0 > 0 }), actual > 0 else { return nil }
            let n = d.periodsLeft ?? 1
            let expect = d.principalLeft / Double(max(1, n))
            guard expect > 0 else { return nil }
            return abs(expect - actual) / expect
        }
        if d.method == RepayMethod.interestOnly.rawValue {
            // 先息后本：本金应该是 0，每期利息 ≈ 本金 × 年利率 / 12
            guard !c.contains(where: { $0.principal > 0.01 }) else { return nil }
            let expect = d.principalLeft * d.rate / 1200
            guard expect > 0, let actual = LoanCbeParser.mode(c.map { $0.interest }.filter { $0 > 0 }) else { return nil }
            return abs(expect - actual) / expect
        }
        return nil
    }

    /// 匹配还款计划并算出每笔的剩余期数 / 剩余利息
    private mutating func resolvePlans() {
        guard !plans.isEmpty, !draws.isEmpty else { return }
        // 先算所有候选的匹配分（越小越好）
        struct Pair { let draw: Int; let plan: Int; let score: Double }
        var pairs: [Pair] = []
        for (di, d) in draws.enumerated() {
            for (pi, p) in plans.enumerated() where p.method == d.method && !p.items.isEmpty {
                guard let s = Self.score(d, p) else { continue }
                pairs.append(Pair(draw: di, plan: pi, score: s))
            }
        }
        pairs.sort { $0.score < $1.score }
        var usedDraw = Set<Int>(), usedPlan = Set<Int>()
        for x in pairs {
            guard !usedDraw.contains(x.draw), !usedPlan.contains(x.plan) else { continue }
            usedDraw.insert(x.draw); usedPlan.insert(x.plan)
            let p = plans[x.plan]
            draws[x.draw].periodsLeft = p.items.count
            draws[x.draw].interestLeft = p.items.reduce(0) { $0 + max(0, $1.interest) }.rounded(to: 2)
            if draws[x.draw].paidPeriods == nil, let maxIndex = p.items.map(\.index).max() {
                let paid = maxIndex - p.items.count
                if paid > 0 { draws[x.draw].paidPeriods = paid }
            }
        }
    }

    /// 这笔用款和这张计划页像不像：返回误差，nil = 不像（还款方式都不是同一个）
    private static func score(_ d: CbeDraw, _ p: CbePlan) -> Double? {
        let n = p.items.count
        guard n > 0 else { return nil }
        if p.method == RepayMethod.equalPrincipal.rawValue {
            // 等额本金：每期还的本金固定 = 剩余本金 / 剩余期数
            let expect = d.principalLeft / Double(n)
            let actual = LoanCbeParser.mode(p.items.map { $0.principal }.filter { $0 > 0 })
            guard let actual, actual > 0 else { return nil }
            return abs(expect - actual) / max(expect, 1)
        }
        if p.method == RepayMethod.interestOnly.rawValue {
            // 先息后本：每期利息 ≈ 本金 × 年利率 / 12
            let expect = d.principalLeft * d.rate / 1200
            guard expect > 0 else { return nil }
            let actual = LoanCbeParser.mode(p.items.map { $0.interest }.filter { $0 > 0 })
            guard let actual, actual > 0 else { return nil }
            return abs(expect - actual) / expect
        }
        return nil
    }


}

enum LoanCbeParser {
    static var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()


    static func mode(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let rounded = xs.map { ($0 * 100).rounded() }
        var count: [Double: Int] = [:]
        for r in rounded { count[r, default: 0] += 1 }
        guard let best = count.max(by: { $0.value < $1.value }) else { return nil }
        return best.key / 100
    }

    static func parse(lines raw: [String], now: Date = Date()) -> LoanCbeResult? {
        let lines = raw.map { LoanScreenParser.normalize($0) }.filter { !$0.isEmpty }
        let text = lines.joined(separator: " ")

        // 用款明细：一笔一屏，最主要的数据来源
        if text.contains("用款明细") || (text.contains("未还本金") && text.contains("贷款期限")) {
            guard let d = detail(lines) else { return nil }
            var r = LoanCbeResult()
            r.draws = [d]
            r.pages = [L("用款明细")]
            return r
        }
        // 还款计划
        if text.contains("还款计划") && text.contains("还款方式") {
            guard let p = plan(lines) else { return nil }
            var r = LoanCbeResult()
            r.plans = [p]
            r.pages = [L("还款计划")]
            return r
        }
        // 还款记录
        if text.contains("还款记录") && (text.contains("已还") || text.contains("逾期待还款")) {
            let rs = repays(lines)
            guard !rs.isEmpty else { return nil }
            var r = LoanCbeResult()
            r.repayPages = [rs]
            r.pages = [L("还款记录")]
            return r
        }
        // 用款记录（列表）
        if text.contains("用款记录") {
            let n = LoanScreenParser.match(text, #"共\s*(\d+)\s*笔"#).flatMap { Int($0[1]) }
            var r = LoanCbeResult()
            r.declaredCount = n
            r.pages = [L("用款记录")]
            // 列表页有「2025/11/24用款」，光靠它也能认出这是中银的格式
            guard text.contains("用款") else { return nil }
            return r
        }
        return nil
    }

    // MARK: - 用款明细（一笔一屏）
    //
    // OCR 会把同一行上的东西并成一行，所以按「标签后面的同一行找值」来取，
    // 同一行没有再看下一行。实际长这样：
    //   未还本金（人民币元） / 54,153.84
    //   本期还款日  2026/12/25  还款记录
    //   本期截至当前  55.95
    //   贷款金额  64,000.00  还款计划
    //   还款方式  按月等额本金
    //   用款日  2025/11/24

    private static func detail(_ lines: [String]) -> CbeDraw? {
        let num = #"(?<![\d.])([\d,]+\.\d{1,2})"#
        let dayPat = #"(20\d{2}[/\-.]\d{1,2}[/\-.]\d{1,2})"#

        /// 标签后面同一行的第一个匹配；同一行取不到就看下一行整行
        func pick(_ label: String, _ pattern: String) -> String? {
            for s in lines {
                guard let r = s.range(of: label) else { continue }
                if let m = LoanScreenParser.match(String(s[r.upperBound...]), pattern) { return m[1] }
            }
            for (i, s) in lines.enumerated() where s.contains(label) {
                guard i + 1 < lines.count else { continue }
                if let m = LoanScreenParser.match(lines[i + 1], "^\\s*" + pattern) { return m[1] }
            }
            return nil
        }
        func pickNum(_ label: String) -> Double? { pick(label, num).flatMap { LoanScreenParser.moneyZero($0) } }
        func pickDay(_ label: String) -> Date? { pick(label, dayPat).flatMap { day($0) } }
        /// 标签后面的文字（还款方式、账号这类）
        func pickText(_ label: String) -> String {
            for s in lines {
                guard let r = s.range(of: label) else { continue }
                let t = String(s[r.upperBound...])
                    .replacingOccurrences(of: "：", with: "").replacingOccurrences(of: ":", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { return t }
            }
            return ""
        }

        guard let amt = pickNum("贷款金额"), amt > 0 else { return nil }
        guard let used = pickDay("用款日") else { return nil }

        var d = CbeDraw(drawDate: used, amount: amt,
                        principalLeft: pickNum("未还本金") ?? -1,
                        rate: pick("年利率", #"([\d.]+)\s*%"#).flatMap { Double($0) } ?? 0,
                        termMonths: pick("贷款期限", #"(\d+)\s*个月"#).flatMap { Int($0) } ?? 0,
                        method: RepayMethod.none.rawValue,
                        dueDate: pickDay("本期还款日"),
                        periodInterest: pickNum("本期截至当前") ?? pickNum("应还利息"),
                        periodAmount: pickNum("本期应还金额"),
                        maturityDate: pickDay("贷款到期日"),
                        account: pickText("还款账号"),
                        institution: pickText("贷款机构名称"))
        if let rm = RepayMethod.from(lines.joined(separator: " ")) { d.method = rm.rawValue }
        if d.principalLeft < 0 { d.principalLeft = amt }
        return d
    }

    // MARK: - 还款记录
    //
    //   1  2026/11/25  已还90.42
    //   本金0.00|利息90.42

    private static func repays(_ lines: [String]) -> [CbeRepay] {
        var out: [CbeRepay] = []
        let dayPat = #"(20\d{2}[/\-.]\d{1,2}[/\-.]\d{1,2})"#
        for (i, s) in lines.enumerated() {
            guard let dt = day(s) else { continue }
            // 期号：可能在这一行开头（"1  2026/11/25  已还90.42"），也可能单独占前后一行
            var idx = 0
            if let m = LoanScreenParser.match(s, #"^(\d{1,2})\s"#) { idx = Int(m[1]) ?? 0 }
            if idx == 0, i + 1 < lines.count, let m = LoanScreenParser.match(lines[i + 1], #"^(\d{1,2})$"#) {
                idx = Int(m[1]) ?? 0
            }
            if idx == 0, i > 0, let m = LoanScreenParser.match(lines[i - 1], #"^(\d{1,2})$"#) {
                idx = Int(m[1]) ?? 0
            }
            var amount: Double?
            var principal: Double = -1
            var interest: Double = -1
            for j in i...min(i + 2, lines.count - 1) {
                let t = lines[j]
                if amount == nil, let m = LoanScreenParser.match(t, #"已还\s*[¥]?\s*([\d,]+\.\d{1,2})"#) {
                    amount = LoanScreenParser.money(m[1])
                }
                if interest < 0, let m = matchParts(t) { (principal, interest) = m }
            }
            if amount == nil, principal >= 0, interest >= 0 { amount = principal + interest }
            guard let a = amount, a > 0 else { continue }
            // 拆不出本金/利息的那几条：按「全是利息」记，这样累计已付利息宁可多一点也不会漏
            if principal < 0, interest < 0 { principal = 0; interest = a }
            out.append(CbeRepay(index: idx, date: dt, amount: a, principal: principal, interest: interest))
        }
        return out
    }

    /// 「本金0.00|利息90.42」——OCR 常把竖线认成 1 或干脆吃掉，所以中间那段放宽
    static func matchParts(_ s: String) -> (Double, Double)? {
        guard let m = LoanScreenParser.match(s, #"本金\s*[¥]?\s*([\d,]+\.\d{2}).{0,3}?利息\s*[¥]?\s*([\d,]+\.\d{2})"#) else { return nil }
        // 本金可能是 0.00（先息后本），所以允许 0
        guard let p = LoanScreenParser.moneyZero(m[1]), let it = LoanScreenParser.moneyZero(m[2]) else { return nil }
        return (p, it)
    }

    // MARK: - 还款计划
    //
    //   还款方式：按月等额本金
    //   共11期  单位：人民币元
    //   13期•  ¥5,062.98
    //   2026/12/25  本金¥4,923.08 | 利息¥139.90

    private static func plan(_ lines: [String]) -> CbePlan? {
        guard let rm = RepayMethod.from(lines.joined(separator: " ")) else { return nil }
        let dayPat = #"(20\d{2}[/\-.]\d{1,2}[/\-.]\d{1,2})"#
        var items: [CbePlanItem] = []
        for (i, s) in lines.enumerated() {
            guard let m = LoanScreenParser.match(s, #"^(\d{1,2})\s*期"#), let idx = Int(m[1]) else { continue }
            // 金额在这一行；日期、本金利息在下一行（OCR 有时也会并到同一行）
            var amount = LoanScreenParser.match(s, #"[¥￥]\s*([\d,]+\.\d{1,2})"#).flatMap { LoanScreenParser.money($0[1]) }
            var dt: Date?
            var parts: (Double, Double)?
            for j in i...min(i + 2, lines.count - 1) {
                let t = lines[j]
                if dt == nil { dt = day(t) }
                if parts == nil { parts = matchParts(t) }
                if j > i, amount == nil, let a = LoanScreenParser.match(t, #"^\s*[¥￥]\s*([\d,]+\.\d{1,2})"#).flatMap({ LoanScreenParser.money($0[1]) }) {
                    amount = a
                }
            }
            guard let a = amount ?? (parts.map { $0.0 + $0.1 }) else { continue }
            guard let d = dt else { continue }
            items.append(CbePlanItem(index: idx, date: d, amount: a,
                                     principal: parts?.0 ?? -1, interest: parts?.1 ?? -1))
        }
        guard !items.isEmpty else { return nil }
        items.sort { $0.index < $1.index }
        return CbePlan(method: rm.rawValue, items: items)
    }

    // MARK: - 合并多张截图

    static func merge(_ input: [LoanCbeResult]) -> LoanCbeResult {
        var r = LoanCbeResult()
        for x in input {
            r.declaredCount = x.declaredCount ?? r.declaredCount
            for p in x.pages where !r.pages.contains(p) { r.pages.append(p) }
            // 用款明细：同一个「用款日 + 金额」只留一份（重复截图）
            for d in x.draws {
                if let i = r.draws.firstIndex(where: { sameDay($0.drawDate, d.drawDate) && abs($0.amount - d.amount) < 0.01 }) {
                    // 后到的信息更全，就补上空的字段
                    if r.draws[i].periodInterest == nil { r.draws[i].periodInterest = d.periodInterest }
                    if r.draws[i].dueDate == nil { r.draws[i].dueDate = d.dueDate }
                    if r.draws[i].maturityDate == nil { r.draws[i].maturityDate = d.maturityDate }
                } else {
                    r.draws.append(d)
                }
            }
            r.repayPages.append(contentsOf: x.repayPages)
            r.plans.append(contentsOf: x.plans)
        }
        r.draws.sort { $0.drawDate < $1.drawDate }
        r.resolve()
        return r
    }

    // MARK: - 小工具

    private static func sameDay(_ a: Date, _ b: Date) -> Bool {
        cal.isDate(a, inSameDayAs: b)
    }

    private static func day(_ s: String) -> Date? {
        if let m = LoanScreenParser.match(s, #"(20\d{2})\s*[/\-.年]\s*(\d{1,2})\s*[/\-.月]\s*(\d{1,2})"#),
           let d = LoanScreenParser.make(Int(m[1])!, Int(m[2])!, Int(m[3])!) { return d }
        // OCR 偶尔把 2027/03/25 认成 2027103/25（月份前面多一个 1、斜杠丢了）
        if let m = LoanScreenParser.match(s, #"(?:^|\s)(20\d{2})\D{0,2}(\d{1,3})\D{1,2}(\d{1,2})(?:\s|$)"#),
           var month = Int(m[2]) {
            if month > 12 { month %= 100 }          // 103 → 03
            return LoanScreenParser.make(Int(m[1])!, month, Int(m[3])!)
        }
        return nil
    }

}
