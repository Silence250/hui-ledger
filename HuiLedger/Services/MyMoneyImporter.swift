import Foundation
import SQLite3

/// 读取随手记（MyMoney）的数据库文件 mymoney.sqlite。
/// 随手记把文件头前 16 字节改成了 "%$^#&!@_@- -!F..."，把它改回标准 SQLite 文件头就能正常打开。
struct MyMoneyImporter {

    struct Row {
        let id: String
        let date: Date
        let type: Int          // 随手记：0 支出，1 收入，其它是转账/余额变更等
        let amount: Double
        let category: String
        let account: String
        let accountCurrency: String
        let memo: String
    }

    struct Result {
        var rows: [Row]
        var skippedOtherTypes: Int
        /// 自动推测的"从人民币改记日元"的日期（金额突然变大约 10 倍以上的那个月）
        var suggestedJPYStart: Date?
    }

    enum ImportError: LocalizedError {
        case notMyMoney, openFailed(String), queryFailed(String)
        var errorDescription: String? {
            switch self {
            case .notMyMoney: return "这不像是随手记的数据文件（mymoney.sqlite）"
            case .openFailed(let m): return "打开失败：\(m)"
            case .queryFailed(let m): return "读取失败：\(m)"
            }
        }
    }

    static let sqliteHeader = Data("SQLite format 3\0".utf8)

    static func load(from url: URL) throws -> Result {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var data = try Data(contentsOf: url)
        guard data.count > 100 else { throw ImportError.notMyMoney }
        if data.prefix(16) != sqliteHeader {
            data.replaceSubrange(0..<16, with: sqliteHeader)
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mymoney-\(UUID().uuidString).sqlite")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw ImportError.openFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT t.transactionPOID, t.tradeTime, t.type,
               COALESCE(NULLIF(t.sellerMoney, 0), t.buyerMoney, 0),
               COALESCE(c1.name, c2.name, ''),
               COALESCE(a1.name, a2.name, ''),
               COALESCE(a1.currencyType, a2.currencyType, 'CNY'),
               COALESCE(t.memo, '')
        FROM t_transaction t
        LEFT JOIN t_category c1 ON c1.categoryPOID = t.sellerCategoryPOID AND t.sellerCategoryPOID != 0
        LEFT JOIN t_category c2 ON c2.categoryPOID = t.buyerCategoryPOID AND t.buyerCategoryPOID != 0
        LEFT JOIN t_account a1 ON a1.accountPOID = t.buyerAccountPOID AND t.buyerAccountPOID != 0
        LEFT JOIN t_account a2 ON a2.accountPOID = t.sellerAccountPOID AND t.sellerAccountPOID != 0
        ORDER BY t.tradeTime
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ImportError.notMyMoney
        }
        defer { sqlite3_finalize(stmt) }

        func text(_ i: Int32) -> String {
            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
        }

        var rows: [Row] = []
        var skipped = 0
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw ImportError.queryFailed(String(cString: sqlite3_errmsg(db))) }
            let type = Int(sqlite3_column_int(stmt, 2))
            guard type == 0 || type == 1 else { skipped += 1; continue }
            rows.append(Row(
                id: text(0),
                date: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1) / 1000),
                type: type,
                amount: abs(sqlite3_column_double(stmt, 3)),
                category: text(4),
                account: text(5),
                accountCurrency: text(6),
                memo: text(7)
            ))
        }
        return Result(rows: rows, skippedOtherTypes: skipped, suggestedJPYStart: detectCurrencySwitch(rows))
    }

    /// 逐笔看：前 30 笔支出的中位数和后 30 笔的中位数相差最大（且超过 8 倍）的位置，
    /// 认为从这一笔开始记的是日元。
    static func detectCurrencySwitch(_ rows: [Row]) -> Date? {
        let xs = rows.filter { $0.type == 0 }.sorted { $0.date < $1.date }
        let w = 30
        guard xs.count > w * 2 else { return nil }
        func median(_ s: ArraySlice<Row>) -> Double {
            let v = s.map(\.amount).sorted(); return v[v.count / 2]
        }
        var best: (ratio: Double, index: Int)?
        for k in w...(xs.count - w) {
            let before = median(xs[(k - w)..<k]), after = median(xs[k..<(k + w)])
            guard before > 0 else { continue }
            let ratio = after / before
            if ratio >= 8, ratio > (best?.ratio ?? 0) { best = (ratio, k) }
        }
        guard let k = best?.index else { return nil }
        return Calendar.current.startOfDay(for: xs[k].date)
    }
}
