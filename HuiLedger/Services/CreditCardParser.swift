import Foundation

/// 信用卡账单截图解析：云闪付（银联）/ 支付宝 / 微信 的「信用卡还款」列表都能认。
///
/// 这几种界面的共同点：一张卡一个区块，区块里依次出现
///   ① 银行名 ＋ 卡号后 4 位（有时分行：「中国银行」换行「信用卡 (2353)」）
///   ② 本期应还金额（¥1,234.56）
///   ③ 到期还款日（12月15日到期 / 到期还款日 2025-12-15 / 还款日 12月15日）
/// 详情页还会有「最低还款额」。促销文案（满 5000 元送 5 元、最高 200 元）要忽略。
enum CreditCardParser {

    struct Card {
        var bank: String
        var last4: String
        var amountCNY: Double = -1       // -1 = 没认出来
        var dueDate: Date?
        var minimumCNY: Double = -1
        var page: Int = 0                // 第几张图的第几个，调试用
        var key: String { bank + "#" + last4 }
        /// 有没有认到足够的东西（银行名 + 金额）
        var isUsable: Bool { !bank.isEmpty && amountCNY > 0 }
        var title: String { last4.isEmpty ? bank : L("%@ %@", bank, last4) }
    }

    // MARK: - 拆成一张张卡

    /// 解析一屏截图（lines 是从上到下识别出来的文字行）
    static func parse(lines: [String], page: Int = 0) -> [Card] {
        let rows = lines.map { normalize($0) }.filter { !$0.isEmpty }

        // 找出所有「银行名（+ 卡号后 4 位）」的位置，按下标切块
        var heads: [(index: Int, bank: String, last4: String)] = []
        for (i, row) in rows.enumerated() {
            guard let bank = bankName(row) else { continue }
            var last4 = last4In(row)            // 卡号后 4 位有时在下一行：信用卡 (2353) / 尾号 2353
            if last4.isEmpty {
                for j in (i + 1)..<min(i + 3, rows.count) {
                    if bankName(rows[j]) != nil { break }
                    let n = last4In(rows[j])
                    if !n.isEmpty { last4 = n; break }
                }
            }
            heads.append((i, bank, last4))
        }

        var cards: [Card] = []
        for (n, head) in heads.enumerated() {
            let end = n + 1 < heads.count ? heads[n + 1].index : rows.count
            // 标题行（含卡号后 4 位）不参与金额识别，否则「中信银行［5332］」的 5332 会被当成应还金额
            let block = Array(rows[(head.index + 1)..<end])

            var card = Card(bank: head.bank, last4: head.last4, page: page)
            card.amountCNY = amount(block)
            card.dueDate = dueDate(block)
            card.minimumCNY = minimum(block)
            cards.append(card)
        }
        return cards
    }

    /// 多张截图合并：同一张卡（银行 + 后 4 位）只留一条，缺的字段互补，
    /// 到期日不一样时留较晚的那次账单（滚动截图里上一张的旧账单不会盖掉新的）
    static func merge(_ all: [Card]) -> [Card] {
        var byKey: [String: Card] = [:]
        var order: [String] = []
        for c in all where !c.bank.isEmpty {
            let k = c.key
            if var old = byKey[k] {
                if old.amountCNY <= 0, c.amountCNY > 0 { old.amountCNY = c.amountCNY }
                if old.minimumCNY < 0, c.minimumCNY >= 0 { old.minimumCNY = c.minimumCNY }
                if let nd = c.dueDate, (old.dueDate == nil || nd > old.dueDate!) { old.dueDate = nd }
                byKey[k] = old
            } else {
                byKey[k] = c
                order.append(k)
            }
        }
        return order.compactMap { byKey[$0] }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    // MARK: - 字段识别

    private static let banks = ["工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "招商银行",
                                "浦发银行", "上海浦东发展银行", "中信银行", "光大银行", "华夏银行", "民生银行",
                                "广发银行", "兴业银行", "平安银行", "邮政储蓄银行", "邮储银行", "北京银行",
                                "上海银行", "江苏银行", "宁波银行", "浙商银行", "恒丰银行", "渤海银行",
                                "汇丰银行", "渣打银行", "花旗银行", "东亚银行", "招商银行信用卡"]

    /// 这一行是不是某张卡的标题（返回规范化的银行名）
    static func bankName(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: " ", with: "")
        for b in banks.sorted(by: { $0.count > $1.count }) where t.contains(b) {
            // 「招商银行信用卡」→ 招商银行
            return b.replacingOccurrences(of: "信用卡", with: "")
        }
        // 兜底：…银行 / …农商银行 / …信用社
        if let r = t.range(of: #"[\u4e00-\u9fa5]{2,10}(银行|农商银行|信用社)"#, options: .regularExpression) {
            return String(t[r]).replacingOccurrences(of: "信用卡", with: "")
        }
        return nil
    }

    /// 卡号后 4 位：2353 / (2353) / 尾号2353 / **2353 / ••2353
    static func last4In(_ s: String) -> String {
        let t = s.replacingOccurrences(of: " ", with: "")
        let patterns = [#"尾号[:：]?(\d{4})"#, #"[\[［(（【*•·]+(\d{4})[\]］)）】]?"#, #"(\d{4})$"#]
        for p in patterns {
            if let r = t.range(of: p, options: .regularExpression) {
                let hit = String(t[r])
                if let d = hit.range(of: #"\d{4}"#, options: .regularExpression) {
                    return String(hit[d])
                }
            }
        }
        return ""
    }

    /// 本期应还：优先「整行就是一个金额」的行，其次带「应还 / 待还 / 账单 / 本期」标签的行
    static func amount(_ block: [String]) -> Double {
        var fallback = -1.0
        for row in block {
            // 促销行（送券、最高 XX 元、满 XX 减 XX）不算
            if row.contains("券") || row.contains("最高") || row.contains("满") || row.contains("减免") { continue }
            let money = moneyValues(row)
            guard let first = money.first else { continue }
            let labeled = ["本期应还", "应还金额", "全部应还", "待还金额", "账单金额", "本期账单", "应还", "待还", "欠款"]
            if labeled.contains(where: { row.contains($0) }) { return first }
            // 整行就是一个带 ¥ 的金额（12月15日、7天后 这类不会被当成金额）
            let hasYen = row.contains("¥") || row.contains("￥")
            if hasYen, money.count == 1,
               row.range(of: #"^[¥￥]\s*[\d,]+(\.\d{1,2})?元?$"#, options: .regularExpression) != nil {
                if fallback < 0 { fallback = first }
            } else if fallback < 0, money.count == 1, row.count <= 6, Int(row) == nil {
                fallback = first   // 只有数字没符号（有的界面只显示 1,234.56）
            }
        }
        return fallback
    }

    /// 到期日：12月15日到期 / |7天后 / 到期还款日 2025-12-15 / 还款日 12月15日
    static func dueDate(_ block: [String], now: Date = Date()) -> Date? {
        let cal = Calendar.current
        let joined = block.joined(separator: " ")
        let hasDueWord = joined.contains("到期") || joined.contains("还款日")

        // 1) 带年份的完整日期
        if let r = joined.range(of: #"(20\d{2})[-/年.](\d{1,2})[-/月.](\d{1,2})"#, options: .regularExpression) {
            let nums = String(joined[r]).components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
            if nums.count >= 3, let y = Int(nums[0]), let m = Int(nums[1]), let d = Int(nums[2]),
               let date = cal.date(from: DateComponents(year: y, month: m, day: d)) { return date }
        }
        // 2) 12月15日（要挨着「到期 / 还款日」这种词）
        guard hasDueWord else { return nil }
        if let r = joined.range(of: #"(\d{1,2})月(\d{1,2})日"#, options: .regularExpression) {
            let nums = String(joined[r]).components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
            if nums.count >= 2, let m = Int(nums[0]), let d = Int(nums[1]) {
                return nearestYear(month: m, day: d, now: now, cal: cal)
            }
        }
        return nil
    }

    /// 没有年份时猜一个最近的：往前 45 天之前的日子当作明年（账单一般是往后一个月内到期）
    private static func nearestYear(month: Int, day: Int, now: Date, cal: Calendar) -> Date? {
        let y = cal.component(.year, from: now)
        guard let thisYear = cal.date(from: DateComponents(year: y, month: month, day: day)) else { return nil }
        if let days = cal.dateComponents([.day], from: thisYear, to: now).day, days > 45 {
            return cal.date(from: DateComponents(year: y + 1, month: month, day: day))
        }
        return thisYear
    }

    /// 最低还款额
    static func minimum(_ block: [String]) -> Double {
        for row in block where row.contains("最低还款") {
            if let v = moneyValues(row).first { return v }
        }
        return -1
    }

    /// 一行里的所有金额（¥1,234.56 / 1234.56元）
    static func moneyValues(_ s: String) -> [Double] {
        var out: [Double] = []
        let pattern = #"[¥￥]?\s*[\d][\d,]*(\.\d{1,2})?"#
        var rest = Substring(s)
        while let r = rest.range(of: pattern, options: .regularExpression) {
            let raw = String(rest[r])
            let num = raw.replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "¥", with: "").replacingOccurrences(of: "￥", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let v = Double(num) { out.append(v) }
            rest = rest[r.upperBound...]
        }
        return out
    }

    private static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "¥", with: "¥")
            .replacingOccurrences(of: " ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
