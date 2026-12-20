#if DEBUG
import Foundation
import SwiftData
import UniformTypeIdentifiers
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 仅调试版：启动参数 -seedDir <目录> 会识别该目录下的 Revolut 截图，方便在模拟器里验证完整流程。
enum DebugSeed {
    static var initialTab: Int { UserDefaults.standard.integer(forKey: "demoTab") }

    @MainActor static func runIfRequested(context: ModelContext) {
        guard let dir = UserDefaults.standard.string(forKey: "seedDir"),
              (try? context.fetchCount(FetchDescriptor<Exchange>())) == 0 else { return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []

        var parsed: [ParsedExchange] = []
        for f in files where (f.hasSuffix(".png") || f.hasSuffix(".jpg")) && !UserDefaults.standard.bool(forKey: "seedNoShots") {
            if let d = fm.contents(atPath: dir + "/" + f), let lines = try? OCRService.recognizeLines(imageData: d) {
                parsed += RevolutParser.parse(lines: lines)
            }
        }
        for p in RevolutParser.merge(parsed) where p.isComplete {
            context.insert(Exchange(date: p.date!, cnyAmount: p.cny!, jpyAmount: p.jpy!, feeJPY: p.feeJPY,
                                    quotedRate: p.quotedRate ?? 0, note: "Revolut → 支付宝", source: "screenshot"))
        }
        try? context.save()
    }

    /// 仅调试版：-testStockSync YES 模拟「两台机器各导一次同一只股票」，看同步后会不会变成两条
    @MainActor static func runStockSyncTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testStockSync") else { return }
        let cal = Calendar.current
        let day = cal.startOfDay(for: Date())
        // 本机这条是 50 股（uid A）
        let mine = Stock(code: "9531", name: "東京瓦斯", market: "JP", currency: "JPY")
        mine.shares = 50; mine.price = 7234; mine.valueJPY = 361700; mine.avgCost = 5965.54
        mine.snapshotDate = day; mine.account = ""
        context.insert(mine)
        try? context.save()
        // 另一台机器导的同一只：uid 不同、账户列是「特定」、时间稍晚
        let other = Stock(code: "9531", name: "東京瓦斯", market: "JP", currency: "JPY")
        other.shares = 50; other.price = 7234; other.valueJPY = 361700; other.avgCost = 5965.54
        other.snapshotDate = day; other.account = "特定"
        other.updatedAt = Date().addingTimeInterval(60)
        other.codeKey = "9531"
        // 造一份「对方设备」的快照
        let snap = SyncSnapshot(deviceID: "B", deviceName: "另一台",
                                exchanges: [], loans: [], repayments: [],
                                ledger: [], tombs: [], stocks: [other.dto])
        let before = (try? context.fetch(FetchDescriptor<Stock>()))?.filter { $0.code == "9531" }.count ?? -1
        _ = try? SyncStore.merge(snap, into: context)
        let after = (try? context.fetch(FetchDescriptor<Stock>()))?.filter { $0.code == "9531" } ?? []
        print("STOCKSYNC 同步前 9531=\(before) 条 → 同步后 \(after.count) 条",
              "股数=\(after.map { $0.shares }) 账户=\(after.map { $0.account.isEmpty ? "(空)" : $0.account })")
        print("STOCKSYNC \(after.count == 1 ? "✅ 收敛成一条" : "❌ 还是重复")")
        exit(0)
    }

    /// 仅调试版：-testDedupe YES 合并库里重复的持仓并打印前后条数（看真实数据能不能收敛）
    @MainActor static func runDedupeTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDedupe") else { return }
        let before = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        print("DEDUPE 前 stocks=\(before.count) 身份数=\(Set(before.map { StockIdentity.key($0) }).count)")
        let n = StockDedupe.run(context)
        let after = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        print("DEDUPE 删除=\(n) 后 stocks=\(after.count) 身份数=\(Set(after.map { StockIdentity.key($0) }).count)")
        for s in after.sorted(by: { $0.marketValueJPY > $1.marketValueJPY }) {
            print("DEDUPE   \(s.code)|key=\(s.codeKey)|acc=\(s.account)|sh=\(s.shares)|val=\(Int(s.marketValueJPY))|closed=\(s.isClosed)")
        }
        let total = StockDedupe.merged(after.filter { !$0.isClosed && $0.shares > 0 }).reduce(0.0) { $0 + $1.marketValueJPY }
        print("DEDUPE 持有中合计=\(Int(total))")
        exit(0)
    }

    /// 仅调试版：-testChartDump YES 把「总资产 / 累计盈亏 / 当日涨跌」三个数背后的数据全打出来
    /// （配合 -debugStore 用真实库的副本跑，不碰真实数据）
    @MainActor static func runChartDumpTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testChartDump") else { return }
        let stocks = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).sorted { $0.codeKey < $1.codeKey }
        print("DUMP 持仓记录 \(stocks.count) 条")
        for s in stocks {
            print("DUMP   \(s.isClosed ? "已卖" : "持有") [\(s.market)/\(s.currency)] code=\(s.code) key=\(s.codeKey)",
                  "sh=\(s.shares) avg=\(s.avgCost) px=\(s.price) prev=\(s.prevPrice) valueJPY=\(s.valueJPY) pnlJPY=\(s.pnlJPY)",
                  "→市值\(Int(s.marketValueJPY)) 成本\(Int(s.costJPY)) 盈亏\(Int(s.profitJPY)) 今日\(Int(s.dayChange))",
                  "快照日=\(Fmt.fullDay(s.snapshotDate))")
        }
        let merged = StockDedupe.merged(stocks.filter { !$0.isClosed && $0.shares > 0 })
        print("DUMP 合并后 \(merged.count) 只：市值\(Int(merged.reduce(0) { $0 + $1.marketValueJPY }))",
              "成本\(Int(merged.reduce(0) { $0 + $1.costJPY })) 盈亏\(Int(merged.reduce(0) { $0 + $1.profitJPY }))",
              "今日\(Int(merged.reduce(0) { $0 + $1.dayChange }))")

        let snaps = ((try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []).sorted { $0.date < $1.date }
        print("DUMP 快照 \(snaps.count) 条")
        for s in snaps {
            let lines = s.lines ?? []
            print("DUMP   \(StockSnapshot.dayKey(s.date)) 市值=\(Int(s.totalValueJPY)) 成本=\(Int(s.totalCostJPY))",
                  "盈亏=\(Int(s.totalPnlJPY)) 今日=\(Int(s.dayChangeJPY)) 行=\(lines.count)",
                  "行内市值和=\(Int(lines.reduce(0) { $0 + $1.valueJPY })) 行内盈亏和=\(Int(lines.reduce(0) { $0 + $1.pnlJPY }))")
        }
        for s in snaps {
            let lines = s.lines ?? []
            guard !lines.isEmpty else { continue }
            print("DUMP   └ \(StockSnapshot.dayKey(s.date)) 的行：")
            for l in lines {
                print("DUMP      \(l.codeKey)|\(l.name)|市值\(Int(l.valueJPY))|盈亏\(Int(l.pnlJPY))")
            }
        }
        let flows = ((try? context.fetch(FetchDescriptor<CashFlow>())) ?? []).sorted { $0.date < $1.date }
        print("DUMP 入金出金 \(flows.count) 笔")
        for f in flows {
            print("DUMP   \(Fmt.fullDay(f.date)) \(Int(f.amountJPY)) \(f.note) source=\(f.source) uid=\(f.uid) 改于\(Fmt.fullDay(f.updatedAt))")
        }

        if let first = snaps.first, let last = snaps.last {
            // 和界面一样：只算起点之后发生的入金 / 出金
            let inRange = flows.filter { $0.date > first.date && $0.date <= last.date }
            let dep = inRange.filter { $0.amountJPY > 0 }.reduce(0) { $0 + $1.amountJPY }
            let wd = inRange.filter { $0.amountJPY < 0 }.reduce(0) { $0 + $1.amountJPY }
            print("DUMP 首点=\(StockSnapshot.dayKey(first.date)) \(Int(first.totalValueJPY))",
                  "末点=\(StockSnapshot.dayKey(last.date)) \(Int(last.totalValueJPY))",
                  "差额=\(Int(last.totalValueJPY - first.totalValueJPY)) 入金=\(Int(dep)) 出金=\(Int(wd))",
                  "其中涨跌=\(Int(last.totalValueJPY - first.totalValueJPY - dep - wd))")
            print("DUMP 累计盈亏 tab 末值=\(Int(last.pnl))  当日涨跌 tab 末值=\(Int(last.dayChangeJPY))")
            // 快照是不是和现在库里的一致（不一致说明快照是旧数据）
            print("DUMP 快照末值 vs 现在持仓 \(Int(last.totalValueJPY)) vs \(Int(merged.reduce(0) { $0 + $1.marketValueJPY }))")
        }
        exit(0)
    }

    /// 仅调试版：-testAxis YES 打印曲线横轴会标哪几天（确认不会重复显示同一天）
    @MainActor static func runAxisTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testAxis") else { return }
        let snaps = ((try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []).sorted { $0.date < $1.date }
        let days = snaps.map(\.date)
        print("AXIS 快照 \(days.count) 天：\(days.map { StockSnapshot.dayKey($0) })")
        let unique = Set(days.map { StockSnapshot.dayKey($0) }).count
        print("AXIS 不同日期数=\(unique) → \(unique >= 2 ? "画曲线" : "显示「无数据」")")
        guard days.count > 1 else { print("AXIS 不足两天"); exit(0) }
        let want = min(4, days.count)
        var picked: [Date] = []
        for i in 0..<want {
            let idx = Int((Double(i) * Double(days.count - 1) / Double(want - 1)).rounded())
            let d = days[min(max(idx, 0), days.count - 1)]
            if !picked.contains(where: { StockSnapshot.dayKey($0) == StockSnapshot.dayKey(d) }) { picked.append(d) }
        }
        print("AXIS 横轴标：\(picked.map { StockSnapshot.dayKey($0) })  重复=\(Set(picked.map { StockSnapshot.dayKey($0) }).count != picked.count)")
        exit(0)
    }

    /// 仅调试版：-testCashSync YES 检查入金/出金能不能跟着局域网同步传过去
    @MainActor static func runCashSyncTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testCashSync") else { return }
        let cal = Calendar.current
        context.insert(CashFlow(date: cal.startOfDay(for: Date()), amountJPY: 50000, note: "测试入金"))
        context.insert(CashFlow(date: cal.startOfDay(for: Date()), amountJPY: -20000, note: "测试出金"))
        try? context.save()
        guard let snap = try? SyncStore.snapshot(context, deviceID: "A", deviceName: "测试机") else {
            print("CASHSYNC 生成快照失败"); exit(1)
        }
        print("CASHSYNC 发出去 cashFlows=\(snap.cashFlows?.count ?? -1) realized=\(snap.realizedPLs?.count ?? -1)")
        // 换个空库合并进去
        guard let url = FileManager.default.temporaryDirectory.appendingPathComponent("cashsync_target.store") as URL? else { exit(1) }
        try? FileManager.default.removeItem(at: url)
        let schema = Schema([Exchange.self, Loan.self, Repayment.self, LedgerEntry.self, LoanDraw.self, LoanDue.self,
                             Tombstone.self, Stock.self, StockSnapshot.self, StockSnapshotLine.self, Dividend.self,
                             RealizedPL.self, CashFlow.self])
        guard let target = try? ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url)) else {
            print("CASHSYNC 建库失败"); exit(1)
        }
        let ctx2 = ModelContext(target)
        let n = (try? SyncStore.merge(snap, into: ctx2)) ?? -1
        let got = (try? ctx2.fetch(FetchDescriptor<CashFlow>())) ?? []
        print("CASHSYNC 合并 changed=\(n) 对方库里 cashFlows=\(got.count) 合计=\(got.reduce(0) { $0 + $1.amountJPY })",
              "明细=\(got.map { "\($0.note)\(Int($0.amountJPY))" }.sorted())")
        exit(0)
    }

    /// 仅调试版：-testDecimal YES 检查小数输入框的解析（手机打不出「.」那个 bug）
    @MainActor static func runDecimalTest() {
        guard UserDefaults.standard.bool(forKey: "testDecimal") else { return }
        let cases = ["170.88", "170.", "170", ".5", "1,234.5", "0.", "-12.5", "", "170..8", "1,234", "abc", "170.88.9"]
        for c in cases {
            print("DEC 输入「\(c)」→ \(DecimalTextField.parse(c)) → 回显「\(DecimalTextField.show(DecimalTextField.parse(c)))」")
        }
        exit(0)
    }

    /// 仅调试版：-seedChart YES 造 10 天的持仓快照 + 2 笔入金/出金，用来看曲线长什么样
    ///
    /// ⚠️ 必须同时带 `-debugStore <名字>` 才会执行：之前漏了这个判断，
    /// 结果假快照和假入金/出金被写进了真实库（用户的真实数据里被混进 10 万入金、4 万出金）。
    @MainActor static func seedChart(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "seedChart"),
              UserDefaults.standard.string(forKey: "debugStore") != nil else { return }
        let snaps = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
        guard let base = snaps.max(by: { $0.date < $1.date }) else { return }
        let cal = Calendar.current
        // 往回补 9 天，数值做点波动
        let shape: [Double] = [0.86, 0.90, 0.885, 0.94, 0.975, 0.95, 1.02, 1.06, 1.03, 1.0]
        for (i, f) in shape.enumerated() {
            guard let d = cal.date(byAdding: .day, value: -(shape.count - 1 - i), to: base.date) else { continue }
            let day = cal.startOfDay(for: d)
            // 已有同一天的快照就复用，别插两条
            if let old = snaps.first(where: { StockSnapshot.dayKey($0.date) == StockSnapshot.dayKey(day) }) {
                old.totalValueJPY = base.totalValueJPY * f
                old.totalCostJPY = base.totalCostJPY
                old.totalPnlJPY = old.totalValueJPY - old.totalCostJPY
                old.dayChangeJPY = 1200
                continue
            }
            let s = StockSnapshot(date: day)
            s.totalValueJPY = base.totalValueJPY * f
            s.totalCostJPY = base.totalCostJPY
            s.totalPnlJPY = s.totalValueJPY - s.totalCostJPY
            s.dayChangeJPY = 1200
            context.insert(s)
        }
        if UserDefaults.standard.bool(forKey: "seedChartFlow") {
            if let d1 = cal.date(byAdding: .day, value: -6, to: base.date) {
                context.insert(CashFlow(date: cal.startOfDay(for: d1), amountJPY: 100000, note: "追加入金"))
            }
            if let d2 = cal.date(byAdding: .day, value: -3, to: base.date) {
                context.insert(CashFlow(date: cal.startOfDay(for: d2), amountJPY: -40000, note: "取出来用"))
            }
        }
        try? context.save()
    }

    /// 仅调试版：-testBackupOut <路径> 把当前数据导出成备份文件；-testRestoreIn <路径> 从备份恢复。做完打印条数并退出
    @MainActor static func runBackupTest(context: ModelContext) {
        let ud = UserDefaults.standard
        if let out = ud.string(forKey: "testBackupOut") {
            try? Backup.export(context).write(to: URL(fileURLWithPath: out))
            print("BACKUP exported")
            exit(0)
        }
        if let inp = ud.string(forKey: "testRestoreIn"), let d = FileManager.default.contents(atPath: inp) {
            let n = (try? Backup.restore(d, into: context)) ?? -1
            let c = (try? context.fetchCount(FetchDescriptor<LedgerEntry>())) ?? -1
            let x = (try? context.fetchCount(FetchDescriptor<Exchange>())) ?? -1
            print("BACKUP restored changed=\(n) ledger=\(c) exchanges=\(x)")
            let again = (try? Backup.restore(d, into: context)) ?? -1
            print("BACKUP restore-again changed=\(again)")
            exit(0)
        }
    }

    /// 同一天、同一个借款的还款分组（和「按月」页面一样）
    static func monthGroups(_ items: [Repayment]) -> [(items: [Repayment], total: Double)] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [Repayment]] = [:]
        for r in items.sorted(by: { $0.date < $1.date }) {
            let c = cal.dateComponents([.year, .month, .day], from: r.date)
            let key = String(format: "%04d-%02d-%02d|%@", c.year!, c.month!, c.day!, r.loan?.uid ?? "-")
            if map[key] == nil { order.append(key); map[key] = [] }
            map[key]!.append(r)
        }
        return order.map { k in (map[k]!, map[k]!.reduce(0) { $0 + $1.amountCNY }) }
    }

    /// 仅调试版：-shotCards <输出目录> 把几张统计卡片直接渲染成 PNG（不用截图权限，检查横向对齐用）
    @MainActor static func runCardShot(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let out = ud.string(forKey: "shotCards") else { return }
        func write<V: View>(_ name: String, _ v: V) {
            let r = ImageRenderer(content: v.padding(16).frame(width: 720).background(Color(white: 0.99)))
            r.scale = 2
            #if os(macOS)
            guard let img = r.nsImage, let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
                print("CARDSHOT fail \(name)"); return
            }
            #else
            guard let img = r.uiImage, let png = img.pngData() else { print("CARDSHOT fail \(name)"); return }
            #endif
            try? png.write(to: URL(fileURLWithPath: out + "/" + name + ".png"))
            print("CARDSHOT \(name)")
        }
        let ex = (try? context.fetch(FetchDescriptor<Exchange>())) ?? []
        let rp = (try? context.fetch(FetchDescriptor<Repayment>())) ?? []
        let en = (try? context.fetch(FetchDescriptor<LedgerEntry>())) ?? []
        let months = Stats.monthly(exchanges: ex, repayments: rp, entries: en)
        let cal = Calendar.current
        let thisYear = cal.component(.year, from: Date())
        let cur = Stats.monthStart(Date())
        let curM = months.first { $0.month == cur } ?? MonthSummary(month: cur)
        let yItems = months.filter { cal.component(.year, from: $0.month) == thisYear }
        let ys = YearSummary(year: thisYear, months: yItems)
        write("year", YearCard(y: ys))
        write("month", MonthCard(s: curM))
        // 概览顶部股票 + 本月那种三格并排
        if let s = (try? context.fetch(FetchDescriptor<Stock>()))?.filter({ !$0.isClosed && $0.shares > 0 }), !s.isEmpty {
            let jp = s.filter { $0.currency != "USD" }
            let value = jp.reduce(0) { $0 + $1.marketValueNative }
            let profit = jp.reduce(0) { $0 + $1.profitNative }
            let cost = jp.reduce(0) { $0 + $1.costNative }
            let today = jp.reduce(0) { $0 + $1.dayChangeNative }
            let latest = s.map(\.snapshotDate).max() ?? Date()
            write("stock", VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "持仓总额", value: Fmt.jpy(value), sub: L("%lld 只 · %@", s.count, Fmt.monthDay(latest)))
                    StatCell(title: "累计盈亏", value: Fmt.signedYen(profit), sub: Fmt.pct(cost > 0 ? profit / cost : 0))
                }
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "今日", value: Fmt.signedYen(today), sub: nil)
                    StatCell(title: "今年配当", value: Fmt.jpy(0), sub: L("税后"))
                }
            })
        }
        write("three", HStack(alignment: .top) {
            StatCell(title: "兑换得到", value: Fmt.cny(curM.exchangeCNY), sub: curM.exchangeCNY > 0 ? L("平均 %@", Fmt.rate(curM.avgRate)) : nil)
            StatCell(title: "还款", value: Fmt.cny(curM.repaidCNY))
            StatCell(title: "支出", value: Fmt.yen(curM.expenseJPY))
        })
        exit(0)
    }

    /// 仅调试版：-testCbe <截图目录> 用中银E贷的解析器跑一遍真实截图，打印每笔数字
    @MainActor static func runCbeTest(context: ModelContext) {        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testCbe") else { return }
        // -cbeLog <文件>：把日志同时写进文件（Mac 上直接运行抓不到 stdout）
        let logFile = ud.string(forKey: "cbeLog")
        func say(_ s: String) {
            print(s)
            guard let logFile else { return }
            let line = s + "\n"
            if let h = FileHandle(forWritingAtPath: logFile) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
            } else {
                try? line.write(toFile: logFile, atomically: true, encoding: .utf8)
            }
        }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var results: [LoanCbeResult] = []
        var skipped: [String] = []
        for f in files where f.hasSuffix(".png") || f.hasSuffix(".jpg") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: data, languages: OCRService.chinese) else {
                skipped.append(f); continue
            }
            if ud.bool(forKey: "testCbeLines"), lines.contains(where: { $0.contains("还款记录") }),
               lines.contains(where: { $0.contains("2026/10") }) {
                say("CBE replines \(f):")
                for l in lines.prefix(20) { say("   |" + l) }
            }
            if ud.bool(forKey: "testCbeLines"), lines.contains(where: { $0.contains("还款计划") }),
               lines.contains(where: { $0.contains("共11期") }) {
                say("CBE lines \(f):")
                for l in lines { say("   |" + l) }
            }
            if let r = LoanCbeParser.parse(lines: lines) {
                results.append(r)
                if ud.bool(forKey: "testCbeLines"), !r.repayPages.isEmpty {
                    say("CBE repfile \(f): \(r.repayPages.first?.count ?? 0) 条 " + (r.repayPages.first ?? []).map { Fmt.monthDay($0.date) }.joined(separator: ","))
                }
            } else {
                skipped.append(f)
                if ud.bool(forKey: "testCbeVerbose") {
                    say("CBE skip \(f): " + lines.prefix(6).joined(separator: " / "))
                }
            }
        }
        let m = LoanCbeParser.merge(results)
        say("CBE files=\(files.count) parsed=\(results.count) skipped=\(skipped.count) declared=\(m.declaredCount.map(String.init) ?? "-") pages=\(Dictionary(grouping: m.pages, by: { $0 }).mapValues(\.count))")
        for d in m.draws {
            say(String(format: "CBE draw %@ 金额=%.2f 未还本金=%.2f 率=%.2f%% 期=%d 方式=%@ 本期日=%@ 本期息=%@ 本期应还=%@ 到期=%@ 剩期=%@ 剩息=%@ 已还期=%@",
                         Fmt.fullDay(d.drawDate), d.amount, d.principalLeft, d.rate, d.termMonths,
                         RepayMethod(rawValue: d.method)?.title ?? "?",
                         d.dueDate.map { Fmt.fullDay($0) } ?? "-",
                         d.periodInterest.map { String(format: "%.2f", $0) } ?? "-",
                         d.periodAmount.map { String(format: "%.2f", $0) } ?? "-",
                         d.maturityDate.map { Fmt.fullDay($0) } ?? "-",
                         d.periodsLeft.map(String.init) ?? "-",
                         d.interestLeft.map { String(format: "%.2f", $0) } ?? "-",
                         d.paidPeriods.map(String.init) ?? "-"))
        }
        for d in m.draws {
            if let i = m.draws.firstIndex(where: { $0.drawDate == d.drawDate && $0.amount == d.amount }),
               let rs = m.repaysByDraw[i] {
                let sum = rs.reduce(0) { $0 + $1.amount }
                say(String(format: "CBE 笔 %@ 已还 %d 条 合计=%.2f 本金=%.2f 利息=%.2f 期=%@",
                             Fmt.fullDay(d.drawDate), rs.count, sum,
                             rs.reduce(0) { $0 + max(0, $1.principal) },
                             rs.reduce(0) { $0 + max(0, $1.interest) },
                             rs.map { "\($0.index)" }.joined(separator: ",")))
            }
        }
        let interest = m.repays.reduce(0) { $0 + max(0, $1.interest) }
        let principal = m.repays.reduce(0) { $0 + max(0, $1.principal) }
        say(String(format: "CBE repays=%d 已还合计=%.2f 本金=%.2f 利息=%.2f", m.repays.count,
                     m.repays.reduce(0) { $0 + $1.amount }, principal, interest))
        for p in m.plans {
            say("CBE plan 方式=\(RepayMethod(rawValue: p.method)?.title ?? "?") 共\(p.items.count)期 期号=\(p.items.map(\.index)) 首期=\(Fmt.fullDay(p.items.first!.date)) 首息=\(String(format: "%.2f", p.items.first!.interest)) 息合计=\(String(format: "%.2f", p.items.reduce(0) { $0 + $1.interest })) 末期金额=\(String(format: "%.2f", p.items.last!.amount)) 末期日=\(Fmt.fullDay(p.items.last!.date))")
        }
        let leftPrincipal = m.draws.reduce(0) { $0 + $1.principalLeft }
        let leftInterest = m.draws.reduce(0) { $0 + ($1.interestLeft ?? 0) }
        say(String(format: "CBE 合计 借入=%.2f 未还本金=%.2f 剩余利息=%.2f 还剩=%.2f 累计已付利息=%.2f",
                     m.draws.reduce(0) { $0 + $1.amount }, leftPrincipal, leftInterest,
                     leftPrincipal + leftInterest, interest))

        // 直接存进库里，验证一遍全通路的统计
        if ud.bool(forKey: "testCbeSave") {
            LoanImportView.commitCbe(context: context, loan: nil, newName: "中银E贷", cbe: m)
            let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
            for l in loans where l.name == "中银E贷" {
                say(String(format: "CBE saved 借入=%.2f 已还=%.2f 还剩=%.2f 已付利息=%@ 估算利息=%@ 本月应还=%.2f 还款日=%d",
                             l.borrowedCNY, l.paidCNY, l.remainingCNY,
                             l.cumulativeInterest.map { String(format: "%.2f", $0) } ?? "-",
                             l.interestEstimate.map { String(format: "%.2f", $0) } ?? "-",
                             l.monthlyCNY, l.dueDay))
                say("CBE saved 明细=\((l.draws ?? []).count) 还款=\((l.repayments ?? []).count) 方式=\(l.repayMethod.title)")
                for d in (l.draws ?? []).sorted(by: { $0.date < $1.date }) {
                    say(String(format: "CBE saved 笔 %@ 金额=%.2f 本金剩=%.2f 剩余利息=%@ 还欠=%@",
                                 Fmt.fullDay(d.date), d.amountCNY, d.principalLeftCNY,
                                 d.interestLeft.map { String(format: "%.2f", $0) } ?? "-",
                                 String(format: "%.2f", d.owedCNY)))
                }
            }
            // 存完留在界面上看（配合 -openLoans 截图检查）
            if ud.bool(forKey: "testCbeStay") { return }
        }
        exit(0)
    }

    /// 仅调试版：-dumpVerdict YES 打印助理页每张卡算出来的建议文字（检查有没有少行）
    @MainActor static func runVerdictDump() {
        guard UserDefaults.standard.bool(forKey: "dumpVerdict") else { return }
        let ids = (UserDefaults.standard.string(forKey: "watchSymbols") ?? "cnyJpy").split(separator: ",").map(String.init)
        for id in ids {
            let pts = MarketService.cached(id)
            let v = MarketVerdict.make(points: pts, lowerIsBetter: true)
            print("VERDICT \(id) points=\(pts.count) headline=\(v.headline) details=\(v.details.count)")
            for (i, d) in v.details.enumerated() { print("VERDICT  \(i): \(d)") }
        }
        exit(0)
    }

    /// 仅调试版：-testCard <截图目录> 用信用卡解析器跑一遍真实截图（云闪付 / 支付宝 / 微信），    /// -testCardSave YES 直接存进库里（配合 -openLoans 截图检查）
    @MainActor static func runCardTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testCard") else { return }
        let logFile = ud.string(forKey: "cbeLog")
        func say(_ s: String) {
            print(s)
            guard let logFile else { return }
            let line = s + "\n"
            if let h = FileHandle(forWritingAtPath: logFile) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
            } else {
                try? line.write(toFile: logFile, atomically: true, encoding: .utf8)
            }
        }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var all: [CreditCardParser.Card] = []
        for (n, f) in files.enumerated() where f.hasSuffix(".png") || f.hasSuffix(".jpg") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: data, languages: OCRService.chinese) else { continue }
            if ud.bool(forKey: "testCardLines") {
                say("CARD lines \(f):")
                for l in lines { say("   |" + l) }
            }
            let cards = CreditCardParser.parse(lines: lines, page: n)
            for c in cards { say("CARD \(f) → \(c.title) 应还=\(String(format: "%.2f", c.amountCNY)) 到期=\(c.dueDate.map { Fmt.fullDay($0) } ?? "-") 最低=\(String(format: "%.2f", c.minimumCNY))") }
            all += cards
        }
        let merged = CreditCardParser.merge(all)
        say("CARD files=\(files.count) 认到 \(all.count) 张（去重后 \(merged.count) 张）")
        for c in merged {
            say(String(format: "CARD 卡 %@ 应还=%.2f 到期=%@ 最低=%@", c.title, c.amountCNY,
                         c.dueDate.map { Fmt.fullDay($0) } ?? "-",
                         c.minimumCNY >= 0 ? String(format: "%.2f", c.minimumCNY) : "-"))
        }
        if ud.bool(forKey: "testCardSave") {
            let saved = CreditCardImportView.commit(context: context, cards: merged.filter(\.isUsable))
            say("CARD saved 新增 \(saved.0) 张、更新 \(saved.1) 张")
            let now = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
            for c in now.sorted(by: { $0.dueDate < $1.dueDate }) {
                say(String(format: "CARD saved %@ 应还=%.2f 到期=%@ 还剩%d天", c.title, c.amountCNY, Fmt.fullDay(c.dueDate), c.daysLeft))
            }
            if ud.bool(forKey: "testCardStay") { return }
        }
        exit(0)
    }

    /// 仅调试版：-testLoanLink YES 验证「改一笔 → 全 App 跟着变」
    /// 用单独的空数据库跑：-debugStore lnk -testLoanLink YES
    @MainActor static func runLoanLinkTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testLoanLink") else { return }
        let l = Loan(name: "测试贷", principalCNY: 0)
        context.insert(l)
        let a = LoanDraw(date: Date(), amountCNY: 30_000, loan: l)
        a.method = "等额本息"; a.annualRate = 9.5; a.termMonths = 24; a.paidPeriods = 11; a.periodsLeft = 13
        a.principalLeftCNY = 17_000
        context.insert(a)
        let b = LoanDraw(date: Date().addingTimeInterval(-86400 * 30), amountCNY: 10_000, loan: l)
        b.method = "等额本息"; b.annualRate = 9.5; b.termMonths = 24; b.paidPeriods = 11; b.periodsLeft = 13
        b.principalLeftCNY = 5_700
        context.insert(b)
        try? context.save()
        func dump(_ tag: String) {
            let p = l.drawsPrincipalTotal, i = l.drawsInterestTotal
            print("LINK \(tag) 还剩=\(l.remainingCNY) 剩余本金格=\(l.remainingCNY) 未还本金=\(l.principalLeftNow ?? -1) 剩余利息=\(i) 估算利息=\(l.interestEstimate ?? -1) 累计已付利息=\(l.cumulativeInterest ?? -1) 本金合计=\(p)")
        }
        dump("初始")
        // 改第一笔的未还本金（相当于在编辑页改「还欠」）
        a.principalLeftCNY -= 1_000
        try? context.save()
        dump("第一笔本金-1000")
        // 改第二笔的剩余利息（手工覆盖）
        b.interestLeftCNY = 500
        try? context.save()
        dump("第二笔利息改500")
        // 把第一笔标成已还清
        a.status = 1; a.principalLeftCNY = 0; a.interestLeftCNY = 0
        try? context.save()
        dump("第一笔已还清")
        print("LINK 在还笔数=\(l.activeDraws.count) 各笔: " + l.drawOwedRows.map { "\($0.principal)+\($0.interest)=\($0.owed)" }.joined(separator: " | "))
        exit(0)
    }

    /// 仅调试版：-testMonthlyPlan YES 造几种「没有逐期计划」的借款/信用卡，确认每月要还都会自动包含
    @MainActor static func runMonthlyPlanTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testMonthlyPlan") else { return }
        // 1) 只有「每月 28 号还 3,000」、没有任何还款计划的（模拟以后新加的固定每月还款）
        let a = Loan(name: "测试-固定每月", principalCNY: 12000)
        a.monthlyCNY = 3000; a.dueDay = 28; a.uid = UUID().uuidString
        context.insert(a)
        // 2) 只有剩余本金 + 利率，连「每月还多少」都没填
        let b = Loan(name: "测试-只有利率", principalCNY: 60000)
        b.annualRate = 12; b.dueDay = 10; b.remainingMonths = 20; b.method = RepayMethod.annuity.rawValue
        b.balancePrincipal = 60000; b.balanceCNY = 60000; b.balanceDate = Date()
        b.uid = UUID().uuidString
        context.insert(b)
        // 3) 先息后本、只有利率
        let c = Loan(name: "测试-先息后本", principalCNY: 100000)
        c.annualRate = 6; c.dueDay = 15; c.method = RepayMethod.interestOnly.rawValue
        c.balancePrincipal = 100000; c.balanceCNY = 101000; c.balanceDate = Date()
        c.uid = UUID().uuidString
        context.insert(c)
        // 4) 信用卡
        let card = CreditCard(bank: "测试银行", last4: "9999", amountCNY: 1234.56)
        card.dueDate = Calendar.current.date(byAdding: .day, value: 10, to: Date()) ?? Date()
        context.insert(card)
        try? context.save()
        let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        let cards = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
        for l in loans where l.name.hasPrefix("测试-") {
            print("PLAN \(l.name) 每月估算=\(l.monthlyEstimateCNY) 日=\(l.dueDay) 还剩=\(l.remainingCNY)")
        }
        for m in UpcomingMonthsSection.plan(loans, cards: cards) {
            print("PLAN 月份 \(Fmt.month(m.month)) 合计=\(m.total)")
            for it in m.items { print("PLAN   - \(it.name) \(Fmt.day(it.date)) \(it.amount)\(it.estimated ? " 估算" : "")\(it.isCard ? " 卡" : "")") }
        }
        exit(0)
    }

    /// 仅调试版：-testPlanDump YES 不造数据，直接打印现有数据的「接下来每月要还」和「按月份」本月合计（核对固定支出 / 信用卡）
    @MainActor static func runPlanDump(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testPlanDump") else { return }
        let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        let cards = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
        for l in loans where l.isFixed { print("DUMP 固定 \(l.name) 每月=\(l.monthlyCNY) 日=\(l.dueDay) 已交=\(l.paidCNY) 本月已交=\(l.paidThisMonth())") }
        for m in UpcomingMonthsSection.plan(loans, cards: cards, months: 2) {
            print("DUMP 月份 \(Fmt.month(m.month)) 合计=\(m.total)")
            for it in m.items { print("DUMP   - \(it.name) \(Fmt.day(it.date)) \(it.amount)\(it.paid ? " 已还" : "")\(it.estimated ? " 估算" : "")\(it.unconfirmed ? " 待确认" : "")\(it.isCard ? " 卡" : "")") }
        }
        let reps = (try? context.fetch(FetchDescriptor<Repayment>())) ?? []
        let cps = (try? context.fetch(FetchDescriptor<CardPayment>())) ?? []
        if let b = RepaymentsByMonthPage.historyBlocks(reps, cards: cps).first {
            print("DUMP 按月份 \(Fmt.month(b.month)) 合计=\(b.total) 笔数=\(b.count)")
            for e in b.entries {
                switch e.kind {
                case .group(let g): print("DUMP   - \(g.items[0].loan?.name ?? "-") \(g.total)")
                case .card(let p): print("DUMP   - 卡 \(p.bank) \(p.amountCNY)")
                }
            }
        }
        exit(0)
    }

    /// 仅调试版：-testLoanSummary YES 打印每笔借款的汇总数字（截图看不到时用文字核对）
    @MainActor static func runLoanSummary(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testLoanSummary") else { return }
        let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        for l in loans {
            let active = (l.draws ?? []).filter { !$0.isPaidOff }
            let closed = (l.draws ?? []).filter(\.isPaidOff)
            let monthDues = (l.dues ?? []).filter { Calendar.current.isDate($0.date, equalTo: Date(), toGranularity: .month) }
            print("SUMMARY \(l.name) 借入=\(l.borrowedCNY) 已还=\(l.paidCNY) 还剩=\(l.remainingCNY) 剩余本金=\(String(describing: l.principalLeftNow)) 本期息=\(String(describing: l.currentPeriodInterest)) 累计息=\(String(describing: l.cumulativeInterest))")
            print("SUMMARY \(l.name) 在还\(active.count)笔 已清\(closed.count)笔 本月计划=\(monthDues.reduce(0) { $0 + $1.amountCNY }) 每月=\(l.monthlyCNY) 日=\(l.dueDay) method=\(l.method) 下次=\(String(describing: l.nextDueDate())) 下次金额=\(l.dueAmount())")
            print("SUMMARY \(l.name) 计划\(l.dues?.count ?? 0)条 未来\(l.upcomingDues().count)条 剩期=\(l.remainingMonths) 已还期=\(String(describing: l.paidPeriods)) 关闭=\(l.isClosed) 每月估算=\(l.monthlyEstimateCNY)")
            for d in active.prefix(6) {
                print("SUMMARY   \(l.name) 在还 \(Fmt.fullDay(d.date)) 借\(d.amountCNY) 总期=\(d.termMonths) 已还期=\(d.paidPeriods) 剩期=\(d.periodsLeft) 方式=\(d.method) 率=\(d.annualRate) 剩本金=\(d.principalLeftCNY) 还欠=\(d.owedCNY)")
            }
            // 统一口径后的每笔：未还本金 + 剩余需支付利息（估算） = 还欠
            for row in l.drawOwedRows {
                let d = row.draw
                print("SUMMARY   ○ \(l.name) \(Fmt.fullDay(d.date)) 未还本金=\(row.principal) 剩余利息估=\(row.interest) 还欠=\(row.owed) 率=\(String(describing: d.monthlyRateEstimate)) 剩期=\(String(describing: d.periodsRemaining))")
            }
            print("SUMMARY ○ \(l.name) 明细合计 未还本金=\(l.drawsPrincipalTotal) 剩余利息估=\(l.drawsInterestTotal) 还欠=\(l.drawsOwedTotal) 剩余需付利息=\(String(describing: l.interestLeftEstimate)) 估算利息=\(String(describing: l.interestEstimate))")
        }
        let reps = (try? context.fetch(FetchDescriptor<Repayment>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        let byMonth = Dictionary(grouping: reps) { Stats.monthStart($0.date) }.sorted { $0.key > $1.key }
        for (m, items) in byMonth.prefix(3) {
            print("SUMMARY 月份 \(Fmt.month(m)) 原始\(items.count)笔 合计\(items.reduce(0) { $0 + $1.amountCNY })")
            for g in monthGroups(items) {
                print("SUMMARY   分组 \(g.items.first?.loan?.name ?? "-") \(Fmt.day(g.items[0].date)) 笔数=\(g.items.count) 合计=\(g.total)")
            }
        }
        for m in UpcomingMonthsSection.plan(loans) {
            print("SUMMARY 接下来 \(Fmt.month(m.month)) 合计=\(m.total)")
            for it in m.items { print("SUMMARY   - \(it.name) \(Fmt.day(it.date)) \(it.amount)\(it.paidOff ? " 已还清" : "")\(it.isCard ? " 卡" : "")\(it.estimated ? " 估算" : "")\(it.paid ? " 已还" : "")") }
        }
        // 「按月份」页的数据准备耗时（Mac 上切换卡顿的话这里是线索）
        let t0 = Date()
        let cardList = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
        let plan = UpcomingMonthsSection.plan(loans, cards: cardList)
        let blocks = RepaymentsByMonthPage.historyBlocks(reps)
        print("PERF 按月份预计算 \(String(format: "%.1f", Date().timeIntervalSince(t0) * 1000)) ms 计划月=\(plan.count) 历史月=\(blocks.count) 记录=\(reps.count)")
        for b in blocks.prefix(4) {
            print("MONTH \(Fmt.month(b.month)) 合计=\(b.total) 笔=\(b.count) 组=\(b.groups.count)")
            for g in b.groups.prefix(4) { print("MONTH   - \(g.items.first?.loan?.name ?? "-") \(Fmt.day(g.items[0].date)) \(g.total)×\(g.items.count)") }
        }
        for m in plan.prefix(2) {
            print("MONTH 计划 \(Fmt.month(m.month)) 合计=\(m.total)")
            for it in m.items { print("MONTH   - \(it.name) \(Fmt.day(it.date)) \(it.amount)\(it.paid ? " 已还" : "")\(it.estimated ? " 估算" : "")") }
        }
        exit(0)
    }

    /// 仅调试版：-testLoanImport <文件夹> -testLoanName <平台名>：识别文件夹里的截图并导入（导两次验证不重复），打印结果后退出
    @MainActor static func runLoanImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testLoanImport") else { return }
        let name = ud.string(forKey: "testLoanName") ?? "测试平台"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var results: [LoanScreenResult] = []
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { continue }
            let r = LoanScreenParser.parse(lines: lines)
            results.append(r)
            print("LOANTEST file \(f) lines=\(lines.count) draws=\(r.draws.count) reps=\(r.repays.count) dues=\(r.dues.count)")
        }
        print("LOANTEST files=\(files.count)")
        let merged = LoanScreenParser.merge(results)
        print("LOANTEST merged draws=\(merged.draws.count) active=\(merged.draws.filter { $0.status != 1 }.count)",
              "reps=\(merged.repays.count) dues=\(merged.dues.count) details=\(merged.details.count)",
              "bal=\(merged.balanceTotal ?? -1) principal=\(merged.balancePrincipal ?? -1)")
        for d in merged.draws.filter({ $0.status != 1 }) {
            print("LOANTEST active draw", Fmt.fullDay(d.date), d.amount, d.method, "left=\(d.periodsLeft ?? -1)")
        }
        for d in merged.dues {
            print("LOANTEST due", Fmt.fullDay(d.date), d.amount, "本金=\(d.principalPart) 息=\(d.interestPart)")
        }
        if UserDefaults.standard.bool(forKey: "testLoanDump") {
            for d in merged.draws { print("LOANTEST dumpdraw \(LoanScreenParser.key(d.date, 0)) \(d.amount) \(d.status ?? -1)") }
            for p in merged.repays { print("LOANTEST dumprep \(LoanScreenParser.key(p.date, 0)) \(p.amount)") }
        }
        for round in 1...2 {
            let loan = (try? context.fetch(FetchDescriptor<Loan>()))?.first { $0.name == name }
            let (d, r, u) = LoanImportView.rows(from: merged)
            LoanImportView.commit(context: context, loan: loan, newName: name, merged: merged, draws: d, repays: r, dues: u)
            let l = (try? context.fetch(FetchDescriptor<Loan>()))!.first { $0.name == name }!
            print("LOANTEST round\(round) draws=\(l.draws?.count ?? 0) reps=\(l.repayments?.count ?? 0) dues=\(l.dues?.count ?? 0)",
                  "borrowed=\(l.borrowedCNY) paid=\(l.paidCNY) remaining=\(l.remainingCNY) interest=\(l.interestEstimate ?? -1)",
                  "dueDay=\(l.dueDay) monthly=\(l.monthlyCNY) closed=\(l.isClosed) next=\(String(describing: l.nextDueDate())) nextAmt=\(l.dueAmount())")
        }
        let all = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        for m in UpcomingMonthsSection.plan(all) { print("LOANTEST month", Fmt.month(m.month), m.total) }
        if ud.bool(forKey: "testLoanExit") { exit(0) }
    }

    /// 仅调试版：-testBankImport <截图目录> 用房贷截图跑一遍导入，打印结果后退出（-testBankName 指定平台名）
    @MainActor static func runBankImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testBankImport") else { return }
        let name = ud.string(forKey: "testBankName") ?? "房贷"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var banks: [LoanBankResult] = []
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { continue }
            let b = LoanBankParser.parse(lines: lines)
            if !b.isEmpty { banks.append(b) }
            print("BANKTEST file \(f) inst=\(b.installments.count) paid=\(b.installments.filter(\.paid).count)")
        }
        guard let bank = LoanBankParser.merge(banks) else { print("BANKTEST no result"); exit(1) }
        print("BANKTEST merged amount=\(bank.loanAmount ?? -1) term=\(bank.termMonths ?? -1) remain=\(bank.remainingMonths ?? -1)",
              "rate=\(bank.rate ?? -1) pay=\(bank.payment ?? -1) principal=\(bank.remainingPrincipal ?? -1) method=\(bank.method ?? -1)",
              "closed=\(bank.closed) paidTotal=\(bank.paidTotal ?? -1) paidPeriods=\(bank.paidPeriods ?? -1)")
        print("BANKTEST paid rows=\(bank.paidInstallments.count) sum=\(bank.paidInstallments.reduce(0) { $0 + ($1.amount ?? 0) })",
              "interest=\(bank.paidInstallments.reduce(0) { $0 + ($1.interest ?? 0) })")
        let plan = LoanSchedule.generate(principal: bank.remainingPrincipal ?? 0, annualRate: bank.rate ?? 0,
                                         months: bank.remainingMonths ?? 0, method: bank.method ?? 1,
                                         firstDate: bank.nextDate ?? Date(), payment: bank.payment)
        print("BANKTEST plan periods=\(plan.count) interest=\(plan.reduce(0) { $0 + $1.interest })")
        for round in 1...2 {
            let loan = (try? context.fetch(FetchDescriptor<Loan>()))?.first { $0.name == name }
            LoanImportView.commitBank(context: context, loan: loan, newName: name, bank: bank, includePaid: true, plan: plan)
            let l = (try? context.fetch(FetchDescriptor<Loan>()))!.first { $0.name == name }!
            print("BANKTEST round\(round) borrowed=\(l.borrowedCNY) paid=\(l.paidCNY) remaining=\(l.remainingCNY)",
                  "paidInterest=\(l.paidInterest) futureInterest=\(l.futureInterest) dues=\(l.dues?.count ?? 0)",
                  "term=\(l.termMonths) remainMonths=\(l.remainingMonths) monthly=\(l.monthlyCNY) dueDay=\(l.dueDay)",
                  "closed=\(l.isClosed) progress=\(l.progress) reps=\(l.repayments?.count ?? 0)",
                  "interestEstimate=\(l.interestEstimate ?? -1) next=\(String(describing: l.nextDueDate())) nextAmt=\(l.dueAmount())")
        }
        let all = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        // 真实库上跑时加 -testBankNoAuto YES：跳过"+70天自动记账"（那会给其它借款插未来记录）
        if !ud.bool(forKey: "testBankNoAuto") {
        let later = Calendar.current.date(byAdding: .day, value: 70, to: Date())!
        let n1 = LoanAutoRecord.run(loans: all, context: context, now: later)
        let n2 = LoanAutoRecord.run(loans: all, context: context, now: later)
        let l = all.first { $0.name == name }!
        print("BANKTEST auto +70天 记了\(n1) 笔，再跑一次\(n2) 笔；paid=\(l.paidCNY) remaining=\(l.remainingCNY) paidInterest=\(l.paidInterest)")
        }
        if ud.bool(forKey: "testLoanExit") { exit(0) }
    }

    /// 仅调试版：-testStockImport <截图目录> 用券商截图跑一遍识别和保存，打印汇总后退出
    @MainActor static func runStockImportTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testStockImport") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        var parsedRows: [StockScreenParser.Row] = []
        var parsedDivs: [StockScreenParser.DividendRow] = []
        var gotDate: Date?
        var gotFX: Double?
        var fxFromRows = false
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { print("STOCKTEST skip \(f)"); continue }
            let r = StockScreenParser.parse(got.items, imageSize: got.size)
            print("STOCKTEST file \(f) lines=\(got.items.count) rows=\(r.rows.count) divs=\(r.dividends.count) date=\(String(describing: r.date)) fx=\(String(describing: r.fxRate)) divPrice=\(String(describing: r.dividendPrice))")
            for row in r.rows {
                print("STOCKTEST   raw \(f) \(row.code) \(row.name) \(row.market) sh=\(row.shares) px=\(row.price) \(row.currency) val=\(row.valueJPY) pnl=\(row.pnlJPY) 反推fx=\(row.currency == "USD" && row.valueJPY > 0 && row.price > 0 && row.shares > 0 ? row.valueJPY / (row.price * row.shares) : 0)")
            }
            if gotDate == nil { gotDate = r.date }
            let rowFx = r.rows.filter { $0.currency == "USD" && $0.valueJPY > 0 && $0.price > 0 && $0.shares > 0 }
                .map { $0.valueJPY / ($0.price * $0.shares) }.filter { (80...250).contains($0) }
            if !rowFx.isEmpty {
                if !fxFromRows { gotFX = rowFx.reduce(0, +) / Double(rowFx.count); fxFromRows = true }
            } else if gotFX == nil, !fxFromRows, let fx = r.fxRate { gotFX = fx }
            parsedRows += r.rows
            parsedDivs += r.dividends
        }
        print("STOCKTEST files=\(files.count) rows=\(parsedRows.count) divs=\(parsedDivs.count) fx=\(String(describing: gotFX))")
        let day = gotDate ?? Calendar.current.startOfDay(for: Date())
        let existing = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        let rows = StockImportView.makeRows(parsedRows, existing: existing, snapshotDate: day)
        print("STOCKTEST merged rows=\(rows.count)")
        for r in rows {
            print("STOCKTEST row \(r.code) \(r.name) \(r.market) \(r.account) sh=\(r.shares) cost=\(r.avgCost) px=\(r.price) \(r.currency)",
                  "val=\(r.valueJPY) pnl=\(r.pnlJPY) prev=\(r.prevPrice) → 自算市值 \(Fmt.jpy(r.value(fx: gotFX ?? 160))) 盈亏 \(r.profit(fx: gotFX ?? 160))")
        }
        let divPrice = parsedDivs.isEmpty ? nil : 2216.0   // 和界面一样：配当页顶上的「現在値」
        let divs = parsedDivs.map { d -> StockImportView.DivState in
            var s = StockImportView.DivState()
            s.recordDate = d.recordDate; s.perShare = d.perShare; s.payDate = d.payDate; s.confirmed = d.confirmed
            let match = rows.filter { divPrice == nil || abs($0.price - (divPrice ?? 0)) < 1 }.first ?? rows.first
            s.codeKey = match?.codeKey ?? ""
            s.stockName = match?.name ?? "?"
            s.shares = match?.shares ?? 0
            return s
        }
        for d in divs { print("STOCKTEST div \(Fmt.fullDay(d.recordDate)) per=\(d.perShare) pay=\(String(describing: d.payDate)) confirmed=\(d.confirmed)") }
        for round in 1...2 {
            // 第二轮：重新解析一遍，看看「没变化」判定对不对（应该全部取消勾选）
            if round == 2 {
                let again = StockImportView.makeRows(parsedRows,
                    existing: (try? context.fetch(FetchDescriptor<Stock>())) ?? [], snapshotDate: day)
                let same = again.filter { $0.state == .same }.count
                let changed = again.filter { $0.state == .changed }.count
                let fresh = again.filter { $0.state == .new }.count
                print("STOCKTEST 第二次解析：没变化=\(same) 有变化=\(changed) 新增=\(fresh) 已勾选=\(again.filter(\.include).count)")
                for r in again where r.state != .same { print("STOCKTEST   非没变化 \(r.name) \(r.state) \(r.changeNote)") }
                // 模拟：库里股数被改过 / 有一只已经卖掉不在截图里（只在 -testStockDiff 时做）
                if UserDefaults.standard.bool(forKey: "testStockDiff"), let target = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).first(where: { $0.code == "9531" }) {
                    target.shares = 60
                }
                if UserDefaults.standard.bool(forKey: "testStockDiff") {
                    let ghost = Stock(code: "9999", name: "已经卖掉的股票", market: "JP", currency: "JPY")
                    ghost.shares = 100; ghost.price = 1000; ghost.avgCost = 900
                    ghost.snapshotDate = Calendar.current.date(byAdding: .day, value: -1, to: day) ?? day
                    context.insert(ghost)
                    try? context.save()
                }
                let changed2 = StockImportView.makeRows(parsedRows,
                    existing: (try? context.fetch(FetchDescriptor<Stock>())) ?? [], snapshotDate: day)
                for r in changed2 where r.state == .changed {
                    print("STOCKTEST 改动识别 \(r.name) → \(r.changeNote) 已勾选=\(r.include)")
                }
                let seen = Set(changed2.map(\.codeKey))
                let miss = ((try? context.fetch(FetchDescriptor<Stock>())) ?? [])
                    .filter { !$0.isClosed && $0.shares > 0 && !seen.contains($0.codeKey) }
                print("STOCKTEST 截图里没有的：\(miss.map(\.name))")
            }
            StockImportView.commit(context: context, rows: rows, divs: divs, snapshotDate: day, fxRate: gotFX ?? 0,
                                   closing: [])
            let all = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
            let active = all.filter { !$0.isClosed && $0.shares > 0 }
            let sn = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            print("STOCKTEST round\(round) stocks=\(all.count)(active \(active.count)) value=\(active.reduce(0) { $0 + $1.marketValueJPY })",
                  "cost=\(active.reduce(0) { $0 + $1.costJPY }) pnl=\(active.reduce(0) { $0 + $1.profitJPY })",
                  "today=\(active.reduce(0) { $0 + $1.dayChange }) snaps=\(sn.count) divs=\(dv.count) 到手=\(dv.reduce(0) { $0 + $1.amountJPY })")
            if ud.bool(forKey: "testStockNative") {
                for s in active {
                    print("STOCKTEST 原币 \(s.name) [\(s.currency)] 市值\(Fmt.native(s.marketValueNative, s.currency))",
                          "盈亏\(Fmt.signedNative(s.profitNative, s.currency)) \(Fmt.pct(s.profitPct))",
                          "今日\(Fmt.signedNative(s.dayChangeNative, s.currency)) 成本\(Fmt.native(s.costNative, s.currency))")
                }
                let jp = active.filter { $0.currency != "USD" }, us = active.filter { $0.currency == "USD" }
                print("STOCKTEST 分币种 日元市值=\(Fmt.jpy(jp.reduce(0) { $0 + $1.marketValueNative }))",
                      "美元市值=\(Fmt.usd(us.reduce(0) { $0 + $1.marketValueNative }))",
                      "日元盈亏=\(Fmt.signedYen(jp.reduce(0) { $0 + $1.profitNative }))",
                      "美元盈亏=\(Fmt.signedUSD(us.reduce(0) { $0 + $1.profitNative }))")
            }
        }
        // 换一天再导一次，验证曲线有两天的点、同一天重导不重复
        if let day2 = Calendar.current.date(byAdding: .day, value: 1, to: day) {
            StockImportView.commit(context: context, rows: rows, divs: divs, snapshotDate: day2, fxRate: gotFX ?? 0)
            let sn = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            print("STOCKTEST 第二天 snaps=\(sn.count) divs=\(dv.count) lines=\(sn.map { $0.lines?.count ?? 0 })")
        }
        // 验证「截图里没有 → 按卖出处理」：加一只假的，再用 closing 关掉它
        if ud.bool(forKey: "testStockClose") {
            let ghost = Stock(code: "9998", name: "测试卖掉", market: "JP", currency: "JPY")
            ghost.shares = 100; ghost.price = 1000; ghost.avgCost = 900
            ghost.snapshotDate = Calendar.current.date(byAdding: .day, value: -1, to: day) ?? day
            context.insert(ghost)
            try? context.save()
            let before = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).filter { !$0.isClosed && $0.shares > 0 }
            print("STOCKTEST 卖出前 active=\(before.count) value=\(before.reduce(0) { $0 + $1.marketValueJPY })")
            StockImportView.commit(context: context, rows: [], divs: [], snapshotDate: day, fxRate: gotFX ?? 0,
                                   closing: ["9998"])
            let after = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).filter { !$0.isClosed && $0.shares > 0 }
            let sn = ((try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []).first { StockSnapshot.dayKey($0.date) == StockSnapshot.dayKey(day) }
            print("STOCKTEST 卖出后 active=\(after.count) value=\(after.reduce(0) { $0 + $1.marketValueJPY })",
                  "当天快照=\(sn?.totalValueJPY ?? -1) 行数=\(sn?.lines?.count ?? -1)")
        }
        if ud.bool(forKey: "testStockExit") { exit(0) }
    }

    /// 仅调试版：-testCSV <目录> 解析目录下的券商 CSV，打印结果后按需保存并退出
    /// 仅调试版：-testDataExport YES 把所有数据导成 CSV 写到 tmp 并打印每类多少行
    @MainActor static func runDataExportTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDataExport") else { return }
        do {
            let out = try CSVExporter.export(context: context)
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(out.name).csv")
            try out.data.write(to: path)
            let text = String(decoding: out.data, as: UTF8.self)
            var counts: [String: Int] = [:]
            for l in text.split(separator: "\n").dropFirst() {
                let first = l.split(separator: ",").first.map(String.init) ?? ""
                counts[first.replacingOccurrences(of: "\"", with: ""), default: 0] += 1
            }
            print("EXPORT 文件=\(path.path) 字节=\(out.data.count)")
            for k in counts.keys.sorted() { print("EXPORT   \(k) \(counts[k]!) 行") }
            print("EXPORT 头两行:")
            for l in text.split(separator: "\n").prefix(3) { print("EXPORT | \(l)") }
        } catch {
            print("EXPORT 失败 \(error)")
        }
        exit(0)
    }

    /// 仅调试版：-testClearData YES 灌一份演示数据 → 清空 → 检查是否真的空了、删除记录有没有留下
    @MainActor static func runClearDataTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testClearData") else { return }
        func dump(_ tag: String) {
            let c = ClearData.counts(context)
            print("CLEAR \(tag) 总条数=\(c.total) 兑换=\(c.exchange) 借款=\(c.loan) 明细=\(c.draw) 计划=\(c.due) 还款=\(c.repayment) 卡=\(c.card) 记账=\(c.ledger) 股票=\(c.stock) 快照=\(c.snapshot) 配当=\(c.dividend) 已实现=\(c.realized) 入出金=\(c.cashFlow)")
        }
        dump("清空前")
        let summary = ClearData.summary(ClearData.counts(context))
        print("CLEAR 弹窗会显示：\(summary)")
        let deleted = ClearData.wipe(context)
        print("CLEAR wipe 返回=\(deleted)")
        dump("清空后")
        let tombs = (try? context.fetchCount(FetchDescriptor<Tombstone>())) ?? 0
        print("CLEAR 删除记录（Tombstone）=\(tombs)  ← 要 > 0，另一台设备才会跟着删")
        // 再清一次：空库上不能崩
        let again = ClearData.wipe(context)
        print("CLEAR 再清一次返回=\(again)")
        let lines = (try? context.fetchCount(FetchDescriptor<StockSnapshotLine>())) ?? -1
        print("CLEAR 快照明细残留=\(lines)")
        // 验证「先备份，再清空」的联动：挂上后续动作后，
        //   a) 用户取消保存 → 不能清
        //   b) 保存成功 → 才清
        if UserDefaults.standard.bool(forKey: "testClearAfterBackup") {
            var ran = false
            ExportCenter.shared.pendingAfterSave = { ran = true; ClearData.wipe(context) }
            ExportCenter.shared.finish(.failure(NSError(domain: "test", code: 0)))   // 相当于点了取消
            print("CLEAR 取消保存后 ran=\(ran) 剩下=\(ClearData.counts(context).total) ← 应为 false/原样")

            ran = false
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("cleartest-backup.json")
            ExportCenter.shared.pendingAfterSave = { ran = true; ClearData.wipe(context) }
            ExportCenter.shared.finish(.success(url))                                // 相当于存好了
            print("CLEAR 保存成功后 ran=\(ran) 剩下=\(ClearData.counts(context).total) ← 应为 true/0")
        }
        exit(0)
    }

    /// 仅调试版：-testRestoreFrom <备份文件路径> 直接从文件恢复（顺便打印前后条数）
    @MainActor static func runRestoreFromFileTest(context: ModelContext) {
        guard let path = UserDefaults.standard.string(forKey: "testRestoreFrom") else { return }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        func dump(_ tag: String) {
            let c = ClearData.counts(context)
            let tombs = (try? context.fetchCount(FetchDescriptor<Tombstone>())) ?? -1
            print("RESTORE \(tag) 总=\(c.total) 兑换=\(c.exchange) 借款=\(c.loan) 明细=\(c.draw) 计划=\(c.due) 还款=\(c.repayment) 卡=\(c.card) 记账=\(c.ledger) 股票=\(c.stock) 快照=\(c.snapshot) 配当=\(c.dividend) 已实现=\(c.realized) 删除记录=\(tombs)")
        }
        dump("恢复前")
        do {
            let data = try Data(contentsOf: url)
            let n = try Backup.restore(data, into: context)
            print("RESTORE 合并结果=\(n) 条有变化")
        } catch {
            print("RESTORE 失败 \(error)")
        }
        dump("恢复后")
        exit(0)
    }

    /// 仅调试版：-testRestoreShield YES
    /// 模拟「本机清空 → 从备份恢复 → 另一台（也被清空的）设备同步回来」，
    /// 验证那批删除记录不会把刚恢复的数据再删一遍
    @MainActor static func runRestoreShieldTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testRestoreShield") else { return }
        func n() -> Int { ClearData.counts(context).total }
        print("SHIELD 起点 总条数=\(n())")

        // 1) 清空（相当于用户点了「清空所有数据」）
        ClearData.wipe(context)
        print("SHIELD 清空后 总条数=\(n())")

        // 2) 从备份恢复
        if let path = UserDefaults.standard.string(forKey: "testRestoreFrom") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if let data = try? Data(contentsOf: url) {
                let c = (try? Backup.restore(data, into: context)) ?? -1
                print("SHIELD 恢复后 总条数=\(n()) 合并=\(c) shield=\(String(describing: SyncStore.restoreShield))")
            }
        }

        // 3) 伪造「另一台设备」同步回来：带着同一批删除记录
        //    关键：用一条**真实存在**的记录来试，看它的删除记录会不会把它删掉
        let victim = (try? context.fetch(FetchDescriptor<LedgerEntry>()))?.first
        print("SHIELD 本机现有删除记录=\(((try? context.fetchCount(FetchDescriptor<Tombstone>())) ?? -1))")
        if let v = victim {
            let uid = v.uid
            let rec = v.dto
            // 对方发来 2 小时前的删除记录（就是清空那批）+ 这条记录本身
            let fake = SyncSnapshot(
                deviceID: "PEER", deviceName: "另一台",
                exchanges: [], loans: [], repayments: [], ledger: [rec],
                tombs: [TombDTO(uid: uid, kind: "LedgerEntry", deletedAt: Date(timeIntervalSinceNow: -7200))],
                draws: [], dues: [], stocks: [], stockSnapshots: [],
                dividends: [], realizedPLs: [], cashFlows: [], creditCards: [])
            let before = n()
            _ = try? SyncStore.merge(fake, into: context)
            let alive = ((try? context.fetch(FetchDescriptor<LedgerEntry>())) ?? []).contains { $0.uid == uid }
            print("SHIELD 收到对方「2小时前」的删除记录：总条数 \(before) → \(n())，那条记录还在=\(alive)  ← 应为 true")

            // 4) 反过来：如果**没有**保护（清掉 shield 再试），这条记录应该会被删掉
            UserDefaults.standard.removeObject(forKey: SyncStore.restoreShieldKey)
            let b2 = n()
            _ = try? SyncStore.merge(fake, into: context)
            let alive2 = ((try? context.fetch(FetchDescriptor<LedgerEntry>())) ?? []).contains { $0.uid == uid }
            print("SHIELD 去掉保护后同样的操作：总条数 \(b2) → \(n())，那条记录还在=\(alive2)  ← 应为 false（证明保护真的在起作用）")
        }
        exit(0)
    }

    /// 仅调试版：-testLoanAudit YES 按真实库把四类借款的口径逐项打出来（核对用）
    /// 仅调试版：-testLiveQuote YES 联网取一次股价，打印每只的现价 / 前日收盘 / 今日涨跌和合计后退出
    @MainActor static func runLiveQuoteTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testLiveQuote") else { return }
        Task { @MainActor in
            let n = await LiveQuote.refresh(context: context)
            print("LIVE 更新 \(n) 只 fresh=\(LiveQuote.isFresh)")
            let all = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).filter { !$0.isClosed && $0.shares > 0 }
            for s in all {
                print("LIVE \(s.code.isEmpty ? s.name.prefix(12) : Substring(s.code)) 现价=\(s.price) 前日=\(s.prevPrice) 今日=\(s.dayChangeNative.rounded(to: 2)) \(s.currency) 知道=\(s.dayChangeKnown) 盈亏=\(s.profitNative.rounded(to: 2))")
            }
            let jpy = all.filter { $0.currency != "USD" }, usd = all.filter { $0.currency == "USD" }
            print("LIVE 日元 今日=\(jpy.reduce(0) { $0 + $1.dayChangeNative }.rounded(to: 2)) 盈亏=\(jpy.reduce(0) { $0 + $1.profitNative }.rounded(to: 2)) 显示=\(StockHomeView.todayKnown(jpy))")
            print("LIVE 美元 今日=\(usd.reduce(0) { $0 + $1.dayChangeNative }.rounded(to: 2)) 盈亏=\(usd.reduce(0) { $0 + $1.profitNative }.rounded(to: 2)) 显示=\(StockHomeView.todayKnown(usd))")
            exit(0)
        }
    }

    /// 仅调试版：-testCardPay YES 模拟信用卡标已还 / 改未还 / 新账单覆盖，打印「按月份」本月的结果后退出
    @MainActor static func runCardPayTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testCardPay") else { return }
        func dump(_ tag: String) {
            let reps = (try? context.fetch(FetchDescriptor<Repayment>())) ?? []
            let cps = (try? context.fetch(FetchDescriptor<CardPayment>())) ?? []
            let b = RepaymentsByMonthPage.historyBlocks(reps, cards: cps).first
            print("CARDPAY [\(tag)] 记录\(cps.count)条 本月合计=\(b?.total ?? 0) 笔数=\(b?.count ?? 0)")
            for e in b?.entries ?? [] {
                switch e.kind {
                case .card(let p): print("CARDPAY    卡 \(p.title) \(Fmt.day(p.date)) \(p.amountCNY)")
                case .group(let g): print("CARDPAY    借 \(g.items[0].loan?.name ?? "-") \(Fmt.day(g.items[0].date)) \(g.total)")
                }
            }
        }
        let cards = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
        guard let a = cards.first(where: { $0.bank == "民生银行" }), let b = cards.first(where: { $0.bank == "中信银行" }) else { exit(1) }
        dump("开始")
        for c in [a, b] { c.isPaid = true; c.paidDate = Date(); c.syncPaymentRecord(context: context) }
        try? context.save(); dump("两张标已还")
        a.isPaid = true; a.syncPaymentRecord(context: context); try? context.save(); dump("再标一次（不应重复）")
        b.isPaid = false; b.paidDate = .distantPast; b.syncPaymentRecord(context: context); try? context.save(); dump("中信改回未还")
        // 民生下一期账单导进来：旧一期的还款记录要留着
        _ = CreditCardImportView.commit(context: context, cards: [CreditCardParser.Card(bank: "民生银行", last4: a.last4, amountCNY: 999, dueDate: Calendar.current.date(byAdding: .month, value: 1, to: a.dueDate))])
        try? context.save(); dump("民生新账单导入后")
        // 同步 / 备份往返
        if let snap = try? SyncStore.snapshot(context, deviceID: "t", deviceName: "t"),
           let data = try? JSONEncoder().encode(snap), let back = try? JSONDecoder().decode(SyncSnapshot.self, from: data) {
            print("CARDPAY 快照往返 cardPayments=\(back.cardPayments?.count ?? -1)")
        }
        exit(0)
    }

    @MainActor static func runLoanAudit(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testLoanAudit") else { return }
        func f(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        print("AUDIT 今天 = \(Fmt.fullDay(today))")
        let loans = (try? context.fetch(FetchDescriptor<Loan>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        for l in loans {
            print("AUDIT ===== [\(l.name)] 方式=\(l.repayMethod) 年利率=\(l.annualRate) 还款日=\(l.dueDay) 明细=\((l.draws ?? []).count)")
            print("AUDIT  借入=\(f(l.borrowedCNY)) 已还=\(f(l.paidCNY)) 平台余额=\(f(l.balanceCNY)) 平台本金=\(f(l.balancePrincipal)) 截图后又还=\(f(l.paidAfterBalance))")
            print("AUDIT  还剩=\(f(l.remainingCNY)) 未还本金=\(f(l.drawsPrincipalTotal)) 剩余利息=\(f(l.drawsInterestTotal)) 按明细算=\(l.usesDrawLedger) 算得出=\(l.drawsOwedKnown)")
            print("AUDIT  还款计划剩 \(l.upcomingDues().count) 期，下次=\(l.nextDueDate().map { Fmt.fullDay($0) } ?? "-")")
            for row in l.drawOwedRows {
                let d = row.draw
                let passed = d.dueDatesPassed()
                print("AUDIT    - \(Fmt.fullDay(d.date)) 借=\(f(d.amountCNY)) [\(RepayMethod.display(d.method))] 期数 \(d.periodsLeft)→\(d.periodsLeftNow.map { "\($0)" } ?? "-")（已过 \(passed)，基准 \(Fmt.fullDay(d.updatedAt))，还款日 \(d.dueDayOfMonth.map { "\($0)" } ?? "-")）")
                print("AUDIT      本金=\(f(row.principal)) 利息=\(f(row.interest)) 还欠=\(f(row.owed))")
            }
        }
        exit(0)
    }

    /// 仅调试版：-testPeriods YES 验证「过了还款日，剩余期数自动减 1」
    @MainActor static func runPeriodsTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testPeriods") else { return }
        let cal = Calendar.current
        func f(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
        let loan = Loan(name: "PERIODTEST", principalCNY: 15000)
        loan.dueDay = 7
        context.insert(loan)
        let d = LoanDraw(date: day(2026, 2, 21), amountCNY: 15000, loan: loan)
        d.method = RepayMethod.interestOnly.canonical
        d.annualRate = 18.25
        d.periodsLeft = 4
        d.principalLeftCNY = 15000
        d.updatedAt = day(2026, 12, 6)     // 12 月 7 号之前截的图：还剩 4 期
        context.insert(d)

        for today in [day(2026, 12, 6), day(2026, 12, 7), day(2026, 12, 8), day(2027, 1, 8), day(2027, 5, 9)] {
            let passed = d.dueDatesPassed(now: today)
            let left = max(0, d.periodsLeft - passed)
            print("PER \(Fmt.fullDay(today))  已过 \(passed) 期 → 那天还剩 \(left) 期")
            _ = today
        }
        let dueDayText = d.dueDayOfMonth.map { String($0) } ?? "-"
        print("PER 期数基准 = \(Fmt.fullDay(d.updatedAt))，还款日 = \(dueDayText) 号")
        print("PER 本金（先息后本不该变）= \(f(d.principalLeft))")
        // 今天（12月8日）应为 3 期、本金仍是 15000
        print("PER 今天应该：还剩 3 期，本金 15000.00，利息 = 15000×18.25%/12×3 ≈ 684.38")
        let leftNow = d.periodsLeftNow.map { String($0) } ?? "-"
        print("PER 实际：还剩 \(leftNow) 期，本金 \(f(d.principalLeft))，利息 \(f(d.interestLeft))")
        exit(0)
    }

    /// 仅调试版：-testDrawDetail 15000 打这一笔明细附近的还款记录（看本金/利息怎么拆的）
    @MainActor static func runDrawDetailDump(context: ModelContext) {
        guard let want = UserDefaults.standard.string(forKey: "testDrawDetail"), let amt = Double(want) else { return }
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        let draws = (try? context.fetch(FetchDescriptor<LoanDraw>())) ?? []
        for d in draws where abs(d.amountCNY - amt) < 1 {
            print("DD \(d.loan?.name ?? "-") \(Fmt.fullDay(d.date)) amount=\(f(d.amountCNY)) method=[\(d.method)] left=\(d.periodsLeft) term=\(d.termMonths) paid=\(d.paidPeriods) next=\(Fmt.fullDay(d.nextDueDate)) rate=\(d.annualRate)")
            if let l = d.loan {
                print("DD   loan dueDay=\(l.dueDay) balanceDate=\(Fmt.fullDay(l.balanceDate)) paidAfter=\(f(l.paidAfterBalance)) monthly=\(f(l.monthlyCNY))")
                for r in (l.repayments ?? []).sorted(by: { $0.date > $1.date }).prefix(12) {
                    print("DD   rep \(Fmt.fullDay(r.date)) amt=\(f(r.amountCNY)) p=\(f(r.principalPart)) i=\(f(r.interestPart)) note=[\(r.note)]")
                }
                for due in (l.dues ?? []).sorted(by: { $0.date < $1.date }).prefix(8) {
                    print("DD   due \(Fmt.fullDay(due.date)) amt=\(f(due.amountCNY)) p=\(f(due.principalPart)) i=\(f(due.interestPart))")
                }
            }
        }
        exit(0)
    }


    /// 仅调试版：-testDrawCut YES
    /// 复现「编辑了数字，列表上还是旧数字」：列表按「截图后又还的钱」扣减过，编辑界面必须显示同一个数
    @MainActor static func runDrawCutTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDrawCut") else { return }
        func f(_ v: Double?) -> String { String(format: "%.2f", v ?? -999) }
        let cal = Calendar.current
        let loan = Loan(name: "CUTTEST-借呗", principalCNY: 0)
        loan.method = RepayMethod.none.rawValue
        loan.balanceCNY = 54789
        loan.balancePrincipal = 51500
        loan.balanceDate = cal.startOfDay(for: Date().addingTimeInterval(-86400 * 30))
        context.insert(loan)
        let d = LoanDraw(date: loan.balanceDate.addingTimeInterval(-86400 * 10), amountCNY: 15000, loan: loan)
        d.method = RepayMethod.interestOnly.canonical
        d.annualRate = 16.92
        d.periodsLeft = 3
        d.principalLeftCNY = 15000
        d.interestLeftCNY = -1
        context.insert(d)
        // 截图之后还了一笔 814.5 本金
        let r = Repayment(date: loan.balanceDate.addingTimeInterval(86400 * 5), amountCNY: 814.5, loan: loan)
        r.principalPart = 814.5
        context.insert(r)

        func show(_ tag: String) {
            try? context.save()
            let row = loan.drawOwed(d)
            print("CUT \(tag) 列表行：未还本金=\(f(row?.principal)) 利息=\(f(row?.interest)) 还欠=\(f(row?.owed))")
            print("CUT   库里的值：p=\(f(d.principalLeftCNY)) i=\(f(d.interestLeftCNY)) | 原始 p=\(f(d.principalLeft)) i=\(f(d.interestLeft))")
        }
        show("0. 现状（列表扣了 814.5）")

        // 用户打开编辑：显示必须是列表上的 14185.5 / 634.5
        let row = loan.drawOwed(d)!
        print("CUT 1. 编辑界面显示：未还本金=\(f(row.principal)) 利息=\(f(row.interest)) 还欠=\(f(row.owed))（期望 14185.50 / 634.50 / 14820.00）")

        // 用户把未还本金改成 15000 → 保存
        DrawEditWriter.commit(.init(date: d.date, amount: d.amountCNY, paidOff: false, interestOnly: true,
                                    method: "", rate: 16.92, left: 3, nextDate: d.nextDueDate,
                                    principalField: 15000, interestField: row.interest,
                                    principalEdited: true, interestEdited: true),
                              into: d, loan: loan, context: context)
        show("2. 改成 15000 保存后")
        print("CUT   期望列表行 未还本金=15000.00 利息=634.50 还欠=15634.50")

        // 用户把「还欠」改回 14820 → 保存（未还本金应回到 14820-634.5=14185.5）
        DrawEditWriter.commit(.init(date: d.date, amount: d.amountCNY, paidOff: false, interestOnly: true,
                                    method: "", rate: 16.92, left: 3, nextDate: d.nextDueDate,
                                    principalField: 14185.5, interestField: 634.5,
                                    principalEdited: true, interestEdited: true),
                              into: d, loan: loan, context: context)
        show("3. 再改成 还欠 14820 保存后")
        print("CUT   期望列表行 还欠=14820.00（所见即所得）")
        exit(0)
    }

    /// 仅调试版：-testLoanDump YES 把每笔借款和它的明细数字全打出来（核对联动）
    @MainActor static func runLoanDump(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testLoanDump") else { return }
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        let loans = (try? context.fetch(FetchDescriptor<Loan>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        for l in loans {
            let draws = l.draws ?? []
            print("LD [\(l.name)] method=\(l.method) hasDraws=\(draws.count) usesLedger=\(l.usesDrawLedger) known=\(l.drawsOwedKnown) closed=\(l.isClosed)")
            print("LD   balance=\(f(l.balanceCNY)) balancePrincipal=\(f(l.balancePrincipal)) paid=\(f(l.paidCNY)) 还剩=\(f(l.remainingCNY)) 未还本金=\(f(l.drawsPrincipalTotal)) 利息=\(f(l.drawsInterestTotal))")
            if !draws.isEmpty {
                for d in l.activeDraws where abs(d.principalLeftCNY + 1) > 0.005 || abs(d.interestLeftCNY + 1) > 0.005 {
                    print("LD   !! \(Fmt.fullDay(d.date)) \(f(d.amountCNY)) method=[\(d.method)] 写死 p=\(f(d.principalLeftCNY)) i=\(f(d.interestLeftCNY))")
                }
            }
        }
        exit(0)
    }

    /// 仅调试版：-testDrawFix YES
    /// 复现「导入时写死的数字 + 改成先息后本，编辑保存后界面还是旧数字」，验证修复结果
    @MainActor static func runDrawFixTest(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "testDrawFix") else { return }
        func f(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
        func show(_ tag: String, _ d: LoanDraw) {
            print("FIX \(tag) amount=\(f(d.amountCNY)) method=[\(d.method)] intervalOnly=\(d.isInterestOnly) left=\(d.periodsLeft)")
            print("FIX   stored p=\(f(d.principalLeftCNY)) i=\(f(d.interestLeftCNY)) owedCNY=\(f(d.owedCNY))")
            print("FIX   → p=\(f(d.principalLeft)) i=\(f(d.interestLeft)) owed=\(f(d.owedTotal))")
        }

        let loan = Loan(name: "FIXTEST-借呗多笔", principalCNY: 0)
        loan.method = RepayMethod.none.rawValue
        loan.annualRate = 18.25
        loan.monthlyCNY = 2000
        loan.balancePrincipal = 14000
        loan.dueDay = 21
        context.insert(loan)
        // 模拟导入时写死的「未还本金」和日文界面下存下的还款方式
        let d = LoanDraw(date: Date(timeIntervalSince1970: 1771_600_000), amountCNY: 15000, loan: loan)
        d.method = "利息先払い"        // 旧数据：日文界面下存的
        d.periodsLeft = 3
        d.principalLeftCNY = 14185.5   // 旧数据：导入时按等额本息写死的
        d.interestLeftCNY = -1
        context.insert(d)
        print("FIX === 0. 复现用户的那条数据（旧死值 + 日文方式）")
        show("before", d)

        print("FIX === 1. 打开编辑、勾「先息后本」、不动本金 → 保存（不应再保留旧死值）")
        DrawEditWriter.commit(.init(date: d.date, amount: d.amountCNY, paidOff: false,
                                    interestOnly: true, method: RepayMethod.display(d.method),
                                    rate: 18.25, left: 3, nextDate: d.nextDueDate,
                                    principalField: d.principalLeft ?? 0, interestField: d.interestLeft ?? 0,
                                    principalEdited: false, interestEdited: false),
                              into: d, loan: loan, context: context)
        show("after1", d)
        print("FIX   期望 p=15000.00（先息后本本金不动），i≈684.37（15000×18.25%%/12×3）")

        print("FIX === 2. 用户把金额改成 16000、没手改本金 → 保存")
        DrawEditWriter.commit(.init(date: d.date, amount: 16000, paidOff: false,
                                    interestOnly: true, method: "", rate: 18.25, left: 3, nextDate: d.nextDueDate,
                                    principalField: 15000, interestField: 684, principalEdited: false, interestEdited: false),
                              into: d, loan: loan, context: context)
        show("after2", d)
        print("FIX   期望 p=16000.00，i≈730.00")

        print("FIX === 3. 用户手改「未还本金 = 14000」→ 保存（手填的要保留）")
        DrawEditWriter.commit(.init(date: d.date, amount: 16000, paidOff: false,
                                    interestOnly: true, method: "", rate: 18.25, left: 3, nextDate: d.nextDueDate,
                                    principalField: 14000, interestField: 640, principalEdited: true, interestEdited: true),
                              into: d, loan: loan, context: context)
        show("after3", d)
        print("FIX   期望 p=14000.00 i=640.00 owed=14640.00")

        print("FIX === 4. 多笔明细的借款：勾先息后本不能把整笔方式改掉（否则按明细算失效）")
        print("FIX   loan.method=\(loan.method)（期望 \(RepayMethod.interestOnly.rawValue)，只有这一笔明细时可以跟着改）")
        print("FIX   usesDrawLedger=\(loan.usesDrawLedger)  drawsOwedKnown=\(loan.drawsOwedKnown) 还剩=\(String(format: "%.2f", loan.remainingCNY))（期望 true / true，且还剩跟着明细走）")

        print("FIX === 5. 认得出各语言的还款方式")
        for t in ["先息后本", "利息先払い", "Interest-only", "等额本息", "元利均等", "等额本金", "按月付息", ""] {
            print("FIX   [\(t)] → \(RepayMethod.from(t).map { "\($0)" } ?? "认不出")  display=\(RepayMethod.display(t))")
        }
        exit(0)
    }

    /// 仅调试版：-testDrawDump 金额，把所有用款明细的原始字段打出来（排查「编辑了但显示不变」）
    @MainActor static func runDrawDump(context: ModelContext) {
        guard let want = UserDefaults.standard.string(forKey: "testDrawDump"), let amt = Double(want) else { return }
        let draws = (try? context.fetch(FetchDescriptor<LoanDraw>())) ?? []
        for d in draws where abs(d.amountCNY - amt) < 1 {
            print("DRAW loan=\(d.loan?.name ?? "-") date=\(Fmt.fullDay(d.date)) amount=\(d.amountCNY) status=\(d.status)")
            print("DRAW   method=[\(d.method)] rate=\(d.annualRate) term=\(d.termMonths) paid=\(d.paidPeriods) left=\(d.periodsLeft)")
            print("DRAW   principalLeftCNY=\(d.principalLeftCNY) interestLeftCNY=\(d.interestLeftCNY) owedCNY=\(d.owedCNY) nextDue=\(Fmt.fullDay(d.nextDueDate))")
            print("DRAW   → principalLeft=\(String(describing: d.principalLeft)) interestLeft=\(String(describing: d.interestLeft)) owedTotal=\(String(describing: d.owedTotal)) monthRate=\(String(describing: d.monthlyRateEstimate))")
        }
        if let l = draws.first(where: { abs($0.amountCNY - amt) < 1 })?.loan {
            print("DRAW loan=[\(l.name)] method=\(l.method) rate=\(l.annualRate) principal=\(l.principalCNY) monthly=\(l.monthlyCNY) dueDay=\(l.dueDay)")
            print("DRAW   balanceCNY=\(l.balanceCNY) balancePrincipal=\(l.balancePrincipal) remaining=\(l.remainingCNY) usesDrawLedger=\(l.usesDrawLedger) paidAfterBalance=\(l.paidAfterBalance)")
            for r in l.drawOwedRows { print("DRAW   row \(Fmt.fullDay(r.draw.date)) p=\(r.principal) i=\(r.interest) owed=\(r.owed)") }
        }
        exit(0)
    }

    @MainActor static func runCSVTest(context: ModelContext) {        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testCSV") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { $0.lowercased().hasSuffix(".csv") }
        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f) else { print("CSVTEST skip \(f)"); continue }
            let r = TradeCSV.parse(data: d, fileName: f)
            print("CSVTEST \(f) kind=\(String(describing: r.kind)) divs=\(r.dividends.count) realized=\(r.realized.count) skipped=\(r.skipped) error=\(String(describing: r.error))")
            for x in r.dividends {
                print("CSVTEST   div \(Fmt.fullDay(x.payDate)) [\(x.market)] \(x.codeKey) \(x.name) \(x.account) \(x.kind)",
                      "per=\(x.perShare) sh=\(x.shares) gross=\(x.grossJPY) foreign=\(x.foreignTaxJPY) tax=\(x.taxJPY) net=\(x.netJPY)")
            }
            for x in r.realized {
                print("CSVTEST   rpl \(Fmt.fullDay(x.tradeDate)) [\(x.market)] \(x.codeKey) \(x.name) \(x.isSell ? "S" : "B")",
                      "q=\(x.quantity) px=\(x.priceNative) \(x.currency) amt=\(x.amountJPY) cost=\(x.costJPY) profit=\(x.profitJPY) fx=\(Int(x.fxRate))")
            }
            if ud.bool(forKey: "testCSVSave") {
                let nowDivs = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
                var divKeys = Set(nowDivs.map(\.dedupeKey))
                let nowRpl = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
                var rplKeys = Set(nowRpl.map(\.dedupeKey))
                for x in r.dividends {
                    let dk = Dividend.dedupeKey(codeKey: x.codeKey, name: x.name, date: x.payDate, amountJPY: x.amountJPY)
                    if divKeys.contains(dk) { continue }
                    divKeys.insert(dk)
                    let y = Dividend(codeKey: x.codeKey, name: x.name, recordDate: x.payDate, perShare: x.perShare, shares: x.shares)
                    y.kind = x.kind; y.account = x.account; y.currency = x.currency
                    y.amountJPY = x.amountJPY; y.grossJPY = x.grossJPY; y.foreignTaxJPY = x.foreignTaxJPY
                    y.taxJPY = x.taxJPY; y.netJPY = x.netJPY; y.payDate = x.payDate; y.status = 2
                    y.recordDateKnown = false; y.source = "csv"
                    context.insert(y)
                }
                for x in r.realized {
                    let rk = RealizedPL.dedupeKey(market: x.market, codeKey: x.codeKey, code: x.code, date: x.tradeDate,
                                                  quantity: x.quantity, amountJPY: x.amountJPY, profitJPY: x.profitJPY)
                    if rplKeys.contains(rk) { continue }
                    rplKeys.insert(rk)
                    let m = RealizedPL(tradeDate: x.tradeDate, code: x.code, name: x.name, market: x.market,
                                       side: x.isSell ? 1 : 0, quantity: x.quantity, profitJPY: x.profitJPY)
                    m.settleDate = x.settleDate; m.account = x.account; m.priceNative = x.priceNative
                    m.currency = x.currency; m.amountJPY = x.amountJPY; m.costJPY = x.costJPY
                    m.fxRate = x.fxRate; m.codeKey = x.codeKey; m.source = "csv"
                    context.insert(m)
                }
                try? context.save()
            }
        }
        if ud.bool(forKey: "testCSVSave") {
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            let rl = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
            let sells = rl.filter(\.isSell)
            print("CSVTEST 保存后 divs=\(dv.count) 到手=\(Fmt.jpy(dv.reduce(0) { $0 + $1.netJPY })) 税前=\(Fmt.jpy(dv.reduce(0) { $0 + $1.amountJPY }))")
            print("CSVTEST 保存后 realized=\(rl.count) 卖出\(sells.count)笔 卖出额=\(Fmt.jpy(sells.reduce(0) { $0 + $1.amountJPY })) 已实现=\(Fmt.signedYen(sells.reduce(0) { $0 + $1.profitJPY }))")
        }
        if ud.bool(forKey: "testCSVExit") { exit(0) }
    }

    /// 仅调试版：-testShot <目录> 用截图测「実現損益」和「个股配当信息」两个解析器
    @MainActor static func runShotTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard let dir = ud.string(forKey: "testShot") else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }
        let stocks = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        var plans: [(code: String, name: String, perYear: Double, times: Int, record: Date, pay: Date, known: Bool, shares: Double)] = []
        var trades: [RealizedScreenParser.Row] = []

        for f in files {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { print("SHOTTEST skip \(f)"); continue }

            let info = DividendInfoParser.parse(got.items, imageSize: got.size)
            print("SHOTTEST \(f) 配当页=\(info.isDividendInfoPage) 完整=\(info.isComplete) code=\(info.code) name=\(info.name) 美股=\(info.isUS) 现价=\(info.price) 年間=\(info.perYear) \(info.currency)",
                  "権利落=\(info.exDate.map { Fmt.fullDay($0) } ?? "-") 支払/入金=\(info.lastPayDate.map { Fmt.fullDay($0) } ?? "-")")
            if info.isDividendInfoPage {
                let stock = stocks.first { !$0.code.isEmpty && info.code.hasPrefix($0.code) }
                let mine = ((try? context.fetch(FetchDescriptor<Dividend>())) ?? []).filter { $0.codeKey == (stock?.codeKey ?? info.code) }
                var perYear = [Int: Int]()
                for x in mine { perYear[Calendar.current.component(.year, from: x.recordDate), default: 0] += 1 }
                let times = mine.isEmpty ? (info.isUS ? 4 : 2) : max(1, min(4, perYear.values.max() ?? 1))
                let fx = stock?.fxRate ?? 158
                var record = info.exDate.map { Calendar.current.date(byAdding: .day, value: 1, to: $0) ?? $0 } ?? Date()
                let cycle = max(1, 12 / times)
                while record < Calendar.current.startOfDay(for: Date()) {
                    record = Calendar.current.date(byAdding: .month, value: cycle, to: record) ?? record
                }
                // 入金日：页面上「権利落 → 支払」的间隔优先，其次历史，最后 3 个月
                var pay: Date
                var known = false
                if let last = info.lastPayDate, last > Date() { pay = last; known = true }
                else if let last = info.lastPayDate, let ex = info.exDate, last > ex {
                    let gap = Calendar.current.dateComponents([.day], from: ex, to: last).day ?? 0
                    pay = Calendar.current.date(byAdding: .day, value: max(gap, 1), to: record) ?? record
                } else {
                    pay = DividendPlan.estimate(recordDate: record, codeKey: stock?.codeKey ?? info.code, all: mine)
                }
                plans.append((stock?.codeKey ?? info.code, stock?.name ?? info.name, info.perYear, times,
                              record, pay, known, stock?.shares ?? 0))
                print("SHOTTEST   → 期数\(times) 汇率\(fx) 第1期 権利\(Fmt.fullDay(record)) 入金\(Fmt.fullDay(pay)) 每期每株\(info.perYear / Double(times) * (info.isUS ? fx : 1)) 股数\(stock?.shares ?? 0)")
            }

            let real = RealizedScreenParser.parse(got.items, imageSize: got.size)
            if !real.rows.isEmpty {
                print("SHOTTEST \(f) 実現損益 合计=\(real.total.map { String($0) } ?? "-") 日期=\(real.date.map { Fmt.fullDay($0) } ?? "-") 行数=\(real.rows.count)")
                trades += real.rows
            }
        }

        for p in plans {
            let per = p.times > 0 ? p.perYear / Double(p.times) : p.perYear
            print("SHOTTEST 推算 \(p.code) \(p.name) 年間\(p.perYear)÷\(p.times)回=每株\(per)",
                  "権利\(Fmt.fullDay(p.record)) 入金\(Fmt.fullDay(p.pay))\(p.known ? "(页面给的)" : "(推算)")",
                  "股数\(p.shares) 税前\(Fmt.jpy(per * p.shares)) 税后\(Fmt.jpy(per * p.shares * 0.79685))")
        }
        if !trades.isEmpty {
            print("SHOTTEST 成交 \(trades.count) 笔 合计=\(Fmt.signedYen(trades.reduce(0) { $0 + $1.profitJPY }))")
            for x in trades {
                print("SHOTTEST   \(x.code) \(x.name) \(x.isSell ? "卖" : "买") 数量\(x.quantity) 单价\(x.price) 损益\(x.profitJPY)")
            }
        }

        if ud.bool(forKey: "testShotSave") {
            var seenDiv = Set(((try? context.fetch(FetchDescriptor<Dividend>())) ?? []).map(\.dedupeKey))
            var seenRpl = Set(((try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []).map(\.dedupeKey))
            for p in plans {
                let per = p.times > 0 ? p.perYear / Double(p.times) : p.perYear
                let dk = Dividend.dedupeKey(codeKey: p.code, name: p.name, date: p.record, amountJPY: per * p.shares)
                if seenDiv.contains(dk) { continue }
                seenDiv.insert(dk)
                let x = Dividend(codeKey: p.code, name: p.name, recordDate: p.record, perShare: per, shares: p.shares)
                x.payDate = p.known ? p.pay : .distantPast
                x.status = 0
                x.needsReview = true
                x.source = "shot"
                x.perYearJPY = p.perYear
                context.insert(x)
            }
            let day = Calendar.current.startOfDay(for: Date())
            for t in trades {
                let rk = RealizedPL.dedupeKey(market: "JP", codeKey: t.code, code: t.code, date: day,
                                              quantity: t.quantity, amountJPY: t.quantity * t.price, profitJPY: t.profitJPY)
                if seenRpl.contains(rk) { continue }
                seenRpl.insert(rk)
                let m = RealizedPL(tradeDate: day, code: t.code, name: t.name, market: "JP",
                                   side: t.isSell ? 1 : 0, quantity: t.quantity, profitJPY: t.profitJPY)
                m.priceNative = t.price; m.currency = "JPY"
                m.amountJPY = t.quantity * t.price; m.costJPY = t.quantity * t.price - t.profitJPY
                m.codeKey = t.code; m.source = "shot"
                context.insert(m)
            }
            try? context.save()
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            let rl = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
            print("SHOTTEST 保存后 divs=\(dv.count) 未确认=\(dv.filter(\.needsReview).count) 到手=\(Fmt.jpy(dv.reduce(0) { $0 + $1.netJPY }))")
            print("SHOTTEST 保存后 realized=\(rl.count) 合计=\(Fmt.signedYen(rl.filter(\.isSell).reduce(0) { $0 + $1.profitJPY }))")
            // 模拟用户点「确认」
            if ud.bool(forKey: "testConfirm") {
                for x in dv where x.needsReview {
                    x.needsReview = false
                    x.status = x.payDateKnown && x.payDate <= Date() ? 2 : 1
                    print("SHOTTEST 确认后 \(x.name) 状态=\(x.statusTitle) 入金日=\(DividendPlan.payDate(x, all: dv).formatted(date: .numeric, time: .omitted))")
                }
                try? context.save()
                print("SHOTTEST 确认后 未确认=\(dv.filter(\.needsReview).count)")
            }
        }
        if ud.bool(forKey: "testShotExit") { exit(0) }
    }

    /// 仅调试版：先息后本 + 房贷两种借款的汇总 + 界面截图数据
    @MainActor static func runLoanCheckTest(context: ModelContext) {
        let ud = UserDefaults.standard
        guard ud.bool(forKey: "testLoanCheck") else { return }
        // 先息后本：两笔借款，各自利率不同
        let l = Loan(name: "先息后本测试", principalCNY: 0)
        context.insert(l)
        l.method = RepayMethod.interestOnly.rawValue
        l.dueDay = 7
        for (d, amt, rate, left) in [(Date(), 30000.0, 7.3, 4), (Date(), 19500.0, 6.5, 4)] {
            let x = LoanDraw(date: d, amountCNY: amt, loan: l)
            x.annualRate = rate; x.periodsLeft = left
            x.nextDueDate = Calendar.current.date(byAdding: .day, value: 2, to: Date())!
            x.method = "先息后本"
            context.insert(x)
        }
        l.rebuildDues(context: context)
        print("LOANCHECK 先息后本 dues=\(l.dues?.count ?? 0) 总利息=\(l.futureInterest) 下一期=\(l.dueAmount())")
        for d in (l.dues ?? []).sorted(by: { $0.date < $1.date }) { print("LOANCHECK due", Fmt.fullDay(d.date), d.amountCNY, "本金", d.principalPart, "利息", d.interestPart) }
        try? context.save()
        exit(0)
    }

    /// 仅调试版：-testMonthly YES 打印「1 月 31 日起每月固定」生成的日期后退出（不写数据）
    @MainActor static func runMonthlyTest() {
        guard UserDefaults.standard.bool(forKey: "testMonthly") else { return }
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 31, hour: 9, minute: 30))!
        for x in LedgerEditView.monthlyDates(from: d, fromMonth: 1) { print("MONTHLY", x.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))) }
        print("MONTHLY from 6:", LedgerEditView.monthlyDates(from: d, fromMonth: 6).count)
        exit(0)
    }

    /// 仅调试版：-syncTestEdit YES 启动时改一笔记账的分类、删一笔记账（走正常的保存流程），用来验证同步能传过去
    @MainActor static func runSyncTestEdit(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "syncTestEdit") else { return }
        var d = FetchDescriptor<LedgerEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 2
        guard let items = try? context.fetch(d), items.count == 2 else { return }
        items[0].category = "同步测试"
        context.delete(items[1])
        try? context.save()
    }
}
#endif

#if DEBUG && os(macOS)
import AppKit

/// 仅调试版：启动参数 -snap <名字> 会在 5 秒后把自己的窗口存成图片（放在 App 容器的 tmp 目录）然后退出。
/// 用来在没有屏幕录制权限时检查 Mac 界面。
enum DebugSnapshot {
    @MainActor static func runIfRequested() {
        guard let name = UserDefaults.standard.string(forKey: "snap") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // 用 setFrame 才能真正拉高（setContentSize 会被屏幕高度卡住），方便截到页面下半部分
            let h = max(820, UserDefaults.standard.double(forKey: "snapH"))
            NSApp.windows.first { $0.isVisible }?.setFrame(NSRect(x: 0, y: -400, width: 1100, height: h), display: true)
        }
        let delay = max(6, UserDefaults.standard.double(forKey: "snapDelay"))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
            let w = main.attachedSheet ?? main
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
            // 截取自己窗口（CGWindowListCreateImage 在新 SDK 里被标为不可用，用 dlsym 调用）
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                let fn = unsafeBitCast(sym, to: Fn.self)
                // optionIncludingWindow = 1<<3, imageBoundsIgnoreFraming = 1<<0
                if let img = fn(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue() {
                    let rep = NSBitmapImageRep(cgImage: img)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
