import Foundation

/// 从截图里解析出的一笔兑换（Revolut 日元 → 人民币）。
struct ParsedExchange: Identifiable, Equatable {
    var id = UUID()
    var date: Date?            // 截图里没有年份，按"最近一次出现该月日"推算
    var hasTime = false
    var cny: Double?           // 对方收到的人民币
    var jpy: Double?           // 实际扣掉的日元（合计，含手续费）
    var quotedRate: Double?    // 截图上写的汇率 1 CNY = x JPY
    var feeJPY: Double = 0
    var kind: Kind

    enum Kind: String { case detail = "详情页", list = "列表" }

    var isComplete: Bool { date != nil && (cny ?? 0) > 0 && (jpy ?? 0) > 0 }
    /// 实际汇率：每 1 元人民币花了多少日元
    var effectiveRate: Double? {
        guard let c = cny, let j = jpy, c > 0 else { return nil }
        return j / c
    }
}

/// Revolut 截图解析。支持日文（已用真实截图验证）、中文、英文界面的关键字。
enum RevolutParser {

    // MARK: - 入口

    static func parse(lines: [String], now: Date = Date()) -> [ParsedExchange] {
        let norm = lines.map(normalize)
        if isDetail(norm) {
            return parseDetail(norm, now: now).map { [$0] } ?? []
        }
        return parseList(norm, now: now)
    }

    /// 多张截图的结果合并：同一笔（人民币和日元都相同）只保留信息最全的那条。
    static func merge(_ items: [ParsedExchange]) -> [ParsedExchange] {
        var result: [ParsedExchange] = []
        for item in items {
            if let i = result.firstIndex(where: { sameTransfer($0, item) }) {
                result[i] = combine(result[i], item)
            } else {
                result.append(item)
            }
        }
        return result.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    static func sameTransfer(_ a: ParsedExchange, _ b: ParsedExchange) -> Bool {
        guard let ac = a.cny, let bc = b.cny, let aj = a.jpy, let bj = b.jpy else { return false }
        guard abs(ac - bc) < 0.01, abs(aj - bj) < 0.5 else { return false }
        if let ad = a.date, let bd = b.date {
            return Calendar.current.isDate(ad, inSameDayAs: bd)
        }
        return true
    }

    private static func combine(_ a: ParsedExchange, _ b: ParsedExchange) -> ParsedExchange {
        var r = a.kind == .detail ? a : b
        let o = a.kind == .detail ? b : a
        if r.date == nil || (!r.hasTime && o.hasTime) { r.date = o.date ?? r.date; r.hasTime = o.hasTime || r.hasTime }
        r.quotedRate = r.quotedRate ?? o.quotedRate
        r.cny = r.cny ?? o.cny
        r.jpy = r.jpy ?? o.jpy
        return r
    }

    // MARK: - 关键字

    private static let detailMarkers = ["両替レート", "受取額", "両替済み金額", "汇率", "收款人收到", "Exchange rate", "Recipient gets"]
    private static let cnyLabels = ["受取人の受取額", "受取額", "收款人收到", "对方收到", "Recipient gets", "Recipient receives"]
    private static let rateLabels = ["両替レート", "汇率", "兑换汇率", "Exchange rate", "Rate"]
    private static let convertedLabels = ["両替済み金額", "兑换金额", "已兑换金额", "Amount converted", "Converted amount", "You exchanged"]
    private static let feeLabels = ["手数料", "手续费", "Fee", "Fees"]
    private static let totalLabels = ["合計", "合计", "总计", "Total"]

    // MARK: - 详情页

    private static func isDetail(_ lines: [String]) -> Bool {
        detailMarkers.contains { m in lines.contains { $0.contains(m) } }
    }

    static func parseDetail(_ lines: [String], now: Date) -> ParsedExchange? {
        var p = ParsedExchange(kind: .detail)
        p.cny = amount(afterAnyOf: cnyLabels, in: lines)
        if let rateLine = lines.first(where: { l in rateLabels.contains { l.hasPrefix($0) || l.contains($0 + " ") } }) {
            p.quotedRate = quotedRate(in: rateLine)
        }
        let converted = amount(afterAnyOf: convertedLabels, in: lines)
        let total = amount(afterAnyOf: totalLabels, in: lines)
        if let feeLine = lines.first(where: { l in feeLabels.contains { l.hasPrefix($0) } }) {
            if feeLine.contains("なし") || feeLine.contains("免") || feeLine.lowercased().contains("no fee") || feeLine.lowercased().contains("free") {
                p.feeJPY = 0
            } else {
                p.feeJPY = amounts(in: dropLabel(feeLine, feeLabels)).last ?? 0
            }
        }
        p.jpy = total ?? converted.map { $0 + p.feeJPY }

        // 日期：优先"完了済み/已完成"那一行附近，否则取最后出现的日期
        let dated = lines.enumerated().compactMap { i, l -> (Int, Date, Bool)? in
            guard let (d, t) = monthDay(in: l, now: now) else { return nil }
            return (i, d, t)
        }
        if let doneIdx = lines.firstIndex(where: { $0.contains("完了") || $0.contains("已完成") || $0.contains("Completed") }),
           let hit = dated.first(where: { $0.0 >= doneIdx }) {
            p.date = hit.1; p.hasTime = hit.2
        } else if let last = dated.last {
            p.date = last.1; p.hasTime = last.2
        }

        // 只有汇率+一边金额时补算另一边
        if p.cny == nil, let j = converted, let r = p.quotedRate, r > 0 { p.cny = (j / r * 100).rounded() / 100 }
        if p.jpy == nil, let c = p.cny, let r = p.quotedRate { p.jpy = (c * r).rounded() + p.feeJPY }
        guard p.cny != nil || p.jpy != nil else { return nil }
        return p
    }

    // MARK: - 聊天列表页

    /// 列表结构：日期标题「11月20日」→ 送金額 → ¥5,000 → JPYのアカウントから¥120,600を提供 → 9:17
    static func parseList(_ lines: [String], now: Date) -> [ParsedExchange] {
        var results: [ParsedExchange] = []
        var currentDay: Date?
        var lastBigAmount: Double?
        var lastBigAmountLine = -10

        for (i, line) in lines.enumerated() {
            // 单独一行的日期标题
            if let (d, hasTime) = monthDay(in: line, now: now), !hasTime, line.count <= 12 {
                currentDay = d
                lastBigAmount = nil
                continue
            }
            // 单独一行的人民币金额（大字号）
            if let only = soleAmount(line) {
                lastBigAmount = only
                lastBigAmountLine = i
                continue
            }
            // 「アカウントから¥xxxを提供」/「从 JPY 账户支付 ¥xxx」/「from your JPY account」
            if let jpy = sourceAmount(in: line) {
                var p = ParsedExchange(kind: .list)
                p.jpy = jpy
                if let c = lastBigAmount, i - lastBigAmountLine <= 3 { p.cny = c }
                p.date = currentDay
                // 往下找时间「9:17」
                for j in (i + 1)..<min(i + 4, lines.count) {
                    if let (h, m) = timeOnly(lines[j]), let day = currentDay {
                        p.date = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: day)
                        p.hasTime = true
                        break
                    }
                }
                results.append(p)
                lastBigAmount = nil
            }
        }
        return results
    }

    // MARK: - 小工具

    /// 统一全角符号、把 OCR 常见的错认（Y→¥）修正
    static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "￥", with: "¥")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "＝", with: "=")
        // 「Y5,000」→「¥5,000」
        t = t.replacingOccurrences(of: #"(?<![A-Za-z])Y(?=\s?\d)"#, with: "¥", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    static let numberPattern = #"¥\s?([0-9][0-9,]*(?:\.[0-9]+)?)"#

    static func amounts(in s: String) -> [Double] {
        matches(numberPattern, in: s).compactMap { Double($0.replacingOccurrences(of: ",", with: "")) }
    }

    private static func dropLabel(_ line: String, _ labels: [String]) -> String {
        for l in labels.sorted(by: { $0.count > $1.count }) where line.contains(l) {
            if let r = line.range(of: l) { return String(line[r.upperBound...]) }
        }
        return line
    }

    private static func amount(afterAnyOf labels: [String], in lines: [String]) -> Double? {
        for (i, line) in lines.enumerated() {
            guard labels.contains(where: { line.hasPrefix($0) }) else { continue }
            if let v = amounts(in: dropLabel(line, labels)).last { return v }
            // 值有时被识别到下一行
            if i + 1 < lines.count, let v = soleAmount(lines[i + 1]) { return v }
        }
        return nil
    }

    /// 「¥1 = ¥24.1200」→ 24.1200
    static func quotedRate(in s: String) -> Double? {
        matches(#"1\s*=\s*¥?\s*([0-9]+(?:\.[0-9]+)?)"#, in: s).first.flatMap(Double.init)
    }

    /// 整行只有一个金额，如「¥5,000」
    static func soleAmount(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: " ", with: "")
        guard let m = matches(#"^¥([0-9][0-9,]*(?:\.[0-9]+)?)$"#, in: t).first else { return nil }
        return Double(m.replacingOccurrences(of: ",", with: ""))
    }

    static func sourceAmount(in s: String) -> Double? {
        let patterns = [
            #"アカウントから\s?¥\s?([0-9][0-9,]*)"#,
            #"账户.{0,4}?¥\s?([0-9][0-9,]*)"#,
            #"¥\s?([0-9][0-9,]*(?:\.[0-9]+)?)\s+from"#,
        ]
        for p in patterns {
            if let m = matches(p, in: s).first { return Double(m.replacingOccurrences(of: ",", with: "")) }
        }
        return nil
    }

    static func timeOnly(_ s: String) -> (Int, Int)? {
        let parts = matches(#"^(\d{1,2}):(\d{2})$"#, in: s, groups: 2)
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), h < 24, m < 60 else { return nil }
        return (h, m)
    }

    /// 「11月20日 9:17」或「11月20日」。截图没有年份：取不晚于今天的最近一次。
    static func monthDay(in s: String, now: Date) -> (Date, Bool)? {
        let g = matches(#"(\d{1,2})\s?月\s?(\d{1,2})\s?日(?:\s*(\d{1,2}):(\d{2}))?"#, in: s, groups: 4)
        guard g.count == 4, let mo = Int(g[0]), let d = Int(g[1]), (1...12).contains(mo), (1...31).contains(d) else { return nil }
        let cal = Calendar.current
        var comps = DateComponents()
        comps.year = cal.component(.year, from: now)
        comps.month = mo; comps.day = d
        let hasTime = !g[2].isEmpty
        comps.hour = Int(g[2]) ?? 12
        comps.minute = Int(g[3]) ?? 0
        guard var date = cal.date(from: comps) else { return nil }
        if date > now.addingTimeInterval(86400) { date = cal.date(byAdding: .year, value: -1, to: date) ?? date }
        return (date, hasTime)
    }

    /// 返回第一个匹配的捕获组；groups>1 时返回所有捕获组（未匹配的为空字符串）
    private static func matches(_ pattern: String, in s: String, groups: Int = 1) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        if groups == 1 {
            return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap {
                $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? ns.substring(with: $0.range(at: 1)) : nil
            }
        }
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return [] }
        return (1...groups).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}
