import Foundation

/// 券商导出的 CSV（配当金明细 / 実現損益）解析
///
/// 认得的三种券商导出格式（Shift-JIS 或 UTF-8 都行）：
/// 1. 配当金・分配金・優待金一覧（14 列）
///    受取日, 種別, 口座, コード, 銘柄名, 通貨, 単価, 数量, 税引前合計, 外国税額, 受渡レート, 支払レート, 手取り合計, 諸経費(税)
/// 2. 実現損益（国内株式，12 列）
///    約定日, 受渡日, コード, 銘柄名, 口座, 信用区分, 売買, 数量, 単価, 金額, 取得単価, 損益
/// 3. 実現損益（投資信託，12 列）
///    約定日, 受渡日, ファンド名, 商品種別, 口座, 売買, 数量(口), 為替レート, 単価(円/万口), 金額, 取得単価, 損益
/// 4. 実現損益（米国株式，11 列）
///    約定日, 受渡日, コード, 銘柄名, 売買, 口座, 数量, 単価(USD), 金額(円), 取得単価(円/株), 損益
///
/// 列の意味は「列数 + 表头の手がかり」で判定し、位置で読む（日本語の見出しが多少違っても動く）。
enum TradeCSV {

    // MARK: - 结果类型

    enum Kind: String {
        case dividend      // 配当金
        case realizedJP    // 国内株式の実現損益
        case realizedFund  // 投資信託の実現損益
        case realizedUS    // 米国株式の実現損益

        var title: String {
            switch self {
            case .dividend: L("配当金明细")
            case .realizedJP: L("已实现损益（国内股票）")
            case .realizedFund: L("已实现损益（基金）")
            case .realizedUS: L("已实现损益（美股）")
            }
        }
        var isDividend: Bool { self == .dividend }
        var market: String {
            switch self {
            case .realizedFund: "FUND"
            case .realizedUS: "US"
            default: "JP"
            }
        }
    }

    /// 一行配当
    struct DividendRow: Identifiable {
        var id = UUID()
        var payDate: Date
        var kind: String        // 種別
        var account: String     // 口座
        var code: String
        var name: String
        var perShare: Double
        var shares: Double
        var grossJPY: Double    // 税引前合計
        var foreignTaxJPY: Double
        var taxJPY: Double      // 税金
        var netJPY: Double      // 手取り
        var currency: String    // 原币
        var market: String      // JP / US / FUND
        var include = true
        var exists = false      // 库里已经有了

        var codeKey: String { code.isEmpty ? name : code }
        var amountJPY: Double { grossJPY > 0 ? grossJPY : netJPY + taxJPY + foreignTaxJPY }
    }

    /// 一行已实现损益
    struct RealizedRow: Identifiable {
        var id = UUID()
        var tradeDate: Date
        var settleDate: Date
        var code: String
        var name: String
        var market: String
        var account: String
        var isSell: Bool
        var quantity: Double
        var priceNative: Double
        var currency: String    // JPY / USD
        var amountJPY: Double   // 売却/取得金額
        var costJPY: Double     // 取得金額
        var profitJPY: Double
        var fxRate: Double
        var include = true
        var exists = false      // 库里已经有了

        var codeKey: String { code.isEmpty ? name : code }
    }

    struct Result {
        var kind: Kind?
        var dividends: [DividendRow] = []
        var realized: [RealizedRow] = []
        var fileName = ""
        var error: String?
        var skipped = 0          // 认不出来的行数
    }

    // MARK: - 读文件

    /// 券商 CSV 多半是 Shift-JIS(CP932)，UTF-8 的也有
    static func decode(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8), !s.contains("\u{FFFD}") { return s }
        if let s = String(data: data, encoding: .shiftJIS) { return s }
        // CP932 里 Windows 特有的字符（①②㈱ 之类）shiftJIS 解不出来，用 CFString 的 Windows-31J 兜底
        let win31j = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: win31j)) { return s }
        return String(data: data, encoding: .utf8)
    }

    static func parse(data: Data, fileName: String = "") -> Result {
        guard let text = decode(data) else {
            var r = Result()
            r.fileName = fileName
            r.error = L("这个文件读不了，确认是券商导出的 CSV 吗？")
            return r
        }
        var r = parse(text: text)
        r.fileName = fileName
        return r
    }

    static func parse(text: String) -> Result {
        var result = Result()
        let rows = tokenize(text)
        guard let headerIndex = rows.firstIndex(where: { isHeader($0) }) else {
            result.error = L("没找到表头（第一行应该是「受取日…」或「約定日…」）。确认选的是券商的 CSV，不是 Excel 另存的。")
            return result
        }
        let header = rows[headerIndex]
        let columns = header.count
        let body = rows[(headerIndex + 1)...].filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        // ① 配当金：表头里有「配当」或者 14 列
        let looksDividend = header.contains { $0.contains("配当") || $0.contains("受取") } || columns >= 13
        // ② 投资信托：表头里有「ファンド」，或第二列（商品種別）的值是投資信託
        let looksFund = header.contains { $0.contains("ファンド") }

        if looksDividend, !header.contains(where: { $0.contains("約定") }) {
            result.kind = .dividend
            for row in body {
                if isTotalRow(row) { continue }
                if let d = dividendRow(row, header: header) { result.dividends.append(d) } else { result.skipped += 1 }
            }
            if result.dividends.isEmpty { result.error = L("这个 CSV 里没有认得出的配当记录。") }
            return result
        }

        // ③ 已实现损益
        guard header.contains(where: { $0.contains("約定") }) || columns == 11 || columns == 12 else {
            result.error = L("没认出这个 CSV 的格式。支持的三种：配当金明细、已实现损益（国内株式 / 投資信託 / 米国株式）。")
            return result
        }
        let kind: Kind = looksFund ? .realizedFund : (columns <= 11 ? .realizedUS : .realizedJP)
        result.kind = kind
        for row in body {
            if isTotalRow(row) { continue }
            if let x = realizedRow(row, kind: kind) { result.realized.append(x) } else { result.skipped += 1 }
        }
        if result.realized.isEmpty { result.error = L("这个 CSV 里没有认得出的成交记录。") }
        return result
    }

    // MARK: - 行解析

    /// 配当金：受取日,種別,口座,コード,銘柄名,通貨,単価,数量,税引前,外国税,受渡レート,支払レート,手取り,税金
    static func dividendRow(_ f: [String], header: [String] = []) -> DividendRow? {
        guard f.count >= 13, let date = date(f[0]) else { return nil }
        let kind = f[1].trimmed
        // 通貨列才是金额单位：「円」= 日元，「USドル」= 美元（同样是米国株式，早期是美元计价的）
        let currency = f[5].trimmed.contains("米ドル") || f[5].trimmed.contains("US") ? "USD" : "JPY"
        let perShare = num(f[6]) ?? 0
        let shares = num(f[7]) ?? 0
        var gross = num(f[8]) ?? 0
        var foreignTax = num(f[9]) ?? 0
        // 按表头认「到手金额」和「国内税额」在哪一列：
        // SBI 的配当一览是「…,国内税額合計[円],受取金額(税引後)」，到手在最后一列。
        // 以前写死成第 13 列＝到手、第 14 列＝税金，正好反了：到手和税金对调，NISA 里免税（税金 0）的配当被整笔跳过
        let netIdx = header.firstIndex { $0.contains("受取金額") || $0.contains("手取") } ?? 12
        let taxIdx = header.firstIndex { $0.contains("国内税") || $0.contains("税金") } ?? 13
        guard f.count > max(netIdx, taxIdx) else { return nil }
        var net = num(f[netIdx]) ?? 0
        var tax = num(f[taxIdx]) ?? 0
        // 美元计价的配当：金额用汇率列换成日元
        if currency == "USD" {
            let fx = num(f[11]) ?? num(f[10]) ?? 0
            guard fx > 0 else { return nil }     // 没有汇率就没法算，跳过
            gross *= fx; foreignTax *= fx; net *= fx; tax *= fx
        }
        // 手取り 0 = NISA 定投里的美股配当被再投资了，没有现金入账，不算收入
        guard net > 0 else { return nil }
        var r = DividendRow(payDate: date, kind: kind, account: f[2].trimmed, code: f[3].trimmed, name: f[4].trimmed,
                            perShare: perShare, shares: shares, grossJPY: gross, foreignTaxJPY: foreignTax,
                            taxJPY: tax, netJPY: net, currency: currency,
                            market: kind.contains("米国") || currency == "USD" ? "US" : (kind.contains("投資信託") ? "FUND" : "JP"))
        // 税引前合计那格是「-」时自己加起来
        if r.grossJPY == 0 { r.grossJPY = r.netJPY + r.taxJPY + r.foreignTaxJPY }
        if r.name.isEmpty { return nil }
        return r
    }

    /// 已实现损益：按格式取对应位置
    static func realizedRow(_ f: [String], kind: Kind) -> RealizedRow? {
        guard let tradeDate = f.first.flatMap({ date($0) }) else { return nil }
        switch kind {
        case .realizedJP:
            // 約定,受渡,コード,銘柄名,口座,信用区分,売買,数量,単価,金額,取得単価,損益
            guard f.count >= 12 else { return nil }
            let qty = num(f[7]) ?? 0
            let price = num(f[8]) ?? 0
            let amount = num(f[9]) ?? 0
            let costPer = num(f[10]) ?? 0
            let profit = num(f[11]) ?? 0
            guard qty != 0 else { return nil }
            return RealizedRow(tradeDate: tradeDate, settleDate: date(f[1]) ?? tradeDate,
                               code: f[2].trimmed, name: f[3].trimmed, market: "JP", account: f[4].trimmed,
                               isSell: isSell(f[6]), quantity: qty, priceNative: price, currency: "JPY",
                               amountJPY: amount, costJPY: costPer * qty, profitJPY: profit, fxRate: 0)
        case .realizedFund:
            // 約定,受渡,ファンド名,商品種別,口座,売買,数量(口),為替,単価(円/万口),金額,取得単価,損益
            guard f.count >= 12 else { return nil }
            let qty = num(f[6]) ?? 0
            let price = num(f[8]) ?? 0
            let amount = num(f[9]) ?? 0
            let costPer = num(f[10]) ?? 0
            let profit = num(f[11]) ?? 0
            guard qty != 0 else { return nil }
            return RealizedRow(tradeDate: tradeDate, settleDate: date(f[1]) ?? tradeDate,
                               code: "", name: f[2].trimmed, market: "FUND", account: f[4].trimmed,
                               isSell: isSell(f[5]), quantity: qty, priceNative: price, currency: "JPY",
                               amountJPY: amount, costJPY: costPer * qty / 10000, profitJPY: profit, fxRate: 0)
        case .realizedUS:
            // 約定,受渡,コード,銘柄名,売買,口座,数量,単価(USD),金額(円),取得単価(円),損益
            guard f.count >= 11 else { return nil }
            let qty = num(f[6]) ?? 0
            let price = num(f[7]) ?? 0
            let amount = num(f[8]) ?? 0
            let costPer = num(f[9]) ?? 0
            let profit = num(f[10]) ?? 0
            guard qty != 0 else { return nil }
            let fx = qty > 0 && price > 0 ? amount / (qty * price) : 0
            return RealizedRow(tradeDate: tradeDate, settleDate: date(f[1]) ?? tradeDate,
                               code: f[2].trimmed, name: f[3].trimmed, market: "US", account: f[5].trimmed,
                               isSell: isSell(f[4]), quantity: qty, priceNative: price, currency: "USD",
                               amountJPY: amount, costJPY: costPer * qty, profitJPY: profit, fxRate: fx)
        case .dividend:
            return nil
        }
    }

    /// 卖出行：券商写「売却」；买入写「買付」（信用は「新規買い」などもある）
    static func isSell(_ s: String) -> Bool {
        let t = s.trimmed
        if t.contains("買") { return false }
        // 投资信托卖掉叫「解約」（以前没认出来，基金的收益一直没算进合计）
        return t.contains("売") || t.contains("解約") || t.contains("換金")
    }

    // MARK: - 基础设施

    static func isHeader(_ f: [String]) -> Bool {
        let joined = f.joined()
        guard f.count >= 8 else { return false }
        return joined.contains("約定") || joined.contains("受取") || joined.contains("配当") || joined.contains("銘柄")
    }

    /// 「合計」「総計」行跳过
    static func isTotalRow(_ f: [String]) -> Bool {
        let joined = f.joined(separator: ",")
        return joined.contains("合計") || joined.contains("総計") || f.allSatisfy { $0.trimmed.isEmpty }
    }

    static func num(_ s: String) -> Double? {
        let t = s.trimmed.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "+", with: "")
        guard !t.isEmpty, t != "-", t != "－", t != "—" else { return nil }
        // 「160.01円」「1,208」这种带单位的
        let digits = t.prefix { "0123456789.-".contains($0) || $0 == "," }
        return Double(String(digits))
    }

    static func date(_ s: String) -> Date? {
        let t = s.trimmed
        guard !t.isEmpty, t != "-" else { return nil }
        let parts = t.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]; c.hour = 12
        return Calendar(identifier: .gregorian).date(from: c)
    }

    /// CSV 分词（支持 "..." 里的逗号、"" 转义）
    static func tokenize(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if inQuotes {
                if c == "\"" {
                    let next = text.index(after: i)
                    if next < text.endIndex, text[next] == "\"" { field.append("\""); i = next }
                    else { inQuotes = false }
                } else { field.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\r": break
                case "\n":
                    row.append(field); field = ""
                    if !row.allSatisfy({ $0.trimmed.isEmpty }) { rows.append(row) }
                    row = []
                default: field.append(c)
                }
            }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if !row.allSatisfy({ $0.trimmed.isEmpty }) { rows.append(row) }
        }
        return rows
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
