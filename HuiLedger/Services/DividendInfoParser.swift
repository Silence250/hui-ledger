import Foundation
import CoreGraphics

/// 从个股详情页截图里认出「配当・権利落日・入金予定日」，用来推算下次入金。
///
/// 日本股和美股用的是同一页「市況情報」，但标签不一样：
/// ```
/// 日本股（9531 東京瓦斯）        美股（PG プロクター・アンド・ギャンブル）
///  配当        120.00            配当                4.35      ← 单位是美元
///  配当落日    27/03/30           配当利回り      2.4859
///  └入金予定日 26/11/30           権利落日        26/10/23
///                                配当支払日      26/11/16
/// ```
/// 所以不写死标签，而是把每一行的「标签 → 值」配出来再认：
/// 含「落」的 = 権利落ち日；含「入金 / 支払」的 = 入金日；单写「配当」的 = 年間一株あたり。
enum DividendInfoParser {

    struct Result {
        var code: String = ""            // 9531 / PG
        var name: String = ""
        var price: Double = 0            // 现在值
        var perYear: Double = 0          // 年間一株あたり配当（原币）
        var currency: String = "JPY"     // 美股是 USD
        var exDate: Date?                // 権利落ち日（下次）
        var lastPayDate: Date?           // 页面上写的入金 / 支払日（通常是上一次的）
        var isUS: Bool = false
        /// 页面上有配当信息（哪怕只认出日期）
        var isDividendInfoPage: Bool { exDate != nil }
        /// 认全了没有
        var isComplete: Bool { perYear > 0 && exDate != nil }
    }

    static func parse(_ raw: [OCRService.Item], imageSize: CGSize) -> Result {
        var r = Result()
        guard !raw.isEmpty, imageSize.width > 0 else { return r }
        let items = StockScreenParser.explode(raw)
        let W = imageSize.width
        let bands = StockScreenParser.rowBands(items)

        // 先判断这是不是个股行情页：得有「配当」字样和「落」字样
        let hasDividend = items.contains { $0.text.contains("配") }
        let hasEx = items.contains { $0.text.contains("落") }
        guard hasDividend, hasEx else { return r }

        // 美股页：有 NYSE / NASDAQ / 時間外 之类的英文市场标记
        r.isUS = items.contains { it in
            let t = it.text.uppercased()
            return t.contains("NYSE") || t.contains("NASDAQ") || t.contains("AMEX")
                || (it.text.contains("時間外") && it.text.contains("無"))
        }
        r.currency = r.isUS ? "USD" : "JPY"

        var perYear: Double?
        var exDate: Date?
        var payDate: Date?

        for band in bands {
            for (label, value, item) in StockScreenParser.labelValuePairs(band) {
                // ① 権利落ち日：「配当落日」「権利落日」
                if label.contains("落") {
                    if exDate == nil, let d = DividendInfoParser.date(value.isEmpty ? label : value) { exDate = d }
                    continue
                }
                // ② 入金 / 支払日：「入金予定日」「配当支払日」
                if label.contains("入金") || label.contains("支払") || (label.contains("配") && label.contains("払")) {
                    if payDate == nil, let d = DividendInfoParser.date(value.isEmpty ? label : value) { payDate = d }
                    continue
                }
                // ③ 年間配当：只写「配当」「配」的那一格（排除 利回り / 率 / 落日 / 支払）
                if isDividendLabel(label), perYear == nil {
                    if let n = StockScreenParser.number(value)?.value, n > 0, n < 1_000_000 { perYear = n }
                    else if let n = StockScreenParser.number(label)?.value, n > 0, n < 1_000_000 { perYear = n }
                }
            }
        }

        r.exDate = exDate
        r.lastPayDate = payDate
        r.perYear = perYear ?? 0

        r.code = parseCode(items, width: W, isUS: r.isUS)
        r.name = parseName(items, width: W, code: r.code)
        r.price = parsePrice(items, width: W, isUS: r.isUS)
        return r
    }

    /// 「配当」「配」「配当(年間)」算配当标签；「配当利回り」「配当落日」「配当支払日」「売気配」「買気配」不算
    private static func isDividendLabel(_ t: String) -> Bool {
        // 去掉开头的符号（「└」之类），必须以「配」开头才可能是配当
        let s = t.trimmingCharacters(in: .whitespaces)
            .drop { !$0.isLetter }
        guard s.first == "配" else { return false }
        let body = String(s)
        guard !body.contains("落"), !body.contains("利"), !body.contains("率"),
              !body.contains("支払"), !body.contains("払"), !body.contains("額"),
              !body.contains("気配"), !body.contains("当金") else { return false }
        // 「配当」两个字，或者被 OCR 认残的「配肖」「配水」之类
        return body.count <= 5
    }

    // MARK: - 代码 / 名称 / 现价

    /// 顶上那行「9531目」「PG目」→ 代码（日本股 4 位数字，美股 字母代码）
    private static func parseCode(_ items: [OCRService.Item], width: CGFloat, isUS: Bool) -> String {
        // 左上角状态栏也有数字（「0:39 7」），所以要求 x > 0.2W、y < 200
        let cands = items.filter { it in
            it.midY < 200 && it.x / width > 0.2 && it.x / width < 0.8 && it.text.count <= 8
        }
        // 日本股：4 位数字
        if !isUS {
            for c in cands {
                let digits = String(c.text.filter(\.isNumber))
                if digits.count == 4, !c.text.contains(":") { return digits }
            }
        }
        // 美股：2~5 个大写字母
        for c in cands {
            let letters = String(c.text.uppercased().filter { $0.isLetter && $0.isASCII })
            if letters.count >= 1, letters.count <= 5, c.text.count <= 8,
               !c.text.contains(":") { return letters }
        }
        return ""
    }

    /// 名称：代码那行下面的大字（美股可能折成两行，取第一行）
    private static func parseName(_ items: [OCRService.Item], width: CGFloat, code: String) -> String {
        guard !code.isEmpty else { return "" }
        // 找代码所在的行
        guard let codeItem = items.filter({ it in
            it.midY < 200 && it.x / width > 0.2 && it.text.count <= 8
                && it.text.uppercased().contains(code)
        }).min(by: { $0.midY < $1.midY }) else { return "" }
        let cands = items.filter { it in
            let dy = it.midY - codeItem.midY
            return dy > 0 && dy < 200 && it.x / width < 0.55
                && !StockScreenParser.isValueLike(it.text)
                && it.text.count >= 2
                && !it.text.contains("注意") && !it.text.contains("注文")
                && !it.text.contains("分析")
                && !it.text.contains("優待") && !it.text.contains("四季報") && !it.text.contains("かぶミニ")
        }.sorted { $0.midY < $1.midY }
        guard let first = cands.first else { return "" }
        // 美股名会长到折行（「プロクター・アンド・」+「ギャンブル」），挨得近就接上
        var name = first.text
        if let second = cands.dropFirst().first, second.midY - first.midY < 70 {
            name += second.text
        }
        return name
    }

    /// 现在值：页面右上角那个大数字
    private static func parsePrice(_ items: [OCRService.Item], width: CGFloat, isUS: Bool) -> Double {
        let cands = items.filter { $0.x / width > 0.6 && $0.midY < 340 }
        let vals = cands.compactMap { StockScreenParser.number($0.text)?.value }.filter { $0 > 1 }
        return vals.max() ?? 0
    }

    // MARK: - 日期

    /// 「27/03/30」「2027/03/30」「26/10/23」→ Date
    static func date(_ text: String) -> Date? {
        let t = text.replacingOccurrences(of: " ", with: "")
        let re = try! NSRegularExpression(pattern: "(\\d{2,4})/(\\d{1,2})/(\\d{1,2})")
        let range = NSRange(t.startIndex..., in: t)
        guard let m = re.firstMatch(in: t, range: range),
              let a = Range(m.range(at: 1), in: t),
              let b = Range(m.range(at: 2), in: t),
              let c = Range(m.range(at: 3), in: t) else { return nil }
        var year = Int(t[a]) ?? 0
        if year < 100 { year += 2000 }
        guard let month = Int(t[b]), let day = Int(t[c]), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var comp = DateComponents()
        comp.year = year; comp.month = month; comp.day = day
        return Calendar.current.date(from: comp)
    }

    /// 兼容旧调用
    static func shortDate(_ text: String) -> Date? { date(text) }
}
