import Foundation

/// 汇率数据：1 人民币 = x 日元（和 Revolut 显示方式一致，数字越小越划算）
struct RatePoint: Codable, Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let rate: Double
}

/// 汇率来源：Frankfurter（欧洲央行每日参考汇率，免费、无需注册）。
/// 和 Revolut 实际汇率会有少量差别，但走势一致，用来判断高低足够。
enum RateService {
    private static let base = "https://api.frankfurter.dev/v1"
    private static let cacheKey = "rateHistoryCache.v1"

    static func fetchHistory(days: Int = 365) async throws -> [RatePoint] {
        let from = Calendar.current.date(byAdding: .day, value: -days, to: Date())!
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        let url = URL(string: "\(base)/\(df.string(from: from))..?base=CNY&symbols=JPY")!
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        struct Payload: Decodable { let rates: [String: [String: Double]] }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let points = payload.rates.compactMap { k, v -> RatePoint? in
            guard let d = df.date(from: k), let r = v["JPY"] else { return nil }
            return RatePoint(date: d, rate: r)
        }.sorted { $0.date < $1.date }
        save(points)
        return points
    }

    static func cached() -> [RatePoint] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let pts = try? JSONDecoder().decode([RatePoint].self, from: data) else { return [] }
        return pts
    }

    private static func save(_ points: [RatePoint]) {
        if let data = try? JSONEncoder().encode(points) { UserDefaults.standard.set(data, forKey: cacheKey) }
    }
}

/// 换汇助理：根据最近的汇率走势、你自己的平均成本、还款日，给出建议。
struct RateAdvice {
    enum Level { case good, normal, bad, unknown }

    let current: Double
    let level: Level
    let headline: String
    let details: [String]
    /// 只属于人民币/日元的额外提示（Revolut 成本、目标汇率、还款临近、周末）。
    /// 走势区间 / 百分位 / 一周涨跌这几条助理页每张卡都会自己算，所以单独分开，免得重复显示
    var extras: [String] = []

    /// percentile: 过去 N 天里，比现在"更贵"（数字更大）的天数占比。越高说明现在越划算。
    static func percentile(_ current: Double, in points: [RatePoint]) -> Double {
        guard !points.isEmpty else { return 0.5 }
        return Double(points.filter { $0.rate > current }.count) / Double(points.count)
    }

    static func make(history: [RatePoint], myAvgRate: Double, revolutSpreadPct: Double?, target: Double, upcoming: [(Loan, Date)], now: Date = Date()) -> RateAdvice {
        guard let last = history.last else {
            return RateAdvice(current: 0, level: .unknown, headline: L("还没有汇率数据，请联网刷新"), details: [])
        }
        let cur = last.rate
        let cal = Calendar.current
        let d90 = history.filter { $0.date >= cal.date(byAdding: .day, value: -90, to: now)! }
        let d30 = history.filter { $0.date >= cal.date(byAdding: .day, value: -30, to: now)! }
        let p90 = percentile(cur, in: d90)
        let p30 = percentile(cur, in: d30)

        var level: Level = .normal
        var headline: String
        if p90 <= 0.001 {
            level = .bad
            headline = L("现在是近 90 天里最贵的时候，不急的话可以等等")
        } else if p90 >= 0.75 {
            level = .good
            headline = L("现在比近 90 天里 %lld%% 的日子都划算，适合换", Int(p90 * 100))
        } else if p90 <= 0.25 {
            level = .bad
            headline = L("现在偏贵（近 90 天里只有 %lld%% 的日子比现在更贵），不急的话可以等等", Int(p90 * 100))
        } else {
            headline = L("现在处于近 90 天的中间水平")
        }

        var details: [String] = []
        var extras: [String] = []
        if let lo = d90.map(\.rate).min(), let hi = d90.map(\.rate).max() {
            details.append(L("近 90 天：最划算 %@，最贵 %@", Fmt.rate(lo), Fmt.rate(hi)))
        }
        details.append(L("近 30 天里比现在更贵的日子占 %lld%%", Int(p30 * 100)))

        // 短期趋势：最近 5 个数据点 vs 之前 5 个
        if history.count >= 10 {
            let a = history.suffix(5).map(\.rate).reduce(0, +) / 5
            let b = history.dropLast(5).suffix(5).map(\.rate).reduce(0, +) / 5
            let ch = (a - b) / b * 100
            if abs(ch) >= 0.3 {
                details.append(ch < 0 ? L("最近一周日元在变强（每元需要的日元变少 %@%%）", String(format: "%.1f", -ch)) : L("最近一周日元在变弱（每元需要的日元多了 %@%%）", String(format: "%.1f", ch)))
            }
        }

        // 参考汇率和 Revolut 实际汇率之间有加价，用你过去的平均加价估算现在 Revolut 的价格再比较
        if myAvgRate > 0 {
            let est = cur * (1 + (revolutSpreadPct ?? 0) / 100)
            let diff = (est - myAvgRate) / myAvgRate * 100
            let prefix = revolutSpreadPct != nil ? L("估计现在 Revolut 约 %@，", Fmt.rate(est)) : ""
            extras.append(prefix + (diff <= 0
                ? L("比你今年的平均兑换汇率 %@ 好 %@%%", Fmt.rate(myAvgRate), String(format: "%.1f", -diff))
                : L("比你今年的平均兑换汇率 %@ 差 %@%%", Fmt.rate(myAvgRate), String(format: "%.1f", diff))))
        }

        if target > 0 {
            extras.append(cur <= target ? L("✅ 已达到你的目标汇率 %@", Fmt.rate(target)) : L("距离目标汇率 %@ 还差 %@", Fmt.rate(target), Fmt.rate(cur - target)))
        }

        // 还款临近
        let soon = upcoming.filter { $0.1.timeIntervalSince(now) <= 7 * 86400 }
        if !soon.isEmpty {
            let need = soon.reduce(0) { $0 + $1.0.dueAmount(on: $1.1) }
            let names = soon.map(\.0.name).joined(separator: L("、"))
            var s = L("7 天内要还款：%@", names)
            if need > 0 { s += L("，约 %@", Fmt.cny(need)) }
            if level == .bad { s += L("。汇率不理想，可以先换够这次要还的，剩下的等汇率好了再换") }
            extras.append(s)
        }

        let weekday = cal.component(.weekday, from: now)
        if weekday == 1 || weekday == 7 {
            extras.append(L("今天是周末：外汇市场休市，Revolut 周末兑换可能会额外加价，能等的话尽量工作日换"))
        }

        return RateAdvice(current: cur, level: level, headline: headline, details: details + extras, extras: extras)
    }
}
