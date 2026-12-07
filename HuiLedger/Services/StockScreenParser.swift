import Foundation
import CoreGraphics

/// 从券商 App / 网页截图里认出持仓和配当金。全部在本机识别，截图不上传。
///
/// 支持的几种页面：
/// 1. 电脑版「保有商品詳細（すべて）」：種別・銘柄・口座・保有数量・平均取得価額・現在値（前日比）・時価評価額（評価損益）
/// 2. 手机版国内株列表：銘柄/コード・保有数量（執行中）・平均取得価額（円）・現在値（円）
/// 3. 手机版外貨列表：銘柄/ティッカー・保有数量・平均取得価額（ドル）・現在値（ドル），顶部有 «+291.12 ドル（+50,165円）»
/// 4. 配当・優待页：予想配当情報 / 確定配当情報 两张表
enum StockScreenParser {

    // MARK: - 结果类型

    struct Row {
        var code: String = ""
        var name: String = ""
        var market: String = "JP"          // JP / US / FUND
        var account: String = ""
        var shares: Double = 0
        var avgCost: Double = 0
        var currency: String = "JPY"
        var price: Double = 0
        var prevPrice: Double = -1         // 前日收盘价（原币），-1 = 不知道
        var dayChangeNative: Double = 0    // 前日比（原币）
        var valueJPY: Double = 0           // 券商给的时价评价额（円），0 = 没给
        var pnlJPY: Double = 0             // 券商给的评价损益（円）
        var dayChangeJPY: Double = 0       // 券商给的前日比（円）

        var id: String { code.isEmpty ? name : code }
        /// 投资信托按「每 1 万口」报价，数量和价格都要除以 10000
        var shareScale: Double { market == "FUND" ? 0.0001 : 1 }
        /// 券商没给市值时自己按汇率算
        func value(fx: Double) -> Double { valueJPY > 0 ? valueJPY : price * shares * shareScale * (currency == "USD" ? fx : 1) }
        func cost(fx: Double) -> Double { avgCost * shares * shareScale * (currency == "USD" ? fx : 1) }
        func profit(fx: Double) -> Double { valueJPY > 0 ? pnlJPY : value(fx: fx) - cost(fx: fx) }
        func dayChange(fx: Double) -> Double {
            if dayChangeJPY != 0 { return dayChangeJPY }
            if prevPrice > 0 { return (price - prevPrice) * shares * shareScale * (currency == "USD" ? fx : 1) }
            return dayChangeNative * shares * shareScale * (currency == "USD" ? fx : 1)
        }
    }

    struct DividendRow {
        var recordDate: Date = Date()      // 権利確定日
        var perShare: Double = 0           // 一株あたり
        var payDate: Date = Date.distantPast
        var confirmed: Bool = false        // true = 確定配当，false = 予想配当
    }

    struct Result {
        var rows: [Row] = []
        var dividends: [DividendRow] = []
        var date: Date?                    // 截图上的「株価更新 12/05 21:45」
        var fxRate: Double?                // 美股换算用的汇率（从「(+50,165円)」学到的）
        var headerPnl: Double?             // 页面顶部显示的合计评价损益
        var dividendPrice: Double?         // 配当页顶部的现在值（用来判断是哪个股票）
        var dividendMinimumJPY: Double?    // 配当页的「最低売買代金」（≈现在值 × 100）
        var isDividendPage: Bool { !dividends.isEmpty }
        var isEmpty: Bool { rows.isEmpty && dividends.isEmpty }
    }

    // MARK: - 入口

    static func parse(_ raw: [OCRService.Item], imageSize: CGSize) -> Result {
        var r = Result()
        guard !raw.isEmpty else { return r }
        let items = explode(raw)
        r.date = parseDate(items)
        r.fxRate = parseFX(items)
        r.headerPnl = parseHeaderPnl(items)

        let div = parseDividends(items, size: imageSize)
        r.dividends = div.rows
        r.dividendPrice = div.price
        r.dividendMinimumJPY = div.minimum

        r.rows = parseHoldings(items, size: imageSize)
        // 汇率：截图顶上没写就用美股那几行反推（时价评价额 ÷ (现价 × 股数)）
        if r.fxRate == nil || !(80...250).contains(r.fxRate ?? 0) {
            let rates = r.rows.filter { $0.currency == "USD" && $0.valueJPY > 0 && $0.price > 0 && $0.shares > 0 }
                .map { $0.valueJPY / ($0.price * $0.shares) }
                .filter { (80...250).contains($0) }
            if !rates.isEmpty { r.fxRate = rates.reduce(0, +) / Double(rates.count) }
        }
        // 页面顶部那个合计损益：和逐只加起来差不多才认（有时会认到表头那一格）
        if let h = r.headerPnl, !r.rows.isEmpty {
            let sum = r.rows.reduce(0) { $0 + $1.profit(fx: r.fxRate ?? 160) }
            if abs(h - sum) > max(1000, abs(sum) * 0.1) { r.headerPnl = nil }
        }
        return r
    }

    /// 「8267 イオン」这种被认成一整段的，拆成代码 + 名字两段（按字数估位置）
    static func explode(_ items: [OCRService.Item]) -> [OCRService.Item] {
        var out: [OCRService.Item] = []
        for it in items {
            let t = it.text
            let tokens = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if tokens.count >= 2, isCode(tokens[0]),
               tokens.dropFirst().joined().count >= 1 {
                let per = it.w / CGFloat(max(t.count, 1))
                var cursor = it.x
                for tok in tokens {
                    let w = per * CGFloat(tok.count)
                    out.append(OCRService.Item(text: tok, x: cursor, y: it.y, w: w, h: it.h))
                    cursor += w + per
                }
            } else {
                out.append(it)
            }
        }
        return out
    }

    // MARK: - 数字

    /// 「1,977.50円」「+23,850 円」「104.7537 USD」「-0.0100 ドル」→ (数值, 币种)
    static func number(_ text: String) -> (value: Double, currency: String)? {
        let t = text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "．", with: ".")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
        // 名字里带数字的（「ニッセイNASDAQ100インデックス」）不是金额：残留别的字就放弃
        let allowedUnit: Set<Character> = ["円", "ド", "ル", "株", "口", "ロ", "万", "千", "億", "%", "‰",
                                          "¥", "￥", "（", "）", "(", ")", "(", ")", "・", "美"]
        for ch in t {
            if ch.isNumber || ch == "," || ch == "." || ch == "-" || ch == "+" || ch == " " || ch == "\u{3000}" { continue }
            if allowedUnit.contains(ch) { continue }
            if "USDEUR".contains(Character(ch.uppercased())) { continue }
            return nil
        }
        var s = ""
        for ch in t where ch.isNumber || ch == "," || ch == "." || ch == "-" || ch == "+" { s.append(ch) }
        guard !s.isEmpty else { return nil }
        let negative = s.hasPrefix("-")
        s = s.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "-", with: "")
        // OCR 有时把千位逗号认成小数点：「1.977.50」→「1,977.50」
        if s.filter({ $0 == "." }).count > 1 {
            var parts = s.split(separator: ".").map(String.init)
            if parts.count > 1, let last = parts.last, last.count <= 2 {
                parts.removeLast()
                s = parts.joined(separator: ",") + "." + last
            }
        }
        let cleaned = s.replacingOccurrences(of: ",", with: "")
        guard var v = Double(cleaned) else { return nil }
        if negative { v = -v }
        let upper = t.uppercased()
        let currency = (upper.contains("USD") || t.contains("ドル")) ? "USD" : "JPY"
        return (v, currency)
    }

    /// 「100株」「22口」→ 数量
    static func shareCount(_ text: String) -> Double? {
        // OCR 常把「口」认成「ロ」
        guard text.contains("株") || text.contains("口") || text.contains("ロ"), !text.contains("保有数量") else { return nil }
        return number(text)?.value
    }

    static func isCode(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespaces)
        if s.count == 4, s.allSatisfy(\.isNumber) { return true }                       // 3382
        if (2...5).contains(s.count), s.allSatisfy({ $0.isUppercase && $0.isLetter }) { return true } // WEC / PG
        return false
    }

    /// 「投資信託」那格（OCR 常把「信」认成别的字，所以只看「投資」/「投信」）
    static func isFundType(_ t: String) -> Bool { t.contains("投資") || t == "投信" }

    /// 種別那一格的「国内株式 / 米国株式 / 外国株式 / 投資信託」——电脑版明细表每行开头都有这一格，
    /// 用它当一行的定位点最稳（比拿「N株」当锚点准，投资信托那一行有 2～3 行文字）。
    /// 注意：基金名字里也有「外国株式」（ニッセイ 外国株式インデックス…），所以必须是**短**标签才算，
    /// 否则名字会被当成種別，凭空多出一行「美股」。
    static func isTypeLabel(_ t: String) -> Bool {
        let s = t.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
        guard s.count <= 6 else { return false }
        return s.contains("国内株式") || s.contains("米国株式") || s.contains("外国株式")
            || s.contains("株式") || isFundType(s)
    }

    static func hasSign(_ t: String) -> Bool {
        t.contains("+") || t.contains("-") || t.contains("−") || t.contains("－")
    }

    // MARK: - 日期

    /// 「株価更新 12/05 21:45」→ 今年 12 月 5 日（比今天晚 10 天以上就当成去年）
    static func parseDate(_ items: [OCRService.Item]) -> Date? {
        // 先找带时间的（「12/05 21:45」）
        for it in items where it.text.contains(":") {
            if let d = matchMDY(it.text) ?? matchMD(it.text) { return fixYear(d) }
        }
        // 再找「更新」旁边的日期
        for it in items where it.text.contains("更新") || it.text.contains("現在") || it.text.contains("现在") {
            if let d = matchMDY(it.text) { return fixYear(d) }
        }
        // 只有「2026/08/31」这种多半是配当表里的日期，不能当截图日期；返回 nil 由界面用今天
        return nil
    }

    static func matchMDY(_ t: String) -> Date? {
        guard let re = try? NSRegularExpression(pattern: "(20\\d{2})/(\\d{1,2})/(\\d{1,2})") else { return nil }
        let ns = t as NSString
        guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var c = DateComponents()
        c.year = Int(ns.substring(with: m.range(at: 1)))
        c.month = Int(ns.substring(with: m.range(at: 2)))
        c.day = Int(ns.substring(with: m.range(at: 3)))
        return Calendar.current.date(from: c)
    }

    static func matchMD(_ t: String) -> Date? {
        guard let re = try? NSRegularExpression(pattern: "(?<![\\d/])(\\d{1,2})/(\\d{1,2})(?![\\d/])") else { return nil }
        let ns = t as NSString
        guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let mo = Int(ns.substring(with: m.range(at: 1))) ?? 0
        let dy = Int(ns.substring(with: m.range(at: 2))) ?? 0
        guard (1...12).contains(mo), (1...31).contains(dy) else { return nil }
        var c = DateComponents()
        c.month = mo; c.day = dy; c.year = Calendar.current.component(.year, from: Date())
        return Calendar.current.date(from: c)
    }

    /// 截图上只有月日：如果算出来比「今天 + 10 天」还晚，说明是去年的
    static func fixYear(_ d: Date) -> Date {
        let cal = Calendar.current
        if let limit = cal.date(byAdding: .day, value: 10, to: cal.startOfDay(for: Date())), d > limit,
           let prev = cal.date(byAdding: .year, value: -1, to: d) {
            return prev
        }
        return d
    }

    /// 美股手机页顶部「評価損益 +291.12 ドル（+50,165円）」：那两个数不是同一个东西（日元那边还含汇率变动），不能用
    static func parseFX(_ items: [OCRService.Item]) -> Double? {
        // 「評価損益」附近那一区的数字一律不当汇率用
        let pnlYs = items.filter { $0.text.contains("損益") }.map { $0.midY }
        func inPnlZone(_ its: [OCRService.Item]) -> Bool {
            guard !pnlYs.isEmpty else { return false }
            return pnlYs.contains { y in its.allSatisfy { abs($0.midY - y) < 90 } }
        }
        for it in items where it.text.contains("円") && (it.text.contains("ドル") || it.text.uppercased().contains("USD")) && !it.text.contains("損益") {
            if inPnlZone([it]) { continue }
            if let usd = number(it.text)?.value, usd != 0, let jpy = JPYNumber(it.text), jpy != 0 {
                let rate = abs(jpy / usd)
                if (80...250).contains(rate) { return rate }
            }
        }
        let sorted = items.sorted { $0.midY < $1.midY }
        for (i, it) in sorted.enumerated() where (it.text.uppercased().contains("USD") || it.text.contains("ドル")) && !it.text.contains("損益") {
            guard let usd = number(it.text)?.value, usd != 0 else { continue }
            if let next = sorted.dropFirst(i + 1).prefix(3).first(where: { $0.text.contains("円") && !$0.text.contains("損益") }),
               !inPnlZone([it, next]),
               let jpy = JPYNumber(next.text), jpy != 0 {
                let rate = abs(jpy / usd)
                if (80...250).contains(rate) { return rate }
            }
        }
        return nil
    }

    /// 取文字里带「円」的那个数字
    static func JPYNumber(_ t: String) -> Double? {
        guard let re = try? NSRegularExpression(pattern: "[+-]?[\\d,]+\\.?\\d*\\s*円") else { return nil }
        let ns = t as NSString
        guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return number(ns.substring(with: m.range))?.value
    }

    /// 页面顶部的合计评价损益（「+7,123」在「評価損益」右边）
    static func parseHeaderPnl(_ items: [OCRService.Item]) -> Double? {
        guard let base = items.first(where: { $0.text.contains("損益") }) else { return nil }
        let cands = items.filter {
            abs($0.midY - base.midY) < base.h * 3 && $0.x > base.maxX - 20 && number($0.text) != nil
        }.sorted { $0.x < $1.x }
        guard let c = cands.first, let n = number(c.text), n.currency == "JPY" else { return nil }
        // 「（執行中）」这类小字不算
        if c.text.contains("執行") { return nil }
        return n.value
    }

    // MARK: - 持仓

    static func parseHoldings(_ items: [OCRService.Item], size: CGSize) -> [Row] {
        guard size.height > 0 else { return [] }
        let numericX = size.width * 0.36

        var out: [Row] = []
        // ①-0 电脑版明细表：每行开头都有「国内株式 / 米国株式 / 投資信託」，用它分行最准
        let typeLabels = items.filter { isTypeLabel($0.text) && $0.x < size.width * 0.12 }
        if typeLabels.count >= 2 {
            var rows: [Row] = []
            for label in typeLabels.sorted(by: { $0.midY < $1.midY }) {
                let band = items.filter { abs($0.midY - label.midY) <= label.h * 1.15 }
                // 这一行里的「N株 / N口」= 持有数量
                let shareItem = band.first { shareCount($0.text) != nil && $0.x > size.width * 0.4 }
                let n = shareItem.flatMap { shareCount($0.text) } ?? 0
                let isFundRow = isFundType(label.text)
                if let row = rowFromBand(band, anchor: label, shares: n,
                                         fundAnchor: isFundRow && n == 0,
                                         size: size, typeAnchored: true) {
                    rows.append(row)
                }
            }
            if !rows.isEmpty { return mergeSameNumbers(dedupe(rows)) }
        }

        // ① 有「N株 / N口」的（电脑版明细表）：以它作锚点，按位置顺序取数字
        var anchors = items.compactMap { it -> (OCRService.Item, Double, Bool)? in
            guard let n = shareCount(it.text) else { return nil }
            return (it, n, false)
        }
        // ② 投资信托的「口」经常被 OCR 吃掉、种类那格也常和名字粘在一起：用「投資」那一格当锚点
        let fundLabels = items.filter { isFundType($0.text) }
        for f in fundLabels {
            let near = anchors.contains { abs($0.0.midY - f.midY) < f.h * 1.5 }
            if !near { anchors.append((f, 0, true)) }
        }
        if !anchors.isEmpty {
            var fundRows: [Row] = []
            for (a, n, isFund) in anchors {
                let band = items.filter { $0.midY >= a.midY - a.h * 1.8 && $0.midY <= a.midY + a.h * 1.8 }
                if let row = rowFromBand(band, anchor: a, shares: n, fundAnchor: isFund, size: size) {
                    if isFund { fundRows.append(row) } else { out.append(row) }
                }
            }
            out = dedupe(out)
            // 投资信托：和已经有的一行（数量+成本一样）重合就不要重复
            for f in fundRows where !out.contains(where: { abs($0.shares - f.shares) < 0.01 && abs($0.avgCost - f.avgCost) < 0.01 }) {
                out.append(f)
            }
            if !out.isEmpty { return dedupe(out) }
        }

        // ③ 手机版：数字那一列每只股票占两条线（数量+平均单价，执行中 0 + 现在值）
        let left = items.filter { $0.x < numericX }
        let numeric = items.filter { $0.x >= numericX && number($0.text) != nil }
        let isForeign = items.contains { $0.text.contains("外貨") }
        var lines: [[OCRService.Item]] = []
        for it in numeric.sorted(by: { $0.midY < $1.midY }) {
            if let last = lines.last, let ref = last.first, abs(ref.midY - it.midY) < ref.h * 0.8 {
                lines[lines.count - 1].append(it)
            } else {
                lines.append([it])
            }
        }
        for (i, line) in lines.enumerated() {
            let sortedLine = line.sorted { $0.x < $1.x }
            let vals = sortedLine.compactMap { number($0.text)?.value }
            guard vals.count >= 2, vals[0] > 0 else { continue }
            // 这一条是「数量 + 平均取得价」，下一条开头是 0（执行中）+ 现在值
            var price = vals.last ?? 0
            var priceLineY = sortedLine[0].midY
            if i + 1 < lines.count, let nx = lines[i + 1].first, (number(nx.text)?.value ?? 1) == 0 {
                let nl = lines[i + 1].sorted { $0.x < $1.x }
                price = nl.compactMap { number($0.text)?.value }.last ?? price
                priceLineY = nx.midY
            }
            // 代码在第二行（銘柄 在上、ティッカー 在下）；优先认 4 位数字的日本代码
            let near = left.filter { isCode($0.text) && abs($0.midY - priceLineY) < sortedLine[0].h * 2.5 }
            let codeItem = near.min { a, b in
                let aNum = a.text.allSatisfy(\.isNumber), bNum = b.text.allSatisfy(\.isNumber)
                if aNum != bNum { return aNum }
                return abs(a.midY - priceLineY) < abs(b.midY - priceLineY)
            }
            var row = Row()
            row.code = codeItem?.text.trimmingCharacters(in: .whitespaces) ?? ""
            // 名字：代码上方那一格（銘柄 在上、ティッカー 在下）
            if let c = codeItem {
                let above = left.filter { $0.midY < c.midY - 2 && $0.midY > c.midY - c.h * 3.5 && $0.x < numericX * 0.75 && number($0.text) == nil }
                    .max { $0.midY < $1.midY }
                row.name = above?.text.trimmingCharacters(in: .whitespaces) ?? row.code
            }
            if row.name.isEmpty { row.name = row.code }
            guard !row.code.isEmpty || !row.name.isEmpty else { continue }
            let isUS = isForeign || (row.code.count <= 5 && !row.code.allSatisfy(\.isNumber))
            row.market = isUS ? "US" : "JP"
            row.currency = isUS ? "USD" : "JPY"
            row.shares = vals[0]
            row.avgCost = vals[1]
            row.price = price
            out.append(row)
        }
        return dedupe(out)
    }

    /// 名字：同一行里、代码右边最近的一段文字
    static func nearestName(_ code: OCRService.Item, in items: [OCRService.Item]) -> String? {
        let right = items.filter { abs($0.midY - code.midY) < code.h * 0.8 && $0.x > code.maxX - 2 && $0.x < code.x + 320 }
            .sorted { $0.x < $1.x }
        let name = right.first?.text.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? nil : name
    }

    /// 一行（含上下两条子行）→ 一只持仓
    static func rowFromBand(_ band: [OCRService.Item], anchor: OCRService.Item,
                            shares: Double, fundAnchor: Bool, size: CGSize,
                            typeAnchored: Bool = false) -> Row? {
        // 先按 x 再按 y 排：同一列上下两行（现在值 / 前日比、时价 / 损益）顺序才不会乱
        let sorted = band.sorted { abs($0.x - $1.x) < 8 ? $0.midY < $1.midY : $0.x < $1.x }
        var row = Row()
        row.shares = shares

        for it in sorted {
            let t = it.text
            // 只有 x 很小、文字很短的「種別」那一格才算市场；基金名字里的「外国株式」不算
            let isTypeCell = it.x < size.width * 0.12 && isTypeLabel(t)
            if isTypeCell, t.contains("国内株式") { row.market = "JP" }
            else if isTypeCell, t.contains("米国株式") || t.contains("外国株式") { row.market = "US" }
            else if isTypeCell, isFundType(t) { row.market = "FUND" }
            else if t.contains("NISA成長") || t.contains("NISA") { row.account = "NISA成長投資枠" }
            else if t.trimmingCharacters(in: .whitespaces) == "特定" { row.account = "特定" }
        }

        // 代码：锚点左边、像代码的那一个（用種別当锚点时，代码在「銘柄」那一格里）
        let codeLimit = typeAnchored ? size.width * 0.34 : anchor.x + 8
        for it in sorted where it.maxX <= codeLimit {
            if isCode(it.text) { row.code = it.text.trimmingCharacters(in: .whitespaces); break }
        }

        // 名字：代码右边到数量列之间的文字
        var nameParts: [OCRService.Item] = []
        let codeItem = sorted.first { isCode($0.text) && $0.maxX <= codeLimit }
        // 用種別那一格当锚点时，名字列就是「銘柄」那一段（左边的固定宽度），不能按锚点算
        let nameColLimit = size.width * 0.34
        let nameRight = typeAnchored ? (codeItem?.maxX ?? 0) : (codeItem?.maxX ?? (fundAnchor ? anchor.maxX : anchor.x - 4))
        let nameLimit = typeAnchored ? nameColLimit : (fundAnchor ? anchor.maxX + size.width * 0.40 : anchor.x - 4)
        for it in sorted {
            let t = it.text.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !isCode(t) else { continue }
            if t.contains("貸株") || t.contains("対象") || t.contains("優待") { continue }
            if isFundType(t) { continue }
            if ["国内株式", "米国株式", "外国株式", "特定", "NISA成長", "投資枠"].contains(t) { continue }
            if t.contains("NISA") { continue }
            if number(t) != nil { continue }
            if it.x >= nameRight - 8, it.x < nameLimit, it.midY >= anchor.midY - anchor.h * 2.2,
               it.midY <= anchor.midY + anchor.h * 2.2 {
                nameParts.append(it)
            }
        }
        nameParts.sort { abs($0.midY - $1.midY) < $0.h * 0.6 ? $0.x < $1.x : $0.midY < $1.midY }
        row.name = nameParts.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined()
        if fundAnchor, row.name.isEmpty { row.name = fundName(anchor.text) }
        // 投资信托：名字在左边那一格，常常折成 2～3 行（「ニッセイ 外国株式インデックスファ」+「ンドく購入・換金手数料なし＞」），
        // 所以不能只看锚点右边，要把名字列在行带里的所有行按顺序拼起来
        if row.market == "FUND" {
            let leftLimit = typeAnchored ? nameColLimit : anchor.x - 4
            let nameCol = band.filter { it in
                let t = it.text.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, it.x < leftLimit, number(t) == nil, !isCode(t) else { return false }
                if isFundType(t) { return false }
                if ["特定", "国内株式", "米国株式", "外国株式"].contains(t) { return false }
                if t.contains("NISA") || t.contains("投資枠") || t.contains("口座") { return false }
                if shareCount(t) != nil { return false }
                return t.count >= 2
            }
            .sorted { $0.midY < $1.midY }
            let joined = nameCol.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined()
            if joined.count > row.name.count { row.name = joined }
        }
        // 投资信托：名字那一格很长，找不到就整段拿过来
        if row.name.isEmpty || row.name == row.code, row.market == "FUND" {
            let cands = band.filter {
                !isFundType($0.text) && number($0.text) == nil && !isCode($0.text)
                    && $0.x < anchor.x && $0.text.count >= 4 && !$0.text.contains("NISA") && !$0.text.contains("特定")
            }
            if let best = cands.max(by: { $0.text.count < $1.text.count }) { row.name = best.text.trimmingCharacters(in: .whitespaces) }
        }
        if row.name.isEmpty { row.name = row.code }

        // 数字：锚点往右，按位置顺序
        var vals: [(v: Double, currency: String, text: String)] = []
        let numberFrom = typeAnchored ? nameColLimit : anchor.x - 8
        for it in sorted where it.x >= numberFrom || fundAnchor {
            guard let n = number(it.text) else { continue }
            if shareCount(it.text) != nil { continue }
            if it.text.contains("最低") || it.text.contains("手数料") { continue }
            vals.append((n.value, n.currency, it.text))
        }
        if fundAnchor {
            // 投资信托：第一个数字是数量（「22口」被认成「220」时也能对上后面的成本）
            guard vals.count >= 3 else { return nil }
            row.shares = vals[0].v
            row.avgCost = vals[1].v
            row.price = vals[2].v
            row.currency = "JPY"
            if vals.count >= 4, hasSign(vals[3].text) { row.dayChangeNative = vals[3].v; row.prevPrice = row.price - vals[3].v }
            if vals.count >= 5 { row.valueJPY = vals[4].v }
            if vals.count >= 6 { row.pnlJPY = vals[5].v }
            // 「22口」被 OCR 认成「220」时：两个候选里哪个算出来的成本更接近市值就用哪个
            if row.valueJPY > 0, row.shares >= 100 {
                let a = row.avgCost * row.shares * 0.0001
                let b = row.avgCost * row.shares / 10 * 0.0001
                if abs(b - row.valueJPY) < abs(a - row.valueJPY) { row.shares /= 10 }
            }
            if row.market == "JP" { row.market = "FUND" }
            return row.shares > 0 ? row : nil
        }

        guard vals.count >= 2 else { return nil }
        row.avgCost = vals[0].v
        row.currency = vals[0].currency
        if row.market == "US" { row.currency = "USD" }
        row.price = vals[1].v
        var i = 2
        if i < vals.count, hasSign(vals[i].text) || (vals[i].currency == row.currency && row.market == "JP" && abs(vals[i].v) < row.price * 0.5) {
            row.dayChangeNative = vals[i].v
            row.prevPrice = row.price - vals[i].v
            i += 1
        }
        if i < vals.count { row.valueJPY = vals[i].v; i += 1 }
        if i < vals.count { row.pnlJPY = vals[i].v }
        guard row.avgCost > 0 || row.price > 0 else { return nil }
        return row
    }

    /// 投资信托的名字：种类那格如果和名字粘在一起，去掉「投資信託」剩下就是名字
    static func fundName(_ t: String) -> String {
        var s = t
        for p in ["投資信託", "投資僐託", "投資信", "投信", "投資"] where s.contains(p) {
            s = s.replacingOccurrences(of: p, with: "")
            break
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 同一行被认了两遍（種別那一格被拆成两段、基金名字折行）→ 按「数量 + 单价 + 市值」合成一条，名字取最长的
    static func mergeSameNumbers(_ rows: [Row]) -> [Row] {
        var out: [Row] = []
        for r in rows {
            if let i = out.firstIndex(where: {
                abs($0.shares - r.shares) < 0.0001 && abs($0.price - r.price) < 0.0001
                    && abs($0.valueJPY - r.valueJPY) < 0.5 && $0.market == r.market
            }) {
                if r.name.count > out[i].name.count { out[i].name = r.name }
                if out[i].pnlJPY == 0, r.pnlJPY != 0 { out[i].pnlJPY = r.pnlJPY }
                if out[i].avgCost == 0, r.avgCost != 0 { out[i].avgCost = r.avgCost }
                if out[i].account.isEmpty, !r.account.isEmpty { out[i].account = r.account }
                if out[i].dayChangeNative == 0, r.dayChangeNative != 0 { out[i].dayChangeNative = r.dayChangeNative }
                if out[i].prevPrice <= 0, r.prevPrice > 0 { out[i].prevPrice = r.prevPrice }
            } else {
                out.append(r)
            }
        }
        return out
    }

    static func dedupe(_ rows: [Row]) -> [Row] {
        var seen = Set<String>()
        var out: [Row] = []
        for r in rows {
            let k = "\(r.id)|\(r.shares)|\(r.avgCost)"
            if seen.contains(k) { continue }
            seen.insert(k)
            out.append(r)
        }
        return out
    }

    // MARK: - 配当

    /// 配当页：予想配当情報 / 確定配当情報 两张表
    static func parseDividends(_ items: [OCRService.Item], size: CGSize)
        -> (rows: [DividendRow], price: Double?, minimum: Double?) {
        let looksDividend = items.contains { $0.text.contains("予想配当") || $0.text.contains("確定配当") }
            || (items.contains { $0.text.contains("配当") } && items.contains { $0.text.contains("権利確定日") })
        guard looksDividend, size.width > 0 else { return ([], nil, nil) }

        var price: Double?
        var minimum: Double?

        if let idx = items.firstIndex(where: { $0.text.contains("最低売買代金") }) {
            let a = items[idx]
            if let n = JPYNumber(a.text), n > 100 { minimum = n }
            for c in items where abs(c.midY - a.midY) < a.h * 2 && c.x > a.maxX - 10 {
                if minimum == nil, let n = JPYNumber(c.text), n > 100 { minimum = n }
            }
        }
        if let idx = items.firstIndex(where: { $0.text.contains("現在値") || $0.text.contains("現在值") }) {
            let a = items[idx]
            let cands = items.filter { $0.midY > a.midY - a.h * 2 && $0.midY < a.midY + a.h * 3 && $0.x > a.x }
            for c in cands {
                if let n = number(c.text)?.value, n > 1 {
                    if price == nil || n < price! { price = n }
                }
            }
        }
        if price == nil, let m = minimum { price = m / 100 }

        // 権利確定日那一列（画面中间偏左）
        let dates = items.compactMap { it -> (OCRService.Item, Date)? in
            guard let d = matchMDY(it.text) else { return nil }
            let rel = it.x / size.width
            guard rel > 0.42, rel < 0.68 else { return nil }
            return (it, d)
        }
        guard !dates.isEmpty else { return ([], price, minimum) }

        let confY = items.first { $0.text.contains("確定配当") }?.midY
        var rows: [DividendRow] = []
        for (it, d) in dates.sorted(by: { $0.0.midY < $1.0.midY }) {
            var row = DividendRow(recordDate: d)
            // 同一行右边的数字：第一个是「一株あたり」，日期列（入金予定日・更新日）跳过
            let right = items.filter { $0.text.contains("配当") == false && abs($0.midY - it.midY) < it.h * 0.9 && $0.x > it.maxX }
                .sorted { $0.x < $1.x }
            for c in right {
                if let d = matchMDY(c.text) {
                    if row.payDate == .distantPast, c.x / size.width > 0.74, c.x / size.width < 0.88 {
                        row.payDate = d
                    }
                    continue
                }
                if row.perShare == 0, let n = number(c.text)?.value, n > 0, n < 100000 {
                    row.perShare = n
                    continue
                }
            }
            // 有入金日的是「确定配当」；没有入金日、或者日期还在将来的是「予想配当」
            if let cy = confY { row.confirmed = it.midY > cy }
            else { row.confirmed = row.payDate != .distantPast }
            guard row.perShare > 0 else { continue }
            rows.append(row)
        }
        return (rows, price, minimum)
    }

    /// 按 y 把文字聚成「行」：同一行的字 y 差很小，行间距一般 40px 以上
    static func rowBands(_ items: [OCRService.Item]) -> [[OCRService.Item]] {
        guard !items.isEmpty else { return [] }
        let sorted = items.sorted { $0.midY < $1.midY }
        let tol = max(12, (sorted.map(\.h).reduce(0, +) / CGFloat(sorted.count)) * 0.45)
        var bands: [[OCRService.Item]] = []
        var cur: [OCRService.Item] = []
        var curY = sorted[0].midY
        for it in sorted {
            if abs(it.midY - curY) <= tol {
                cur.append(it)
            } else {
                if !cur.isEmpty { bands.append(cur) }
                cur = [it]
                curY = it.midY
            }
        }
        if !cur.isEmpty { bands.append(cur) }
        return bands
    }

    /// 这一格是「标签」还是「值」：带日期/纯数字的是值
    static func isValueLike(_ text: String) -> Bool {
        if matchMDY(text) != nil { return true }
        let digits = text.filter(\.isNumber).count
        return digits > 0 && digits >= text.count - 2
    }

    /// 一行里配对出 [(标签, 值)]：标签是左边的文字，值紧跟其后
    static func labelValuePairs(_ band: [OCRService.Item]) -> [(label: String, value: String, labelItem: OCRService.Item)] {
        let row = band.sorted { $0.x < $1.x }
        var out: [(String, String, OCRService.Item)] = []
        var i = 0
        while i < row.count {
            let it = row[i]
            guard !isValueLike(it.text) else { i += 1; continue }
            // 标签后面紧跟的那个就是值
            var v = ""
            if i + 1 < row.count, isValueLike(row[i + 1].text) { v = row[i + 1].text; i += 1 }
            out.append((it.text, v, it))
            i += 1
        }
        return out
    }
}
