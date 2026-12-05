import Foundation

// MARK: - 借款 App 截图识别（微粒贷这类"借还记录 / 提前还清"页面，以及"查账还款 / 还款计划 / 提前还款"页面）
//
// 识别出来的东西分三种：
// - 借款明细：哪天借了多少，状态（还款中/已还清），现在还欠多少，还款方式，还剩几期
// - 还款记录：哪天还了多少
// - 还款计划：将来哪天要还多少
// 另外还有整体数字：现在总共还欠多少（含利息）、剩余本金、当前利息、每月几号还

struct ParsedDraw {
    var date: Date
    var amount: Double
    var status: Int?          // 0 还款中，1 已还清
    var owed: Double?         // 现在还欠
    var method: String = ""
    var periodsLeft: Int?
    var yearGuessed = false
    var unknownYear = false   // 这一屏顶部没拍到年份标题，先空着，合并时再推断
    var group = -1            // 年份推不出来时：属于第几张截图（预览里按截图让用户选年份）
}

struct ParsedRepay {
    var date: Date
    var amount: Double
    var yearGuessed = false
    var unknownYear = false
    var group = -1
}

struct ParsedDue {
    var date: Date
    var amount: Double
}

struct LoanScreenResult {
    var draws: [ParsedDraw] = []
    var repays: [ParsedRepay] = []
    var dues: [ParsedDue] = []
    var balanceTotal: Double?        // 现在总共还欠（含利息）
    var balancePrincipal: Double?    // 剩余本金
    var interest: Double?            // 当前利息
    var dueDay: Int?                 // 每月几号还
    var pages: [String] = []         // 认出来的页面（显示给用户看）
    var firstHeaderYear: Int?        // 这张图里第一个年份标题

    var isEmpty: Bool { draws.isEmpty && repays.isEmpty && dues.isEmpty && balanceTotal == nil && balancePrincipal == nil }
}

enum LoanScreenParser {
    static var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()

    static func parse(lines raw: [String], now: Date = Date()) -> LoanScreenResult {
        let lines = raw.map(normalize)
        var r = LoanScreenResult()
        var year: Int?
        let nowYear = cal.component(.year, from: now)
        let nowMonth = cal.component(.month, from: now)

        // 还款计划这类不带年份的将来日期：按顺序往后推
        var dueYear: Int?
        var dueLastMonth = 0
        func dueDate(_ m: Int, _ d: Int) -> Date? {
            if dueYear == nil { dueYear = m >= nowMonth - 1 ? nowYear : nowYear + 1 }
            else if m < dueLastMonth { dueYear! += 1 }
            dueLastMonth = m
            return make(dueYear!, m, d)
        }

        // 列表里只写"12月26日"的日期：年份来自上面的"2025 年"标题；
        // 这一屏顶部没拍到标题的，先标成"年份未知"（第二个值为 true），合并所有截图时再推断
        func listDate(_ m: Int, _ d: Int) -> (Date, Bool)? {
            if let y = year { return make(y, m, d).map { ($0, false) } }
            return make(nowYear, m, d).map { ($0, true) }
        }

        /// 在第 i 行（或下一两行）找日期
        func findDate(from i: Int, sameLine: Bool) -> (Date, Bool)? {
            let range = sameLine ? [i, i + 1, i + 2] : [i + 1, i + 2]
            for j in range where j < lines.count {
                let s = j == i ? lines[j] : fixDateOCR(lines[j])
                if let m = match(s, #"(20\d{2})\s*[/年.\-]\s*(\d{1,2})\s*[/月.\-]\s*(\d{1,2})"#),
                   let d = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) { return (d, false) }
                if let m = match(s, #"(\d{1,2})\s*月\s*(\d{1,2})\s*日"#), let x = listDate(Int(m[1])!, Int(m[2])!) { return x }
                // 下一行是另一笔了，就别再往下找
                if j > i, match(lines[j], #"[¥]\s*\d"#) != nil { break }
            }
            return nil
        }

        func addPage(_ p: String) { if !r.pages.contains(p) { r.pages.append(p) } }

        for (i, s) in lines.enumerated() {
            // 年份标题："2025年"
            if let m = match(s, #"^(20\d{2})\s*年$"#) {
                year = Int(m[1])
                if r.firstHeaderYear == nil { r.firstHeaderYear = year }
                continue
            }

            // 微粒贷：借款 ¥31000.00  还款中 / 已还清 / 应还 ¥17529.71
            if let m = match(s, #"借款\s*¥\s*([\d,]+(?:\.\d+)?)"#), let amt = num(m[1]), amt > 0 {
                var d = ParsedDraw(date: now, amount: amt)
                if s.contains("已还清") { d.status = 1 } else if s.contains("还款中") { d.status = 0 }
                if let o = match(s, #"应还\s*¥\s*([\d,]+(?:\.\d+)?)"#) {
                    d.owed = num(o[1]); d.status = 0; addPage(L("提前还清（每笔还欠多少）"))
                } else {
                    addPage(L("借款记录"))
                }
                if let (date, unknown) = findDate(from: i, sameLine: false) {
                    d.date = date; d.unknownYear = unknown
                    r.draws.append(d)
                }
                continue
            }

            // 微粒贷：还款 ¥4035.01（下一行是日期）
            if let m = match(s, #"^(?:还)?款\s*¥\s*([\d,]+(?:\.\d+)?)"#), let amt = num(m[1]), amt > 0 {
                addPage(L("还款记录"))
                if let (date, unknown) = findDate(from: i, sameLine: false) {
                    r.repays.append(ParsedRepay(date: date, amount: amt, unknownYear: unknown))
                }
                continue
            }

            // 微粒贷提前还清页：总计 ¥12345.67
            if let m = match(s, #"总计\s*¥\s*([\d,]+(?:\.\d+)?)"#) { r.balanceTotal = num(m[1]); continue }

            // 另一种：2026年3月21日 借16,000.00元 | 先息后本
            if let m = match(s, #"(20\d{2})年(\d{1,2})月(\d{1,2})日\s*借\s*([\d,]+(?:\.\d+)?)\s*元(?:\s*[|｜]\s*(\S+))?"#),
               let date = make(Int(m[1])!, Int(m[2])!, Int(m[3])!), let amt = num(m[4]) {
                addPage(L("借款明细（提前还款页）"))
                var d = ParsedDraw(date: date, amount: amt, status: 0)
                d.method = m[5]
                for k in stride(from: i - 1, through: max(0, i - 3), by: -1) {
                    if d.periodsLeft == nil, let p = match(lines[k], #"还剩\s*(\d+)\s*期"#) { d.periodsLeft = Int(p[1]) }
                    if d.owed == nil, let p = match(lines[k], #"^([\d,]+\.\d{2})(?:\s|$|限)"#) { d.owed = num(p[1]); break }
                }
                r.draws.append(d)
                continue
            }

            // 还款计划：12月07日应还 814.50
            if let m = match(s, #"(\d{1,2})月(\d{1,2})日\s*应还\s*([\d,]+\.\d{2})"#),
               let date = dueDate(Int(m[1])!, Int(m[2])!), let amt = num(m[3]) {
                addPage(L("还款计划"))
                r.dues.append(ParsedDue(date: date, amount: amt))
                continue
            }
            // 首页：12月7日应还（元） 下一行 814.50
            if let m = match(s, #"(\d{1,2})月(\d{1,2})日\s*应还\s*[（(]元[)）]"#), i + 1 < lines.count,
               let a = match(lines[i + 1], #"^([\d,]+\.\d{2})"#), let amt = num(a[1]),
               let date = dueDate(Int(m[1])!, Int(m[2])!) {
                addPage(L("本期应还"))
                r.dues.append(ParsedDue(date: date, amount: amt))
                continue
            }

            // 剩余本金 / 当前利息 / 总应还（数字可能在同一行，也可能在下一行）
            if s.contains("剩余本金") {
                if let m = match(s, #"剩余本金\s*([\d,]+\.\d{2})"#) { r.balancePrincipal = num(m[1]) }
                else if i + 1 < lines.count, let m = match(lines[i + 1], #"^([\d,]+\.\d{2})"#) { r.balancePrincipal = num(m[1]) }
            }
            if let m = match(s, #"当前利息\s*([\d,]+\.\d{2})"#) { r.interest = num(m[1]) }
            if s.contains("总应还") {
                if let m = match(s, #"总应还\s*([\d,]+\.\d{2})"#) { r.balanceTotal = num(m[1]) }
                else if i + 1 < lines.count, let m = match(lines[i + 1], #"^([\d,]+\.\d{2})"#) { r.balanceTotal = num(m[1]) }
            }
            if let m = match(s, #"每月\s*(\d{1,2})\s*日"#), let d = Int(m[1]), (1...31).contains(d) { r.dueDay = d }
        }
        return r
    }

    /// 推断"年份未知"的记录属于哪一年。
    /// 列表是按时间倒序的，一屏顶部没拍到年份标题的那几笔，和上一屏底部是同一年。
    /// 截图顺序不可靠（相册里选的顺序不一定是列表顺序），所以靠截图之间重叠的记录来对：
    /// 同一笔（同月日、同金额）在别的截图里年份明确，就用那个年份。
    /// 实在对不上的：用这一屏第一个标题年份 + 1（不超过今年），并标成"年份?"让用户核对
    static func resolveYears(_ input: [LoanScreenResult], now: Date = Date()) -> [LoanScreenResult] {
        var rs = input
        func sig(_ kind: String, _ date: Date, _ amount: Double) -> String {
            let c = cal.dateComponents([.month, .day], from: date)
            return "\(kind):\(c.month!)-\(c.day!):\(Int64((amount * 100).rounded()))"
        }
        func year(_ d: Date) -> Int { cal.component(.year, from: d) }
        func setYear(_ d: Date, _ y: Int) -> Date {
            let c = cal.dateComponents([.month, .day], from: d)
            return make(y, c.month!, c.day!) ?? d
        }
        var progress = true
        while progress {
            progress = false
            var known: [String: Set<Int>] = [:]
            for r in rs {
                for d in r.draws where !d.unknownYear { known[sig("d", d.date, d.amount), default: []].insert(year(d.date)) }
                for p in r.repays where !p.unknownYear { known[sig("r", p.date, p.amount), default: []].insert(year(p.date)) }
            }
            for i in rs.indices {
                var votes: [Int: Int] = [:]
                for d in rs[i].draws where d.unknownYear {
                    if let ys = known[sig("d", d.date, d.amount)], ys.count == 1 { votes[ys.first!, default: 0] += 1 }
                }
                for p in rs[i].repays where p.unknownYear {
                    if let ys = known[sig("r", p.date, p.amount)], ys.count == 1 { votes[ys.first!, default: 0] += 1 }
                }
                guard let y = votes.max(by: { $0.value < $1.value })?.key else { continue }
                for j in rs[i].draws.indices where rs[i].draws[j].unknownYear {
                    rs[i].draws[j].date = setYear(rs[i].draws[j].date, y); rs[i].draws[j].unknownYear = false
                }
                for j in rs[i].repays.indices where rs[i].repays[j].unknownYear {
                    rs[i].repays[j].date = setYear(rs[i].repays[j].date, y); rs[i].repays[j].unknownYear = false
                }
                progress = true
            }
        }
        // 对不上的：标题年份 + 1，或今年；日期不能晚于今天
        let nowYear = year(now)
        for i in rs.indices {
            let base = min(rs[i].firstHeaderYear.map { $0 + 1 } ?? nowYear, nowYear)
            func fix(_ d: Date) -> Date {
                var x = setYear(d, base)
                if x > now { x = setYear(d, base - 1) }
                return x
            }
            for j in rs[i].draws.indices where rs[i].draws[j].unknownYear {
                rs[i].draws[j].date = fix(rs[i].draws[j].date)
                rs[i].draws[j].unknownYear = false; rs[i].draws[j].yearGuessed = true; rs[i].draws[j].group = i
            }
            for j in rs[i].repays.indices where rs[i].repays[j].unknownYear {
                rs[i].repays[j].date = fix(rs[i].repays[j].date)
                rs[i].repays[j].unknownYear = false; rs[i].repays[j].yearGuessed = true; rs[i].repays[j].group = i
            }
        }
        return rs
    }

    /// 多张截图合起来：同一天同金额的算同一笔（同一张图里出现两次就是两笔）
    static func merge(_ input: [LoanScreenResult], now: Date = Date()) -> LoanScreenResult {
        let results = resolveYears(input, now: now)
        var out = LoanScreenResult()
        var drawOrder: [String] = [], drawMap: [String: [ParsedDraw]] = [:]
        var repOrder: [String] = [], repMap: [String: [ParsedRepay]] = [:]
        var dueMap: [String: ParsedDue] = [:], dueOrder: [String] = []

        for r in results {
            var seen: [String: Int] = [:]
            for d in r.draws {
                let k = key(d.date, d.amount)
                let n = seen[k, default: 0]; seen[k] = n + 1
                if drawMap[k] == nil { drawOrder.append(k); drawMap[k] = [] }
                if n < drawMap[k]!.count {
                    var old = drawMap[k]![n]
                    if d.status != nil { old.status = d.status }
                    if d.owed != nil { old.owed = d.owed }
                    if !d.method.isEmpty { old.method = d.method }
                    if d.periodsLeft != nil { old.periodsLeft = d.periodsLeft }
                    old.yearGuessed = old.yearGuessed && d.yearGuessed
                    drawMap[k]![n] = old
                } else {
                    drawMap[k]!.append(d)
                }
            }
            seen = [:]
            for p in r.repays {
                let k = key(p.date, p.amount)
                let n = seen[k, default: 0]; seen[k] = n + 1
                if repMap[k] == nil { repOrder.append(k); repMap[k] = [] }
                if n >= repMap[k]!.count { repMap[k]!.append(p) }
            }
            for d in r.dues {
                let k = key(d.date, 0)
                if dueMap[k] == nil { dueOrder.append(k) }
                dueMap[k] = d
            }
            out.balanceTotal = r.balanceTotal ?? out.balanceTotal
            out.balancePrincipal = r.balancePrincipal ?? out.balancePrincipal
            out.interest = r.interest ?? out.interest
            out.dueDay = r.dueDay ?? out.dueDay
            for p in r.pages where !out.pages.contains(p) { out.pages.append(p) }
        }
        out.draws = drawOrder.flatMap { drawMap[$0]! }.sorted { $0.date > $1.date }
        out.repays = repOrder.flatMap { repMap[$0]! }.sorted { $0.date > $1.date }
        out.dues = dueOrder.map { dueMap[$0]! }.sorted { $0.date < $1.date }
        // 只有每笔的"应还"、没有总计时，自己加起来
        if out.balanceTotal == nil {
            let owed = out.draws.compactMap(\.owed)
            if let i = out.interest, let p = out.balancePrincipal { out.balanceTotal = p + i }
            else if !owed.isEmpty, out.draws.contains(where: { $0.method.isEmpty && $0.owed != nil }) { out.balanceTotal = owed.reduce(0, +) }
        }
        return out
    }

    static func key(_ date: Date, _ amount: Double) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d:%lld", c.year!, c.month!, c.day!, Int64((amount * 100).rounded()))
    }

    // MARK: - 小工具

    static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "￥", with: "¥")
        let map: [Character: Character] = ["０": "0", "１": "1", "２": "2", "３": "3", "４": "4", "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
                                           "，": ",", "．": ".", "／": "/", "：": ":"]
        t = String(t.map { map[$0] ?? $0 })
        // "52,260.20元"里的千分位逗号保留，句子里的中文逗号已经换成英文逗号，不影响按数字匹配
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// 只有日期的那一行：OCR 偶尔把 4 认成 A、把"月"认成"日"
    static func fixDateOCR(_ s: String) -> String {
        guard s.count <= 12, s.hasSuffix("日") else { return s }
        var t = String(s.map { ch -> Character in
            switch ch { case "A", "a": return "4"; case "O", "o": return "0"; case "l", "I", "|": return "1"; case "S": return "5"; default: return ch }
        })
        if let m = match(t, #"^\D{0,2}(\d{1,2})[日月](\d{1,2})日$"#) { t = "\(m[1])月\(m[2])日" }
        return t
    }

    static func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: "")) }

    static func make(_ y: Int, _ m: Int, _ d: Int) -> Date? {
        guard (1...12).contains(m), (1...31).contains(d) else { return nil }
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))
    }

    /// 返回第 0 组为整个匹配，之后为各个括号（没匹配到的括号为空字符串）
    static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }
}
