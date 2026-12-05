import Foundation
import CoreGraphics

/// 从个股详情页截图里认出「配当・配当落日・入金予定日」，用来推算下次入金。
///
/// 认的是手机版「市況情報」这一页（日兴证券）：
/// ```
///   9531目  東京瓦斯        7,234
///   ...
///   PER      16.81     PBR      1.34
///   配当     120.00    配当落日   27/03/30
///   └入金予定日 26/11/30   決算発表日
///   単元株式    100     権利落日
/// ```
/// 注意：「配当」这里是**年間**一株あたり配当（東京瓦斯 年 2 回 × 60 = 120），
/// 「入金予定日」是页面上写着的那一次（可能是已经过去的），
/// 「配当落日」才是下一次的権利落ち日。
enum DividendInfoParser {

    struct Result {
        var code: String = ""
        var name: String = ""
        var price: Double = 0            // 现在值
        var perYear: Double = 0          // 年間一株あたり配当
        var exDate: Date?                // 配当落日（下次権利落ち）
        var lastPayDate: Date?           // 页面上写的入金予定日（通常是上一次的）
        var isDividendInfoPage: Bool { perYear > 0 && exDate != nil }
    }

    static func parse(_ raw: [OCRService.Item], imageSize: CGSize) -> Result {
        var r = Result()
        guard !raw.isEmpty, imageSize.width > 0 else { return r }
        let items = StockScreenParser.explode(raw)
        let W = imageSize.width

        // 这一页必须同时有「配当落日」和「入金予定日」，否则不是我们要的页面
        guard items.contains(where: { $0.text.contains("落日") }),
              items.contains(where: { $0.text.contains("入金") }) else { return r }

        // 代码位置只找一次，名称按它的位置往下取（左上角状态栏也有 4 位数字，别认错）
        let codeItem = items.filter { it in
            let digits = it.text.filter(\.isNumber)
            return digits.count == 4 && it.midY < 200 && it.x / W > 0.2
        }.sorted { $0.midY < $1.midY }.first
        r.code = codeItem.map { String($0.text.filter(\.isNumber).prefix(4)) } ?? ""
        r.name = parseName(items, codeItem: codeItem, width: W)
        r.price = parsePrice(items, width: W)
        r.perYear = parsePerYear(items, width: W)
        r.exDate = parseExDate(items, width: W)
        r.lastPayDate = parseLastPay(items, width: W)
        return r
    }

    // MARK: - 各项

    /// 名称：代码下面那行大字（美股/日本股都可能有）
    private static func parseName(_ items: [OCRService.Item], codeItem: OCRService.Item?, width: CGFloat) -> String {
        guard let codeItem else { return "" }
        let cands = items.filter { it in
            let dy = it.midY - codeItem.midY
            return dy > 0 && dy < 130 && it.x / width < 0.5
                && StockScreenParser.number(it.text) == nil
                && it.text.count >= 2
                && !it.text.contains("注意") && !it.text.contains("注文")
        }.sorted { $0.midY < $1.midY }
        return cands.first?.text ?? ""
    }

    /// 现在值：页面右上角那个大数字（带 C 标记）
    private static func parsePrice(_ items: [OCRService.Item], width: CGFloat) -> Double {
        let cands = items.filter { it in
            it.x / width > 0.6 && it.midY < 340
                && StockScreenParser.number(it.text) != nil
        }
        let vals = cands.compactMap { StockScreenParser.number($0.text)?.value }.filter { $0 > 1 }
        return vals.max() ?? 0
    }

    /// 「配当 120.00」：左边那个短的「配当」标签，右边跟着的数字
    private static func parsePerYear(_ items: [OCRService.Item], width: CGFloat) -> Double {
        // OCR 常把「当」认成「肖」「當」，所以只认「配」+ 不含「落」
        guard let label = items.first(where: { it in
            let t = it.text
            return t.contains("配") && !t.contains("落") && !t.contains("率")
                && t.count <= 5 && it.x / width < 0.25 && it.midY > 400
        }) else { return 0 }
        // 同一行右边第一个数字
        let right = items.filter { abs($0.midY - label.midY) < label.h * 1.2 && $0.x > label.maxX }
            .sorted { $0.x < $1.x }
        for c in right {
            if let v = StockScreenParser.number(c.text)?.value, v > 0, v < 100000 { return v }
        }
        return 0
    }

    /// 「配当落日 27/03/30」
    private static func parseExDate(_ items: [OCRService.Item], width: CGFloat) -> Date? {
        guard let label = items.first(where: { $0.text.contains("落日") && $0.x / width > 0.3 }) else { return nil }
        // 同一行右边的日期
        let right = items.filter { abs($0.midY - label.midY) < label.h * 1.4 && $0.x > label.maxX }
            .sorted { $0.x < $1.x }
        for c in right {
            if let d = shortDate(c.text) { return d }
        }
        // OCR 把日期和标签连在一起时
        return shortDate(label.text)
    }

    /// 「└入金予定日 26/11/30」——值是上一次的入金日（可能已经过去了）
    private static func parseLastPay(_ items: [OCRService.Item], width: CGFloat) -> Date? {
        guard let label = items.first(where: { $0.text.contains("入金") }) else { return nil }
        if let d = shortDate(label.text) { return d }      // 连在一起的
        let right = items.filter { abs($0.midY - label.midY) < label.h * 1.4 && $0.x > label.maxX }
            .sorted { $0.x < $1.x }
        for c in right {
            if let d = shortDate(c.text) { return d }
        }
        return nil
    }

    /// 「27/03/30」「2027/03/30」→ Date
    static func shortDate(_ text: String) -> Date? {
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
}
