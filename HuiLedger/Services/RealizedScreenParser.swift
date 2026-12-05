import Foundation
import CoreGraphics

/// 从券商 App「実現損益」列表截图里认出每一笔成交。
///
/// 认的是手机版这个页面（日兴证券）：
/// ```
///   実現損益合計            -121,301円
///   2026/12/06 00:35
///   銘柄            取引      数量（株/口）
///   銘柄コード      実現損益（円）      単価（円）
///   明治ホールデ・・・  売却      100
///   2269           -2,000           3,150
/// ```
/// 每笔成交占两层：上行是「名称・取引・数量」，下行是「代码・损益・单价」。
/// 所以先把文字按 y 聚成层，再把相邻两层配成一条记录。
enum RealizedScreenParser {

    struct Row {
        var code: String = ""
        var name: String = ""
        var isSell: Bool = true
        var quantity: Double = 0
        var price: Double = 0
        var profitJPY: Double = 0
        var id: String { "\(code)|\(quantity)|\(price)|\(profitJPY)" }
    }

    struct Result {
        var rows: [Row] = []
        var total: Double?          // 页面顶部的「実現損益合計」
        var date: Date?             // 页面上的刷新时间（不是成交日）
        var isRealizedPage: Bool { !rows.isEmpty || total != nil }
    }

    static func parse(_ raw: [OCRService.Item], imageSize: CGSize) -> Result {
        var r = Result()
        guard !raw.isEmpty, imageSize.width > 0 else { return r }
        let items = StockScreenParser.explode(raw)
        let W = imageSize.width

        // 页面上必须有「実現損益」字样才认，免得把别的列表误读
        guard items.contains(where: { $0.text.contains("実現損益") }) else { return r }

        r.total = parseTotal(items)
        r.date = parsePageDate(items)
        r.rows = parseRows(items, width: W)
        return r
    }

    // MARK: - 顶部合计

    private static func parseTotal(_ items: [OCRService.Item]) -> Double? {
        guard let a = items.first(where: { $0.text.contains("実現損益合計") }) else { return nil }
        // 同一行右边的大数字（可能带 円）
        let right = items.filter { abs($0.midY - a.midY) < a.h * 1.6 && $0.x > a.maxX }
            .sorted { $0.x < $1.x }
        for c in right {
            if let v = StockScreenParser.number(c.text)?.value, abs(v) >= 1 { return v }
        }
        // OCR 把「実現損益合計」和数字连在一起时
        if let v = StockScreenParser.number(a.text)?.value, abs(v) >= 1 { return v }
        return nil
    }

    /// 「2026/12/06 00:35」→ 日期。这是页面刷新时间，不一定等于成交日
    private static func parsePageDate(_ items: [OCRService.Item]) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy/MM/dd"
        let re = try! NSRegularExpression(pattern: "(20\\d{2})/(\\d{1,2})/(\\d{1,2})")
        for it in items {
            let t = it.text.replacingOccurrences(of: " ", with: "")
            let range = NSRange(t.startIndex..., in: t)
            guard let m = re.firstMatch(in: t, range: range) else { continue }
            guard let y = Range(m.range(at: 1), in: t), let mo = Range(m.range(at: 2), in: t),
                  let d = Range(m.range(at: 3), in: t) else { continue }
            let s = "\(t[y])/\(mo.lowerBound == mo.upperBound ? "0" : "")\(t[mo])/\(d.lowerBound == d.upperBound ? "0" : "")\(t[d])"
            if let date = f.date(from: s) { return date }
        }
        return nil
    }

    // MARK: - 每一笔

    private static func parseRows(_ items: [OCRService.Item], width: CGFloat) -> [Row] {
        let bands = cluster(items)
        var rows: [Row] = []

        for (bi, band) in bands.enumerated() {
            // 这一层里最左边、4 位纯数字 = 股票代码
            guard let anchor = band.first(where: { it in
                let rel = it.x / width
                let digits = it.text.filter(\.isNumber)
                return rel < 0.28 && digits.count == 4 && digits.count == it.text.count
            }) else { continue }
            // 上一层就是「名称・取引・数量」
            guard bi > 0 else { continue }
            let upper = bands[bi - 1]
            if upper.contains(where: { $0.text.contains("銘柄") || $0.text.contains("数量") }) { continue }

            var row = Row()
            row.code = anchor.text.filter(\.isNumber)

            // 下层：代码（跳过）· 実現損益 · 単価
            for c in band where !(c.text == anchor.text && abs(c.x - anchor.x) < 0.5 && abs(c.y - anchor.y) < 0.5) {
                let rel = c.x / width
                guard let v = StockScreenParser.number(c.text)?.value else { continue }
                if rel < 0.78 {
                    if row.profitJPY == 0 { row.profitJPY = v }
                } else if row.price == 0 {
                    row.price = v
                }
            }
            // 上层：名称 · 取引 · 数量
            for c in upper {
                let rel = c.x / width
                let t = c.text
                if t.contains("売") || t.contains("買") { row.isSell = !t.contains("買"); continue }
                if rel < 0.5 {
                    if row.name.isEmpty, StockScreenParser.number(t) == nil, t.count >= 2,
                       !t.contains("数量") && !t.contains("単価") && !t.contains("実現") { row.name = t }
                } else if rel > 0.8 {
                    if row.quantity == 0, let v = StockScreenParser.number(t)?.value, v > 0 { row.quantity = v }
                }
            }

            guard row.quantity > 0, row.price > 0 else { continue }
            // 同一笔重复识别（滚动截图的重叠部分）只留一条
            if rows.contains(where: { $0.code == row.code && abs($0.quantity - row.quantity) < 0.01
                && abs($0.price - row.price) < 0.01 && abs($0.profitJPY - row.profitJPY) < 0.5 }) { continue }
            rows.append(row)
        }
        return rows
    }

    /// 按 y 把文字聚成「层」：同一行的字 y 差很小，相邻行差 40px 以上
    private static func cluster(_ items: [OCRService.Item]) -> [[OCRService.Item]] {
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
}
