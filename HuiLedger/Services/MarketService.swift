import Foundation

/// 行情数据（联网拿，缓存在本机）：
/// - 换汇对（1 单位外币 = 多少日元），来自 Frankfurter（欧洲央行每日参考价，免费、不用注册）
/// - 黄金：纽约商品交易所的黄金期货（GC=F），来自 Yahoo Finance 的公开行情接口
///
/// 两个用途：
/// ① 股票页把美股折成日元时用的「1 美元 = 多少日元」——自动更新，不用手动填
/// ② 助理页里用户自己挑的监控清单（几个换汇对 + 黄金）
struct MarketPoint: Codable, Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let value: Double
}

/// 一个可以监控的标的
struct WatchSymbol: Identifiable, Hashable {
    let id: String
    let title: String          // 例如「美元 / 日元」
    let unit: String           // 例如「円」
    let hint: String           // 一句话说明它是什么
    let lowerIsBetter: Bool    // 数字越小越划算（买外币 / 买黄金）

    static func == (a: WatchSymbol, b: WatchSymbol) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum MarketService {
    /// 能选的全部标的（顺序就是选择界面的顺序）
    static let all: [WatchSymbol] = [
        WatchSymbol(id: "cnyJpy", title: "人民币 / 日元", unit: "円", hint: "1 元人民币换多少日元。你从 Revolut 汇钱回国内，看的就是它", lowerIsBetter: true),
        WatchSymbol(id: "usdJpy", title: "美元 / 日元", unit: "円", hint: "1 美元换多少日元。美股、美元资产都按它折算", lowerIsBetter: true),
        WatchSymbol(id: "eurJpy", title: "欧元 / 日元", unit: "円", hint: "1 欧元换多少日元", lowerIsBetter: true),
        WatchSymbol(id: "gbpJpy", title: "英镑 / 日元", unit: "円", hint: "1 英镑换多少日元", lowerIsBetter: true),
        WatchSymbol(id: "audJpy", title: "澳元 / 日元", unit: "円", hint: "1 澳元换多少日元", lowerIsBetter: true),
        WatchSymbol(id: "goldOz", title: "黄金（美元/盎司）", unit: "美元", hint: "纽约黄金期货，1 金衡盎司多少美元", lowerIsBetter: true),
        WatchSymbol(id: "goldGram", title: "黄金（日元/克）", unit: "円", hint: "1 克黄金多少日元（按上面的金价和美元汇率折算）", lowerIsBetter: true),
    ]

    static func symbol(_ id: String) -> WatchSymbol? { all.first { $0.id == id } }

    /// 默认监控的就是人民币/日元
    static let defaultSelected = ["cnyJpy"]

    // MARK: - 缓存

    private static func cacheKey(_ id: String) -> String { "marketCache.v2." + id }

    static func cached(_ id: String) -> [MarketPoint] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey(id)),
              let pts = try? JSONDecoder().decode([MarketPoint].self, from: data) else { return [] }
        return pts
    }

    private static func save(_ id: String, _ pts: [MarketPoint]) {
        if let data = try? JSONEncoder().encode(pts) { UserDefaults.standard.set(data, forKey: cacheKey(id)) }
    }

    /// 最新那个点（先看缓存，没网也能显示上次拿到的数）
    static func latest(_ id: String) -> MarketPoint? { cached(id).last }

    // MARK: - 联网

    /// 拿最近 400 天的序列（够画一年曲线）
    static func fetch(_ id: String) async throws -> [MarketPoint] {
        let pts: [MarketPoint]
        if id == "goldOz" {
            pts = try await fetchGoldUSD()
        } else if id == "goldGram" {
            let gold = try await fetchGoldUSD()
            let fx = try await fxSeries(base: "USD", quote: "JPY")
            var fxByDay: [Int: Double] = [:]
            for p in fx { fxByDay[Self.dayKey(p.date)] = p.value }
            var out: [MarketPoint] = []
            var lastFx = fx.last?.value ?? FxRate.usdJpy
            for p in gold {
                if let v = fxByDay[Self.dayKey(p.date)] { lastFx = v }
                // 1 金衡盎司 = 31.1035 克
                out.append(MarketPoint(date: p.date, value: p.value / 31.1035 * lastFx))
            }
            pts = out
        } else {
            let base = String(id.dropLast(3))    // cnyJpy → cny
            pts = try await fxSeries(base: base.uppercased(), quote: "JPY")
        }
        if !pts.isEmpty { save(id, pts) }
        return pts
    }

    /// 换汇序列：1 base = x quote
    private static func fxSeries(base: String, quote: String, days: Int = 400) async throws -> [MarketPoint] {
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -days, to: Date())!
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        let url = URL(string: "https://api.frankfurter.dev/v1/\(df.string(from: from))..?base=\(base)&symbols=\(quote)")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        struct Payload: Decodable { let rates: [String: [String: Double]] }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return payload.rates.compactMap { k, v -> MarketPoint? in
            guard let d = df.date(from: k), let r = v[quote] else { return nil }
            return MarketPoint(date: d, value: r)
        }.sorted { $0.date < $1.date }
    }

    /// 黄金（美元/盎司）：Yahoo Finance 的公开行情，取日线收盘价
    private static func fetchGoldUSD() async throws -> [MarketPoint] {
        let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/GC=F?range=1y&interval=1d")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        struct Chart: Decodable {
            struct Result: Decodable {
                struct Indicators: Decodable {
                    struct Quote: Decodable { let close: [Double?] }
                    let quote: [Quote]
                }
                let timestamp: [Double]?
                let indicators: Indicators
            }
            struct Container: Decodable { let result: [Result]? }
            let chart: Container
        }
        let c = try JSONDecoder().decode(Chart.self, from: data)
        guard let r = c.chart.result?.first,
              let ts = r.timestamp, let closes = r.indicators.quote.first?.close else { return [] }
        let cal = Calendar.current
        var out: [MarketPoint] = []
        for (i, t) in ts.enumerated() where i < closes.count {
            guard let v = closes[i], v > 0 else { continue }
            let day = cal.startOfDay(for: Date(timeIntervalSince1970: t))
            out.append(MarketPoint(date: day, value: v))
        }
        // 同一天可能有多条，留最后一条
        var byDay: [Int: MarketPoint] = [:]
        for p in out { byDay[Self.dayKey(p.date)] = p }
        return byDay.values.sorted { $0.date < $1.date }
    }

    private static func dayKey(_ d: Date) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }
}

/// 股票页把美股折成日元用的汇率：联网自动更新，不用手动填
enum FxRate {
    private static let rateKey = "usdJpyRate.v1"
    private static let dateKey = "usdJpyRateDate.v1"

    /// 现在用的「1 美元 = 多少日元」（0 = 还没拿到过）
    static var usdJpy: Double { UserDefaults.standard.double(forKey: rateKey) }
    static var updatedAt: Date? {
        let t = UserDefaults.standard.double(forKey: dateKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// 联网更新一次（拿到就存起来，失败就继续用上次的）
    @discardableResult
    static func refresh() async -> Double {
        guard let pts = try? await MarketService.fetch("usdJpy"), let last = pts.last else { return usdJpy }
        UserDefaults.standard.set(last.value, forKey: rateKey)
        UserDefaults.standard.set(last.date.timeIntervalSince1970, forKey: dateKey)
        return last.value
    }
}
