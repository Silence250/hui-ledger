import SwiftUI
import SwiftData
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// 导出文件共用一个文档类型，这样两处导出都能弹出「存到哪里」
struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, .plainText] }
    static var writableContentTypes: [UTType] { [.json, .commaSeparatedText, .plainText] }

    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 导出（备份 JSON / 表格 CSV）
///
/// 保存对话框由**主界面**（DashboardView）来弹，不在设置页的 sheet 里弹：
/// 实测 SwiftUI 的 fileExporter 放在 sheet 里在 macOS 上根本不会出现（点了毫无反应）。
@Observable @MainActor
final class ExportCenter {
    static let shared = ExportCenter()

    var isPresented = false
    private(set) var doc = ExportFile(data: Data())
    private(set) var type: UTType = .json
    private(set) var name = ""
    /// 上一次导出的结果，设置页会显示
    var message: String?

    /// 仅调试：把导出流程写进 tmp 里的日志，方便在 Mac 上排查对话框有没有弹
    private func dbg(_ s: String) {
        #if DEBUG
        let line = "\(Date())\t\(s)\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("export_debug.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
        #endif
    }

    func present(_ doc: ExportFile, type: UTType, name: String) {
        dbg("present \(name) \(doc.data.count) 字节")
        self.doc = doc
        self.type = type
        self.name = name
        message = nil
        isPresented = true
    }

    /// 「先备份，再清空」用：保存成功之后跑一次；用户点了取消就丢掉不跑
    var pendingAfterSave: (() -> Void)?

    /// 保存结束：弹窗关掉、写提示，最后执行挂着的后续动作
    private func complete(saved url: URL) {
        message = L("已保存到「%@」", url.lastPathComponent)
        if let next = pendingAfterSave {
            pendingAfterSave = nil
            next()
        }
    }

    private func complete(cancelled: Bool, error: Error? = nil) {
        pendingAfterSave = nil            // 没保存成功就不做后续动作
        if let error {
            message = L("导出失败：%@", error.localizedDescription)
        } else if cancelled {
            message = L("已取消导出")
        }
    }

    func finish(_ result: Result<URL, Error>) {
        dbg("finish \(result)")
        isPresented = false
        switch result {
        case .success(let url):
            complete(saved: url)
        case .failure(let error):
            complete(cancelled: true, error: error)
        }
    }

    enum Kind { case backup, csv }

    private struct Payload {
        var name: String
        var data: Data
        var type: UTType
    }

    private func make(_ kind: Kind, context: ModelContext) throws -> Payload {
        switch kind {
        case .backup:
            return Payload(name: L("汇账本备份") + "-" + Date().formatted(.iso8601.year().month().day()),
                           data: try Backup.export(context), type: .json)
        case .csv:
            let out = try CSVExporter.export(context: context)
            return Payload(name: out.name, data: out.data, type: .commaSeparatedText)
        }
    }

    /// 让用户选存到哪里再写文件
    ///
    /// - macOS：直接用 NSSavePanel。SwiftUI 的 fileExporter 在 Mac 上只要之前开过 sheet
    ///   就再也弹不出来（点了毫无反应），而且工程的「用户选择的文件」权限得是读+写。
    /// - iOS：用 fileExporter（系统的「文件」保存页），不能在别的 sheet 上叠着弹。
    func save(_ kind: Kind, context: ModelContext) {
        do {
            let payload = try make(kind, context: context)
            dbg("save \(payload.name) \(payload.data.count) 字节")
            #if os(macOS)
            let panel = NSSavePanel()
            panel.title = L("保存到")
            panel.nameFieldStringValue = payload.name + "." + (payload.type.preferredFilenameExtension ?? "dat")
            panel.allowedContentTypes = [payload.type]
            panel.canCreateDirectories = true
            panel.begin { response in
                let target = panel.url
                Task { @MainActor in
                    guard response == .OK, let url = target else {
                        self.complete(cancelled: true)
                        return
                    }
                    do {
                        try payload.data.write(to: url)
                        self.complete(saved: url)
                    } catch {
                        self.complete(cancelled: true, error: error)
                    }
                }
            }
            #else
            present(ExportFile(data: payload.data), type: payload.type, name: payload.name)
            #endif
        } catch {
            complete(cancelled: true, error: error)
        }
    }
}

/// 完整备份：内容和局域网同步用的是同一份数据；恢复时按「新的覆盖旧的」合并
@MainActor
enum Backup {
    static func export(_ ctx: ModelContext) throws -> Data {
        let s = try SyncStore.snapshot(ctx, deviceID: SyncService.shared.deviceID, deviceName: SyncService.shared.deviceName)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(s)
    }

    /// 从备份文件恢复。`force = true`：这是一次用户主动的恢复，
    /// 本机后来的删除记录（比如刚点过「清空所有数据」）不能把备份里的记录挡住。
    static func restore(_ data: Data, into ctx: ModelContext) throws -> Int {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try SyncStore.merge(dec.decode(SyncSnapshot.self, from: data), into: ctx, force: true)
    }
}

/// 表格导出：App 里所有输入过的数据都写进去（一个 CSV，用「表」这一列区分）
///
/// 覆盖：兑换、借款、用款明细、还款计划、还款、信用卡、记账、每月固定开销、股票、
/// 持仓快照（含每只的明细）、已实现损益、配当金、入金出金。
/// CSV 只是给人看 / 做表的，不能用来恢复；恢复请用「导出完整备份」。
@MainActor
enum CSVExporter {
    struct Output {
        var name: String
        var data: Data
    }

    /// 列：表,日期,名称,机构/账户,分类,方向,数量,单价,金额,币种,人民币,日元,汇率,利率,备注
    static func export(context ctx: ModelContext, now: Date = Date()) throws -> Output {
        func esc(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\""
        }
        func num(_ v: Double, _ digits: Int = 2) -> String {
            v.isFinite ? String(format: "%.\(digits)f", v) : ""
        }
        /// -1 / .distantPast 这类「不知道」按空处理
        func known(_ v: Double, _ digits: Int = 2) -> String { v < 0 ? "" : num(v, digits) }
        func day(_ d: Date) -> String { d <= Date.distantPast ? "" : d.formatted(.iso8601.year().month().day()) }
        func dateTime(_ d: Date) -> String { d.formatted(.iso8601.year().month().day().dateSeparator(.dash)) }
        func line(_ cells: [String]) -> String { cells.map(esc).joined(separator: ",") + "\n" }

        var out = "\u{FEFF}"   // BOM：Excel 打开中文不乱码
        out += line([L("表"), L("日期"), L("名称"), L("机构/账户"), L("分类"), L("方向"), L("数量"),
                     L("单价"), L("金额"), L("币种"), L("人民币"), L("日元"), L("汇率"), L("利率"), L("备注")])

        // 兑换
        for e in try ctx.fetch(FetchDescriptor<Exchange>(sortBy: [SortDescriptor(\.date)])) {
            out += line([L("兑换"), dateTime(e.date), e.note, e.source == "manual" ? L("手动") : L("截图"),
                         "", L("人民币 → 日元"), "", "", num(e.cnyAmount), "CNY", num(e.cnyAmount), num(e.jpyAmount),
                         num(e.effectiveRate, 4), "",
                         L("手续费 %@ 日元；报价汇率 %@", num(e.feeJPY), e.quotedRate > 0 ? num(e.quotedRate, 4) : L("无"))])
        }

        // 借款（含用款明细 / 还款计划 / 还款）
        let loans = try ctx.fetch(FetchDescriptor<Loan>(sortBy: [SortDescriptor(\.startDate)]))
        for l in loans {
            out += line([L("借款"), dateTime(l.startDate), l.name, l.lender, l.repayMethod.title,
                         l.isClosed ? L("已还清") : L("还款中"), "\(l.termMonths)", "", num(l.principalCNY), "CNY",
                         num(l.remainingCNY), "", "", l.annualRate > 0 ? num(l.annualRate, 3) : "",
                         L("借款 %@；每月还 %@（%@ 号）；剩余 %@ 期；下次调息 %@；%@",
                           num(l.borrowedCNY), num(l.monthlyCNY), "\(l.dueDay)", "\(l.remainingMonths)",
                           day(l.rateResetDate), l.note)])
            for d in (l.draws ?? []).sorted(by: { $0.date < $1.date }) {
                out += line([L("用款明细"), dateTime(d.date), l.name, "", d.method,
                             d.isPaidOff ? L("已还清") : L("还款中"), "\(d.termMonths)", "", num(d.amountCNY), "CNY",
                             known(d.principalLeftCNY), "", "", known(d.annualRate, 3),
                             L("还剩 %@ 期；下一期 %@；剩余需付利息 %@；平台显示还欠 %@",
                               "\(d.periodsLeft)", day(d.nextDueDate), known(d.interestLeftCNY), known(d.owedCNY))])
            }
            for d in (l.dues ?? []).sorted(by: { $0.date < $1.date }) {
                out += line([L("还款计划"), dateTime(d.date), l.name, "", "", L("应还"), "", "", num(d.amountCNY), "CNY",
                             "", "", "", "",
                             L("本金 %@；利息 %@", known(d.principalPart), known(d.interestPart))])
            }
            for r in (l.repayments ?? []).sorted(by: { $0.date < $1.date }) {
                out += line([L("还款"), dateTime(r.date), l.name, "", "", L("支出"), "", "", num(r.amountCNY), "CNY",
                             num(r.amountCNY), "", "", "",
                             L("本金 %@；利息 %@；%@", known(r.principalPart), known(r.interestPart), r.note)])
            }
        }

        // 信用卡
        for c in try ctx.fetch(FetchDescriptor<CreditCard>(sortBy: [SortDescriptor(\.dueDate)])) {
            out += line([L("信用卡"), dateTime(c.dueDate), "\(c.bank) \(c.last4)", c.bank, L("本期账单"),
                         c.isPaid ? L("已还") : L("待还"), "", "", num(c.amountCNY), "CNY", num(c.amountCNY), "", "", "",
                         L("最低还款 %@；已还日期 %@；%@", known(c.minimumCNY), day(c.paidDate), c.note)])
        }

        // 记账（含每月固定开销）
        for e in try ctx.fetch(FetchDescriptor<LedgerEntry>(sortBy: [SortDescriptor(\.date)])) {
            out += line([L("记账"), dateTime(e.date), e.memo, e.account, Fmt.category(e.category),
                         e.isExpense ? L("支出") : L("收入"), "", "", num(e.amount), e.currency,
                         e.currency == "CNY" ? num(e.amount) : "", e.currency == "JPY" ? num(e.amount) : "", "", "",
                         e.seriesID.isEmpty ? "" : L("每月固定开销")])
        }

        // 股票
        for s in try ctx.fetch(FetchDescriptor<Stock>(sortBy: [SortDescriptor(\.code)])) {
            out += line([L("股票"), day(s.snapshotDate), "\(s.code) \(s.name)", s.market, s.account,
                         s.isClosed ? L("已卖出") : L("持有"), num(s.shares, 4), num(s.price, 4),
                         num(s.costJPY), s.currency, "", num(s.marketValueJPY), num(s.fxRate, 4), "",
                         L("平均成本 %@；盈亏 %@；前日比 %@；%@",
                           num(s.avgCost, 4), num(s.profitJPY), num(s.dayChangeJPY), s.note)])
        }

        // 持仓快照（含每只的明细）
        for snap in try ctx.fetch(FetchDescriptor<StockSnapshot>(sortBy: [SortDescriptor(\.date)])) {
            let lines = snap.lines ?? []
            out += line([L("持仓快照"), dateTime(snap.date), "", "", "", "", "", "", num(snap.totalCostJPY), "JPY", "",
                         num(snap.totalValueJPY), "", "",
                         L("盈亏 %@；当日 %@；%lld 只", num(snap.totalPnlJPY), num(snap.dayChangeJPY), lines.count)])
            for l in lines.sorted(by: { $0.codeKey < $1.codeKey }) {
                out += line([L("快照明细"), dateTime(snap.date), "\(l.codeKey) \(l.name)", "", "", "", "", "", "", "JPY",
                             "", num(l.valueJPY), "", "", L("盈亏 %@", num(l.pnlJPY))])
            }
        }

        // 已实现损益
        for r in try ctx.fetch(FetchDescriptor<RealizedPL>(sortBy: [SortDescriptor(\.tradeDate)])) {
            out += line([L("已实现损益"), dateTime(r.tradeDate), "\(r.code) \(r.name)", r.account, r.market,
                         r.sideTitle, num(r.quantity, 4), num(r.priceNative, 4), num(r.amountJPY), r.currency,
                         "", num(r.profitJPY), num(r.fxRate, 4), "",
                         L("取得金額 %@；受渡日 %@；%@", num(r.costJPY), day(r.settleDate), r.note)])
        }

        // 配当金
        for d in try ctx.fetch(FetchDescriptor<Dividend>(sortBy: [SortDescriptor(\.recordDate)])) {
            out += line([L("配当金"), dateTime(d.recordDate), "\(d.codeKey) \(d.name)", d.account, d.kind,
                         L("入金日 %@", day(d.payDate)), num(d.shares, 4), num(d.perShare, 4), num(d.netJPY), "JPY",
                         "", num(d.netJPY), "", "",
                         L("税前 %@；外国税 %@；日本税 %@；%@", num(d.grossJPY), num(d.foreignTaxJPY), num(d.taxJPY), d.note)])
        }

        // 入金 / 出金
        for c in try ctx.fetch(FetchDescriptor<CashFlow>(sortBy: [SortDescriptor(\.date)])) {
            out += line([L("入金出金"), dateTime(c.date), c.note, "", "", c.isDeposit ? L("入金") : L("出金"), "", "",
                         "", "JPY", "", num(c.amountJPY), "", "",
                         c.source == "manual" ? L("手动") : L("自动")])
        }

        let name = L("汇账本导出") + "-" + now.formatted(.iso8601.year().month().day())
        return Output(name: name, data: Data(out.utf8))
    }
}
