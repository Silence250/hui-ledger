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
    var termMonths: Int?      // 总期数（借款详情页给的）
    var paidPeriods: Int?     // 已还期数
    var annualRate: Double?   // 年利率 %（借款详情页能反推出来）
    var principalLeft: Double? // 这笔还剩多少本金（详情页反推的）
    var interestLeft: Double?  // 这笔剩余还要付多少利息（还款计划里给的，比按利率估算准）
    var principalPaid: Double? // 这笔已经还了多少本金（能反推就用，否则不填）
    var yearGuessed = false
    var unknownYear = false   // 这一屏顶部没拍到年份标题，先空着，合并时再推断
    var group = -1            // 年份推不出来时：属于第几张截图（预览里让用户选年份）
    var order = 0             // 在这张截图里的行号（列表顺序，用来推年份）
}

struct ParsedRepay {
    var date: Date
    var amount: Double
    var principal: Double = -1   // 其中本金，-1 = 不知道
    var interest: Double = -1    // 其中利息
    var yearGuessed = false
    var unknownYear = false
    var group = -1
    var order = 0
}

struct ParsedDue {
    var date: Date
    var amount: Double
    var principalPart: Double = -1   // 其中本金，-1 = 不知道（先息后本的前几期是 0）
    var interestPart: Double = -1    // 其中利息
}

/// 借呗这类「借款详情」页：一笔借款的合同信息（用来补全借款明细）
struct ParsedDetail {
    var startDate: Date = Date.distantPast   // 合同期限的起始日 = 借款日
    var endDate: Date?
    var amount: Double = 0
    var periodsLeft: Int = -1
    var method: String = ""
    var paidPrincipal: Double = -1
    var paidInterest: Double = -1
    // 微粒贷「借款详情」：一笔借款一页，带每期日期和应还金额
    var paidPeriods: Int = -1        // 已还N期
    var termMonths: Int = 0          // 总期数 = 已还 + 剩余
    var dues: [ParsedDue] = []       // 还没还的那几期（已还的那些只要期数，不要金额）
}

struct LoanScreenResult {
    var draws: [ParsedDraw] = []
    var repays: [ParsedRepay] = []
    var dues: [ParsedDue] = []
    var details: [ParsedDetail] = []
    var balanceTotal: Double?        // 现在总共还欠（含利息）
    var balancePrincipal: Double?    // 剩余本金
    var interest: Double?            // 当前利息
    var dueDay: Int?                 // 每月几号还
    var pages: [String] = []         // 认出来的页面（显示给用户看）
    var firstHeaderYear: Int?        // 这张图里第一个年份标题

    var isEmpty: Bool {
        draws.isEmpty && repays.isEmpty && dues.isEmpty && details.isEmpty
            && balanceTotal == nil && balancePrincipal == nil
    }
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
        // 微粒贷「借款详情」（一笔一页，带每期日期和金额）：先认，否则会被下面的「借款¥xxx」规则吃掉
        if let wd = parseWeilidaiDetail(lines, now: now) { return wd }
        // 借呗（支付宝）这类页面格式完全不同，先单独认
        if let jb = parseJiebei(lines, now: now) { return jb }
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
                // 「已还」是「已还清>」被截断认出来的样子（在还的会写「还款中」）
                if s.contains("还款中") { d.status = 0 } else if s.contains("已还") { d.status = 1 }
                if let o = match(s, #"应还\s*¥\s*([\d,]+(?:\.\d+)?)"#) {
                    d.owed = num(o[1]); d.status = 0; addPage(L("提前还清（每笔还欠多少）"))
                } else {
                    addPage(L("借款记录"))
                }
                if let (date, unknown) = findDate(from: i, sameLine: false) {
                    d.date = date; d.unknownYear = unknown; d.order = i
                    r.draws.append(d)
                }
                continue
            }

            // 微粒贷：还款 ¥4035.01（下一行是日期）
            if let m = match(s, #"^(?:还)?款\s*¥\s*([\d,]+(?:\.\d+)?)"#), let amt = num(m[1]), amt > 0 {
                addPage(L("还款记录"))
                if let (date, unknown) = findDate(from: i, sameLine: false) {
                    r.repays.append(ParsedRepay(date: date, amount: amt, unknownYear: unknown, order: i))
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
                d.order = i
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

    // MARK: - 微粒贷「借款详情」（一笔一页）
    //
    // 借款详情
    // 借款¥31000
    // • 使用中
    // 2025/12/26
    // 已还11期
    // 2026/02/02第01期  已还清
    // ……
    // 剩余13期
    // 2027/01/02第12期  应还¥1420.19
    // ……
    // 更多详情
    //
    // 一屏放不下，用户会分两张截（上半张有金额和借款日、下半张有剩下几期的金额），所以合并时要把两张拼起来。

    static func parseWeilidaiDetail(_ lines: [String], now: Date = Date()) -> LoanScreenResult? {
        let text = lines.joined(separator: " ")
        guard text.contains("借款详情") else { return nil }
        guard text.contains("已还") || text.contains("使用中") else { return nil }
        // 每期一行的特征：「2026/02/02第01期」
        guard lines.contains(where: { match($0, #"20\d{2}/\d{1,2}/\d{1,2}\s*第\s*\d{1,3}\s*期"#) != nil }) else { return nil }

        var det = ParsedDetail(amount: 0)
        var maxPeriod = 0
        for raw in lines {
            let s = raw.trimmingCharacters(in: .whitespaces)
            if let m = match(s, #"^借款\s*¥\s*([\d,]+(?:\.\d+)?)"#), let a = num(m[1]) {
                det.amount = a
                continue
            }
            if s.contains("使用中") { det.method = "" ; continue }
            // 单独的日期行 = 借款日（每期那行带「第N期」，不会匹配到这里）
            if let m = match(s, #"^(20\d{2})/(\d{1,2})/(\d{1,2})$"#),
               let d = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) {
                det.startDate = d
                continue
            }
            if let m = match(s, #"已还\s*(\d{1,3})\s*期"#), let n = Int(m[1]) { det.paidPeriods = n; continue }
            if let m = match(s, #"剩余\s*(\d{1,3})\s*期"#), let n = Int(m[1]) { det.periodsLeft = n; continue }
            // 2027/01/02第12期  应还¥1420.19  ／  2026/02/02第01期  已还清
            if let m = match(s, #"^(20\d{2})/(\d{1,2})/(\d{1,2})\s*第\s*(\d{1,3})\s*期\s*(.*)$"#),
               let d = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) {
                let period = Int(m[4])!
                maxPeriod = max(maxPeriod, period)
                let rest = m[5]
                if rest.contains("应还") || rest.contains("待还") {
                    var due: Double?
                    if let a = match(rest, #"([\d,]+\.\d{1,2})"#) { due = num(a[1]) }
                    if let amt = due, amt > 0 { det.dues.append(ParsedDue(date: d, amount: amt)) }
                    else { det.dues.append(ParsedDue(date: d, amount: 0)) }   // 有日期没金额：先占位
                }
                continue
            }
        }
        guard det.amount > 0 || !det.dues.isEmpty else { return nil }
        if det.termMonths == 0 {
            let paid = max(0, det.paidPeriods)
            if det.periodsLeft > 0, paid > 0 { det.termMonths = paid + det.periodsLeft }
            else if maxPeriod > 0 { det.termMonths = maxPeriod }
        }
        var r = LoanScreenResult()
        r.details = [det]
        r.pages = [L("借款详情（每笔分期）")]
        return r
    }

    // MARK: - 借呗（支付宝）这类页面
    //
    // 和微粒贷的「借款 ¥31000」一行式不一样，借呗是这样：
    // - 借款记录 / 还款记录列表：每行三块 —— 金额、状态（已结清 / 使用中 / 主动还款 / 系统扣款）、日期。
    //   OCR 有时把金额和状态认在同一行，所以按「记住最近的金额和状态，遇到日期就配一对」来解析。
    // - 借款详情（一笔一张）：借款金额、合同期限、还款方式、已还本金/利息、该笔额度将分 N 期还完。
    // - 还款计划：每期「2026年12月7日本期  814.50」+ 下一行「含利息814.50」。

    static func parseJiebei(_ lines: [String], now: Date = Date()) -> LoanScreenResult? {
        let text = lines.joined(separator: " ")

        // 借款详情
        if text.contains("借款详情") || (text.contains("借款金额") && text.contains("还款方式")) {
            guard let det = jiebeiDetail(lines, text: text) else { return nil }
            var r = LoanScreenResult()
            r.details = [det]
            r.pages = [L("借款详情")]
            return r
        }

        // 还款计划
        if text.contains("含利息") {
            let dues = jiebeiDues(lines)
            guard !dues.isEmpty else { return nil }
            var r = LoanScreenResult()
            r.dues = dues
            r.pages = [L("还款计划")]
            return r
        }

        // 借款记录 / 还款记录列表
        let dateCount = lines.filter { match($0, #"^20\d{2}年\d{1,2}月\d{1,2}日$"#) != nil }.count
        guard dateCount >= 2 else { return nil }
        let looksDraw = text.contains("结") || text.contains("使用中") || text.contains("放款失败")
        let looksRepay = text.contains("主动还") || text.contains("系统扣")
        guard looksDraw != looksRepay else { return nil }   // 都不像、或两样都像：交给别的规则

        var r = LoanScreenResult()
        let (draws, repays) = jiebeiList(lines, draw: looksDraw, now: now)
        guard !draws.isEmpty || !repays.isEmpty else { return nil }
        r.draws = draws
        r.repays = repays
        r.pages = [looksDraw ? L("借款记录") : L("还款记录")]
        return r
    }

    /// 列表页：金额、状态/方式、日期三块一组（金额和状态有时在同一行）
    private static func jiebeiList(_ lines: [String], draw: Bool, now: Date) -> ([ParsedDraw], [ParsedRepay]) {
        var draws: [ParsedDraw] = []
        var repays: [ParsedRepay] = []
        var amount: Double?
        var statusText = ""
        let today = cal.startOfDay(for: now)
        var lineNo = 0

        for raw in lines {
            lineNo += 1
            let s = raw.trimmingCharacters(in: .whitespaces)
            // 日期：配上一对就产出一条
            if let m = match(s, #"^(20\d{2})年(\d{1,2})月(\d{1,2})日$"#),
               let date = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) {
                if let a = amount {
                    if draw {
                        // 放款失败的钱没到账，不算借的
                        if !statusText.contains("失败") {
                            var d = ParsedDraw(date: date, amount: a)
                            d.status = jiebeiStatus(statusText, date: date, today: today)
                            d.order = lineNo
                            draws.append(d)
                        }
                    } else {
                        repays.append(ParsedRepay(date: date, amount: a, order: lineNo))
                    }
                }
                amount = nil; statusText = ""
                continue
            }
            // 「22,800.00  已结清＞」金额和状态被认在同一行
            if let m = match(s, #"^([\d,.]+)\s{2,}(.+)$"#), let a = money(m[1]) {
                amount = a; statusText = m[2]; continue
            }
            if let a = money(s) { amount = a; statusText = ""; continue }
            statusText = s
        }
        return (draws, repays)
    }

    /// 状态文字 → 0 还款中 / 1 已还清
    private static func jiebeiStatus(_ text: String, date: Date, today: Date) -> Int {
        if text.contains("结") || text.contains("已还清") { return 1 }
        if text.contains("使用中") || text.contains("用中") || text.contains("还款中") { return 0 }
        // 状态没认出来：老记录按已还清算（在还的明细平台一定会显示「使用中」），免得虚增在还的金额
        let days = Calendar.current.dateComponents([.day], from: date, to: today).day ?? 0
        return days > 30 ? 1 : 0
    }

    /// 借款详情页
    private static func jiebeiDetail(_ lines: [String], text: String) -> ParsedDetail? {
        func field(_ label: String) -> String? {
            for (i, raw) in lines.enumerated() {
                let s = raw.trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix(label) else { continue }
                let rest = String(s.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
                if i + 1 < lines.count { return lines[i + 1].trimmingCharacters(in: .whitespaces) }
            }
            return nil
        }
        guard let amountText = field("借款金额"), let amount = money(amountText) else { return nil }

        var det = ParsedDetail(amount: amount)
        if let m = match(text, #"分\s*(\d+)\s*期"#), let n = Int(m[1]), n > 0 { det.periodsLeft = n }
        if let m = match(text, #"(20\d{2})-(\d{1,2})-(\d{1,2})\s*至\s*(20\d{2})-(\d{1,2})-(\d{1,2})"#),
           let s = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) {
            det.startDate = s
            det.endDate = make(Int(m[4])!, Int(m[5])!, Int(m[6])!)
        }
        det.method = field("还款方式") ?? ""
        det.paidPrincipal = field("已还本金").flatMap(moneyZero) ?? -1
        det.paidInterest = field("已还利息").flatMap(moneyZero) ?? -1
        return det
    }

    /// 还款计划页：每期一行「日期[本期]  金额」，下一行「含利息X」
    private static func jiebeiDues(_ lines: [String]) -> [ParsedDue] {
        var out: [ParsedDue] = []
        for (i, raw) in lines.enumerated() {
            var s = raw.replacingOccurrences(of: "本期", with: "")
                .replacingOccurrences(of: "当期", with: "")
                .trimmingCharacters(in: .whitespaces)
            while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
            guard let m = match(s, #"^(20\d{2})年(\d{1,2})月(\d{1,2})日(?:\s+([\d,]+\.\d{2}))?$"#),
                  let date = make(Int(m[1])!, Int(m[2])!, Int(m[3])!) else { continue }
            var amount = m[4].isEmpty ? nil : money(m[4])
            var next = i + 1
            if amount == nil, next < lines.count, let a = money(lines[next]) { amount = a; next += 1 }
            guard let amt = amount else { continue }
            var interest: Double = -1
            var k = next
            while k < lines.count, k <= next + 1 {
                if let im = match(lines[k], #"含利息\s*([\d,]+(?:\.\d+)?)"#), let v = moneyZero(im[1]) { interest = v; break }
                k += 1
            }
            var d = ParsedDue(date: date, amount: amt)
            if interest >= 0 {
                d.interestPart = interest
                d.principalPart = max(0, ((amt - interest) * 100).rounded() / 100)
            }
            out.append(d)
        }
        return out
    }

    /// 推断「年份未知」的记录属于哪一年。
    ///
    /// 列表是按时间倒序的（上面新、下面旧），每页只有一个「2021年」这样的标题，
    /// 标题上面那几行（截图没拍到上一个标题）不知道年份。规则：
    /// 1. 页内：有标题的先定；标题上面/下面的行按「月日往回走就跨年」推：
    ///    往下（更早）时月日变大 = 跨回上一年；往上（更晚）时月日变小 = 进到下一年。
    /// 2. 页间：没有标题的截图，靠和相邻截图重叠的那一行（同月日、同金额）把年份接过来。
    /// 3. 实在推不出来的：用今年，并标成「年份?」让用户核对。
    static func resolveYears(_ input: [LoanScreenResult], now: Date = Date()) -> [LoanScreenResult] {
        var rs = input
        struct Ref { var draw: Int; var repay: Int; var md: Int }
        func md(_ d: Date) -> Int {
            let c = cal.dateComponents([.month, .day], from: d)
            return c.month! * 100 + c.day!
        }
        func sig(_ kind: String, _ date: Date, _ amount: Double) -> String {
            let c = cal.dateComponents([.month, .day], from: date)
            return "\(kind):\(c.month!)-\(c.day!):\(Int64((amount * 100).rounded()))"
        }
        func year(_ d: Date) -> Int { cal.component(.year, from: d) }
        func setYear(_ d: Date, _ y: Int) -> Date {
            let c = cal.dateComponents([.month, .day], from: d)
            return make(y, c.month!, c.day!) ?? d
        }

        // 每页的行，按截图里的上下顺序（借款和还款在同一张图里不会混，但排序保险）
        var pages: [[Ref]] = []
        for r in rs {
            var refs = r.draws.indices.map { Ref(draw: $0, repay: -1, md: md(r.draws[$0].date)) }
            refs += r.repays.indices.map { Ref(draw: -1, repay: $0, md: md(r.repays[$0].date)) }
            refs.sort {
                let a = $0.draw >= 0 ? r.draws[$0.draw].order : r.repays[$0.repay].order
                let b = $1.draw >= 0 ? r.draws[$1.draw].order : r.repays[$1.repay].order
                return a < b
            }
            pages.append(refs)
        }
        func isUnknown(_ p: Int, _ ref: Ref) -> Bool {
            ref.draw >= 0 ? rs[p].draws[ref.draw].unknownYear : rs[p].repays[ref.repay].unknownYear
        }
        func knownYear(_ p: Int, _ ref: Ref) -> Int? {
            if isUnknown(p, ref) { return nil }
            return ref.draw >= 0 ? year(rs[p].draws[ref.draw].date) : year(rs[p].repays[ref.repay].date)
        }
        func sigOf(_ p: Int, _ ref: Ref) -> String {
            ref.draw >= 0
                ? sig("d", rs[p].draws[ref.draw].date, rs[p].draws[ref.draw].amount)
                : sig("r", rs[p].repays[ref.repay].date, rs[p].repays[ref.repay].amount)
        }
        @discardableResult
        func assign(_ p: Int, _ ref: Ref, _ y: Int, guessed: Bool) -> Bool {
            guard isUnknown(p, ref) else { return false }
            var d: Date
            if ref.draw >= 0 { d = rs[p].draws[ref.draw].date } else { d = rs[p].repays[ref.repay].date }
            var x = setYear(d, y)
            if x > now { x = setYear(d, y - 1) }          // 不能晚于今天
            if ref.draw >= 0 {
                rs[p].draws[ref.draw].date = x
                rs[p].draws[ref.draw].unknownYear = false
                if guessed { rs[p].draws[ref.draw].yearGuessed = true; rs[p].draws[ref.draw].group = p }
            } else {
                rs[p].repays[ref.repay].date = x
                rs[p].repays[ref.repay].unknownYear = false
                if guessed { rs[p].repays[ref.repay].yearGuessed = true; rs[p].repays[ref.repay].group = p }
            }
            return true
        }

        var changed = true
        var rounds = 0
        while changed && rounds < 60 {
            changed = false
            rounds += 1

            // 页内：用自己的标题年份 + 月日顺序
            for p in rs.indices {
                let refs = pages[p]
                guard !refs.isEmpty else { continue }
                guard refs.contains(where: { knownYear(p, $0) != nil }) else { continue }
                var ys = refs.map { knownYear(p, $0) }
                // 往下（更早）
                for k in 1..<refs.count where ys[k] == nil {
                    if let prev = ys[k - 1] {
                        ys[k] = refs[k].md > refs[k - 1].md ? prev - 1 : prev
                    }
                }
                // 往上（更晚）
                if refs.count > 1 {
                    for k in stride(from: refs.count - 2, through: 0, by: -1) where ys[k] == nil {
                        if let next = ys[k + 1] {
                            ys[k] = refs[k].md < refs[k + 1].md ? next + 1 : next
                        }
                    }
                }
                for (k, ref) in refs.enumerated() {
                    if let y = ys[k], isUnknown(p, ref) {
                        if assign(p, ref, y, guessed: true) { changed = true }
                    }
                }
            }

            // 页间：同月日、同金额在别处有明确年份的，跟着走
            var pool: [String: Set<Int>] = [:]
            for p in rs.indices {
                for ref in pages[p] {
                    guard let y = knownYear(p, ref) else { continue }
                    pool[sigOf(p, ref), default: []].insert(y)
                }
            }
            for p in rs.indices {
                for ref in pages[p] where isUnknown(p, ref) {
                    if let ys = pool[sigOf(p, ref)], ys.count == 1, let y = ys.first {
                        if assign(p, ref, y, guessed: true) { changed = true }
                    }
                }
            }

            // 页间：下一屏的第一行和上一屏的最后一行是同一天（哪怕金额认错了），说明是接着翻的，年份一样
            for a in rs.indices {
                guard let ra = pages[a].last, let ya = knownYear(a, ra) else { continue }
                for b in rs.indices where b != a {
                    guard let rb = pages[b].first, isUnknown(b, rb), rb.md == ra.md else { continue }
                    if assign(b, rb, ya, guessed: true) { changed = true }
                }
            }
            for a in rs.indices {
                guard let ra = pages[a].first, let ya = knownYear(a, ra) else { continue }
                for b in rs.indices where b != a {
                    guard let rb = pages[b].last, isUnknown(b, rb), rb.md == ra.md else { continue }
                    if assign(b, rb, ya, guessed: true) { changed = true }
                }
            }

            // 一整屏都没有年份标题的：按截图顺序挨着的那一屏（最新那一行）来推
            // 月日比它大 = 还是同年；比它小 = 已经跨到了下一年
            for p in rs.indices where !pages[p].isEmpty
                && !pages[p].contains(where: { knownYear(p, $0) != nil }) {
                var ref: (Int, Int)? = nil        // (那一屏, 它最新已知那一行的年份)
                for q in stride(from: p - 1, through: 0, by: -1) {
                    if let k = pages[q].firstIndex(where: { knownYear(q, $0) != nil }), let y = knownYear(q, pages[q][k]) {
                        ref = (q, y); break
                    }
                }
                if ref == nil {
                    for q in (p + 1)..<rs.count {
                        if let k = pages[q].firstIndex(where: { knownYear(q, $0) != nil }), let y = knownYear(q, pages[q][k]) {
                            ref = (q, y); break
                        }
                    }
                }
                guard let (q, yq) = ref, let kq = pages[q].firstIndex(where: { knownYear(q, $0) != nil }) else { continue }
                let y = pages[p][0].md < pages[q][kq].md ? yq + 1 : yq
                if assign(p, pages[p][0], y, guessed: true) { changed = true }
            }
        }


        // 还是推不出来的：用今年，标成「年份?」
        let nowYear = year(now)
        for p in rs.indices {
            for ref in pages[p] where isUnknown(p, ref) {
                assign(p, ref, nowYear, guessed: true)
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
        var planPages: [[ParsedDue]] = []      // 还款计划一页一份（借呗每笔借款各一页），同一页截两次只算一次
        var planSigs: Set<String> = []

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
                    if d.termMonths != nil { old.termMonths = d.termMonths }
                    if d.paidPeriods != nil { old.paidPeriods = d.paidPeriods }
                    if d.annualRate != nil { old.annualRate = d.annualRate }
                    if d.principalLeft != nil { old.principalLeft = d.principalLeft }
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
            if !r.dues.isEmpty {
                let sig = r.dues.map { key($0.date, $0.amount) }.joined(separator: "|")
                if planSigs.insert(sig).inserted { planPages.append(r.dues) }
            }
            for det in r.details {
                // 微粒贷「借款详情」一屏放不下，用户会分两张截：上面那张有金额和借款日、下面那张有剩下的期。
                // 后面这张没有金额（也没有借款日）就接到前一张上，期数取并集。
                if det.amount == 0, let last = out.details.last, last.amount > 0 {
                    var m = last
                    for d in det.dues where !m.dues.contains(where: { cal.isDate($0.date, inSameDayAs: d.date) }) {
                        m.dues.append(d)
                    }
                    if det.paidPeriods > 0 { m.paidPeriods = det.paidPeriods }
                    if det.periodsLeft > 0 { m.periodsLeft = det.periodsLeft }
                    if m.termMonths == 0, m.paidPeriods > 0, m.periodsLeft > 0 {
                        m.termMonths = m.paidPeriods + m.periodsLeft
                    }
                    out.details[out.details.count - 1] = m
                    continue
                }
                guard det.amount > 0 else { continue }
                // 同一笔借款截了两次（金额、期数、剩余各期金额都一样）：并成一条
                if let i = out.details.firstIndex(where: { Self.sameLoan($0, det) }) {
                    var m = out.details[i]
                    for d in det.dues where !m.dues.contains(where: { cal.isDate($0.date, inSameDayAs: d.date) }) {
                        m.dues.append(d)
                    }
                    if m.startDate == Date.distantPast { m.startDate = det.startDate }
                    if m.paidPeriods < 0 { m.paidPeriods = det.paidPeriods }
                    if m.periodsLeft < 0 { m.periodsLeft = det.periodsLeft }
                    if m.termMonths == 0 { m.termMonths = det.termMonths }
                    out.details[i] = m
                } else {
                    out.details.append(det)
                }
            }
            out.balanceTotal = r.balanceTotal ?? out.balanceTotal
            out.balancePrincipal = r.balancePrincipal ?? out.balancePrincipal
            out.interest = r.interest ?? out.interest
            out.dueDay = r.dueDay ?? out.dueDay
            for p in r.pages where !out.pages.contains(p) { out.pages.append(p) }
        }
        out.draws = drawOrder.flatMap { drawMap[$0]! }.sorted { $0.date > $1.date }
        out.repays = repOrder.flatMap { repMap[$0]! }.sorted { $0.date > $1.date }

        // 微粒贷每笔借款剩下的期数 → 也当还款计划（同一天的几笔在下面加在一起）
        for det in out.details where !det.dues.isEmpty {
            let sig = det.dues.map { key($0.date, $0.amount) }.joined(separator: "|")
            if planSigs.insert(sig).inserted { planPages.append(det.dues) }
        }

        // 还款计划：同一页里的几期是这一笔借款的，多页（多笔借款）同一天的加在一起
        for page in planPages {
            for d in page {
                let k = key(d.date, 0)
                if var old = dueMap[k] {
                    old.amount = ((old.amount + d.amount) * 100).rounded() / 100
                    old.principalPart = sumOrUnknown(old.principalPart, d.principalPart)
                    old.interestPart = sumOrUnknown(old.interestPart, d.interestPart)
                    dueMap[k] = old
                } else {
                    dueOrder.append(k)
                    dueMap[k] = d
                }
            }
        }
        out.dues = dueOrder.map { dueMap[$0]! }.sorted { $0.date < $1.date }

        // 借款详情页：把「还款方式 / 还剩几期」补到对应的那笔明细上（同一天、同金额）
        for det in out.details where det.startDate > Date.distantPast {
            guard let i = out.draws.firstIndex(where: {
                cal.isDate($0.date, inSameDayAs: det.startDate) && abs($0.amount - det.amount) < 0.01
            }) else { continue }
            applyDetail(det, to: &out.draws[i])
        }
        // 详情页没拍到借款日的（微粒贷一屏放不下，上半张被划走了）：按金额认到还没配上期数的那笔
        for det in out.details where det.startDate == Date.distantPast && det.amount > 0 {
            guard let i = out.draws.firstIndex(where: {
                abs($0.amount - det.amount) < 0.01 && $0.status != 1 && $0.termMonths == nil
            }) ?? out.draws.firstIndex(where: {
                abs($0.amount - det.amount) < 0.01 && $0.status != 1
            }) else { continue }
            applyDetail(det, to: &out.draws[i])
        }

        // 微粒贷这类：从「这笔借了多少、每期还多少、总共几期」反推利率和剩余本金
        if out.details.contains(where: { !$0.dues.isEmpty }) {
            var principalLeft = 0.0, interestNow = 0.0
            for det in out.details where det.amount > 0 && !det.dues.isEmpty {
                let paid = max(0, det.paidPeriods)
                guard det.termMonths > paid else { continue }
                let pays = det.dues.map(\.amount).filter { $0 > 0 }
                // 等额本息：每期金额基本一样（最后一期差几分钱）
                let even = !pays.isEmpty && (pays.max()! - pays.min()!) < max(0.5, pays.max()! * 0.002)
                guard even, let rate = annuityRate(principal: det.amount, payment: pays[0], periods: det.termMonths) else { continue }
                let monthlyRate = rate / 1200
                let bal = annuityBalance(principal: det.amount, monthlyRate: monthlyRate, paid: paid, payment: pays[0])
                principalLeft += bal
                interestNow += bal * monthlyRate        // 本期该付的利息
                // 记到对应的那笔明细上（点进单笔详情要显示剩余本金）
                let idx = out.draws.firstIndex(where: { d in
                    guard abs(d.amount - det.amount) < 0.01, d.status != 1 else { return false }
                    if det.startDate > Date.distantPast { return cal.isDate(d.date, inSameDayAs: det.startDate) }
                    return d.principalLeft == nil        // 没拍到借款日：按金额认到还没配上的那笔
                }) ?? out.draws.firstIndex(where: { d in
                    abs(d.amount - det.amount) < 0.01 && d.status != 1 && d.principalLeft == nil
                })
                if let i = idx {
                    out.draws[i].principalLeft = (bal * 100).rounded() / 100
                    out.draws[i].owed = ((bal + bal * monthlyRate) * 100).rounded() / 100
                }
            }
            if principalLeft > 0 {
                out.balancePrincipal = ((principalLeft * 100).rounded() / 100)
                out.interest = ((interestNow * 100).rounded() / 100)
                out.balanceTotal = (((principalLeft + interestNow) * 100).rounded() / 100)
            }
        }

        // 借呗没有"总共还欠多少"这一页：用在还的本金 + 计划里的利息自己算
        if out.balanceTotal == nil, !out.details.isEmpty || out.dues.contains(where: { $0.interestPart >= 0 }) {
            let active = out.draws.filter { $0.status != 1 }
            let principal = active.reduce(0) { $0 + $1.amount }
            let today = cal.startOfDay(for: now)
            let future = out.dues.filter { $0.date >= today }.reduce(0) { $0 + max(0, $1.interestPart) }
            if principal > 0 {
                out.balancePrincipal = ((principal * 100).rounded() / 100)
                out.balanceTotal = ((principal + future) * 100).rounded() / 100
            }
        }

        // 每月几号还：有还款计划就按最近一期，比从还款记录里猜准
        if out.dueDay == nil {
            let today = cal.startOfDay(for: now)
            if let first = out.dues.first(where: { $0.date >= today }) {
                out.dueDay = cal.component(.day, from: first.date)
            }
        }

        // 只有每笔的"应还"、没有总计时，自己加起来
        if out.balanceTotal == nil {
            let owed = out.draws.compactMap(\.owed)
            if let i = out.interest, let p = out.balancePrincipal { out.balanceTotal = p + i }
            else if !owed.isEmpty, out.draws.contains(where: { $0.method.isEmpty && $0.owed != nil }) { out.balanceTotal = owed.reduce(0, +) }
        }
        return out
    }

    /// 同一笔借款（金额一样、剩余各期金额也一样）
    private static func sameLoan(_ a: ParsedDetail, _ b: ParsedDetail) -> Bool {
        guard abs(a.amount - b.amount) < 0.01 else { return false }
        if a.startDate > Date.distantPast, b.startDate > Date.distantPast,
           !cal.isDate(a.startDate, inSameDayAs: b.startDate) { return false }
        let pa = a.dues.map(\.amount).filter { $0 > 0 }.sorted()
        let pb = b.dues.map(\.amount).filter { $0 > 0 }.sorted()
        if pa.isEmpty || pb.isEmpty { return a.paidPeriods == b.paidPeriods && a.termMonths == b.termMonths
            && a.termMonths > 0 }
        // 一张截了前几期、另一张截了后几期：金额的众数一样就算同一笔
        let ma = pa[pa.count / 2], mb = pb[pb.count / 2]
        return abs(ma - mb) < 0.005
    }

    /// 借款详情页的信息补到明细上
    private static func applyDetail(_ det: ParsedDetail, to d: inout ParsedDraw) {
        if !det.method.isEmpty { d.method = det.method }
        if det.periodsLeft > 0 { d.periodsLeft = det.periodsLeft }
        if det.paidPeriods > 0 { d.paidPeriods = det.paidPeriods }
        if det.termMonths > 0 { d.termMonths = det.termMonths }
        // 每期金额基本一样 → 等额本息，顺带反推年利率
        let pays = det.dues.map(\.amount).filter { $0 > 0 }
        if !pays.isEmpty, (pays.max()! - pays.min()!) < max(0.5, pays.max()! * 0.002),
           det.amount > 0, det.termMonths > 1,
           let r = annuityRate(principal: det.amount, payment: pays[0], periods: det.termMonths) {
            if d.method.isEmpty { d.method = L("等额本息") }
            if d.annualRate == nil { d.annualRate = r }
        }
        if det.startDate > Date.distantPast { d.date = det.startDate }
        if d.status == nil { d.status = 0 }
    }

    /// 由「本金 / 每期还款 / 期数」反推等额本息的年利率（%）。二分法，算不出来返回 nil
    static func annuityRate(principal: Double, payment: Double, periods: Int) -> Double? {
        guard principal > 0, payment > 0, periods > 1 else { return nil }
        // 每期还款 × 期数 比本金还少：不是等额本息（或者数据不对）
        guard payment * Double(periods) > principal else { return nil }
        func f(_ r: Double) -> Double {
            if r < 1e-9 { return principal / Double(periods) - payment }
            let g = pow(1 + r, Double(periods))
            return principal * r * g / (g - 1) - payment
        }
        var lo = 1e-9, hi = 0.1          // 月利率 0 ~ 10%
        guard f(lo) * f(hi) < 0 else { return nil }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if f(lo) * f(mid) <= 0 { hi = mid } else { lo = mid }
        }
        let monthly = (lo + hi) / 2
        let annual = monthly * 12 * 100
        return (annual * 10000).rounded() / 10000
    }

    /// 等额本息还了 paid 期之后还剩多少本金
    static func annuityBalance(principal: Double, monthlyRate r: Double, paid: Int, payment: Double) -> Double {
        guard principal > 0 else { return 0 }
        if paid <= 0 { return principal }
        if r < 1e-9 { return max(0, principal - payment * Double(paid)) }
        let g = pow(1 + r, Double(paid))
        return max(0, principal * g - payment * (g - 1) / r)
    }

    /// 本金/利息拆分相加：有一边不知道（-1）就还是不知道
    private static func sumOrUnknown(_ a: Double, _ b: Double) -> Double {
        (a < 0 || b < 0) ? -1 : ((a + b) * 100).rounded() / 100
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

    /// 金额行 → 数字（借呗列表里的金额单独一行，或「22,800.00  已结清」的前半截）
    static func money(_ s: String) -> Double? {
        guard let v = moneyZero(s), v > 0 else { return nil }
        return v
    }

    /// 同上，但允许 0（「已还本金 0.00」这类）
    static func moneyZero(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !t.isEmpty else { return nil }
        // OCR 偶尔把千分位逗号认成点：18.400.00 → 18400.00
        if let m = match(t, #"^(\d+)\.(\d{3})\.(\d{2})$"#) { t = m[1] + m[2] + "." + m[3] }
        guard let v = Double(t), v >= 0 else { return nil }
        return v
    }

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
