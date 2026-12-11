import Foundation
import SwiftData

/// 持仓的实时行情：打开股票页时联网取最新价和前一天收盘价（Yahoo Finance 公开接口，和黄金价格同一个）。
///
/// - 日股按「代码.T」查，美股按代码查；基金没有行情代码，不动（还用截图里的数字）
/// - 现价换成最新价，前日收盘存进 prevPrice → 每只的「今日涨跌」= (现价 − 前日收盘) × 股数
/// - 取不到（离线、接口失败）就保留上次的价格；太久没取到过，「今日」显示「—」
@MainActor
enum LiveQuote {
    nonisolated static let okKey = "liveQuoteOK.v1"

    /// 上次成功取到行情的时间
    nonisolated static var lastOK: Date? {
        let t = UserDefaults.standard.double(forKey: okKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// 「今日涨跌」还可信吗：最近 4 天内取到过行情（周末、节假日休市也能显示最后一个交易日的涨跌）
    nonisolated static var isFresh: Bool {
        guard let t = lastOK else { return false }
        return Date().timeIntervalSince(t) < 4 * 86400
    }

    /// Yahoo 上的代码：日股 8267 → 8267.T，美股 BRK.B → BRK-B，基金没有
    static func symbol(for s: Stock) -> String? {
        let code = s.code.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return nil }
        switch s.market {
        case "JP": return code + ".T"
        case "US": return code.replacingOccurrences(of: ".", with: "-")
        default: return nil
        }
    }

    struct Quote { let price: Double; let prevClose: Double }

    /// 一只的最新价 + 前一个交易日收盘价
    nonisolated static func fetch(_ symbol: String) async throws -> Quote {
        let enc = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
        let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(enc)?range=5d&interval=1d")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        struct Chart: Decodable {
            struct Result: Decodable {
                struct Meta: Decodable { let regularMarketPrice: Double?; let regularMarketTime: Double?; let gmtoffset: Double? }
                struct Indicators: Decodable {
                    struct Q: Decodable { let close: [Double?] }
                    let quote: [Q]
                }
                let meta: Meta
                let timestamp: [Double]?
                let indicators: Indicators
            }
            struct Container: Decodable { let result: [Result]? }
            let chart: Container
        }
        let c = try JSONDecoder().decode(Chart.self, from: data)
        guard let r = c.chart.result?.first, let price = r.meta.regularMarketPrice, price > 0 else {
            throw URLError(.cannotParseResponse)
        }
        // 前日收盘：行情时间那天之前、最后一根日线的收盘价。
        // 「哪一天」要按交易所当地时间算：美股收盘时日本已经是第二天，按本机时区算会把当天收盘当成前日收盘
        let offset = r.meta.gmtoffset ?? 0
        func exchangeDay(_ t: Double) -> Int { Int(((t + offset) / 86400).rounded(.down)) }
        let marketDay = exchangeDay(r.meta.regularMarketTime ?? Date().timeIntervalSince1970)
        let closes = r.indicators.quote.first?.close ?? []
        var prev: Double?
        for (i, t) in (r.timestamp ?? []).enumerated() where i < closes.count {
            guard let v = closes[i], v > 0 else { continue }
            if exchangeDay(t) < marketDay { prev = v }
        }
        guard let p = prev else { throw URLError(.cannotParseResponse) }
        return Quote(price: price, prevClose: p)
    }

    /// 更新所有在持的日股 / 美股。返回更新了几只
    @discardableResult
    static func refresh(context: ModelContext) async -> Int {
        let stocks = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).filter { !$0.isClosed && $0.shares > 0 }
        let targets = stocks.compactMap { s in symbol(for: s).map { (s, $0) } }
        guard !targets.isEmpty else { return 0 }
        // 同时取，几只股票一两秒就完
        let symbols = Array(Set(targets.map(\.1)))
        var quotes: [String: Quote] = [:]
        await withTaskGroup(of: (String, Quote?).self) { g in
            for sym in symbols { g.addTask { (sym, try? await fetch(sym)) } }
            for await (sym, q) in g { if let q { quotes[sym] = q } }
        }
        guard !quotes.isEmpty else { return 0 }
        var n = 0
        for (s, sym) in targets {
            guard let q = quotes[sym] else { continue }
            // 价格没变就不写，免得每次打开都触发同步
            if abs(s.price - q.price) < 0.0001, abs(s.prevPrice - q.prevClose) < 0.0001, s.dayChangeJPY == 0, s.valueJPY == 0 { continue }
            s.price = q.price
            s.prevPrice = q.prevClose
            // 截图里券商给的市值 / 盈亏 / 前日比是旧的：清掉，改按最新价自己算
            s.dayChangeJPY = 0
            s.valueJPY = 0
            s.pnlJPY = 0
            s.snapshotDate = Date()
            n += 1
        }
        if n > 0 { try? context.save() }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: okKey)
        return n
    }
}
