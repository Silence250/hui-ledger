import SwiftUI
import SwiftData
import PhotosUI

/// 从个股详情页截图推算「下次入金」。
///
/// 手机上截「市況情報」那一栏（日本股是「配当 / 配当落日 / 入金予定日」，
/// 美股是「配当 / 権利落日 / 配当支払日」），
/// 电脑上截「配当・優待」那一栏（予想配当情報 + 確定配当情報 两张表）。
///
/// 认出来之后按下面这套算，全部标成「未确认」，等你在配当清单里点确认：
/// - 下次権利確定日 = 権利落ち日 + 1 天（日本制度，落ち日的次日确定）；已经在过去就按周期往后推
/// - 一株あたり（一期）= 年間配当 ÷ 一年几期（按这只股票的历史，没历史当 2 期）
/// - **一年几期就生成几期**（年中和年末各一次的话，就是两条，各有自己的権利日 / 入金日）
/// - 入金日 = 页面上「権利落ち日 → 支払日」的间隔 → 历史平均 → 3 个月
struct DividendPlanImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var stocks: [Stock]
    @Query(sort: \Dividend.recordDate) private var dividends: [Dividend]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var working = false
    @State private var message: String?
    @State private var rows: [PlanRow] = []
    @State private var editing: PlanRow?

    struct Installment: Identifiable {
        var id = UUID()
        var recordDate = Date()      // 権利確定日
        var payDate = Date()         // 入金日
        var payDateKnown = false     // 页面上直接给了、还在未来的入金日
        var include = true
        var exists = false
    }

    struct PlanRow: Identifiable {
        var id = UUID()
        var codeKey = ""
        var name = ""
        var code = ""
        var market = "JP"
        var currency = "JPY"
        var fxRate: Double = 0           // 美股换算用（0 = 还不知道，用 defaultFX）
        var shares: Double = 0
        var perYear: Double = 0          // 年間一株あたり（原币）
        var timesPerYear: Int = 2        // 一年几期
        var installments: [Installment] = []
        var include = true
        var fromTable = false            // 来自电脑版配当表（表里直接给一期金额）
        // 截图里读到的那一期（还没生成 installments 时用它当起点）
        var baseRecordDate: Date? = nil
        var basePayDate: Date? = nil
        var basePayKnown = false

        var useFx: Double { currency == "USD" ? (fxRate > 0 ? fxRate : 160) : 1 }
        /// 一期的一株あたり（日元）
        var perShareJPY: Double { perYear / Double(max(1, timesPerYear)) * useFx }
        /// 一期的金额（日元）
        var amountJPY: Double { perShareJPY * shares }
        var afterTaxJPY: Double { amountJPY * (1 - 0.20315) }
        /// 一年合计
        var yearTotalJPY: Double { amountJPY * Double(max(1, timesPerYear)) }
    }

    var body: some View {
        NavigationStack {
            AppList {
                pickerSection
                if working {
                    HStack { ProgressView(); Text("识别中…") }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                if !rows.isEmpty {
                    rowsSection
                    Section {
                        Text("一年几期就生成几条（年中 / 年末各一次的话会分两条入金）。这些都是推算的，先标「未确认」；金额按「每株 × 现在持有股数」算。确认后到配当清单里点那一条的「确认」。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("推算下次入金")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(rows.filter(\.include).isEmpty)
                }
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await loadPhotos(items) }
            }
            .sheet(item: $editing) { r in
                PlanRowEdit(row: $rows[bindingIndex(r)])
            }
            #if DEBUG
            .task { await debugPreload() }
            #endif
        }
    }

    #if DEBUG
    private func debugPreload() async {
        guard rows.isEmpty else { return }
        guard let dir = UserDefaults.standard.string(forKey: "preloadDivInfo") else { return }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }.sorted()
        var datas: [Data] = []
        for n in names { if let d = FileManager.default.contents(atPath: dir + "/" + n) { datas.append(d) } }
        await parse(datas)
        if UserDefaults.standard.bool(forKey: "autoSaveDivPlan") {
            print("DIVPLAN 保存前 rows=\(rows.count) 条数=\(rows.map { $0.installments.filter(\.include).count })")
            for r in rows {
                print("DIVPLAN  \(r.name) \(r.codeKey) 期数\(r.timesPerYear) 股数\(r.shares) 每期¥\(Int(r.amountJPY))")
                for (i, x) in r.installments.enumerated() {
                    print("DIVPLAN    第\(i+1)期 権利\(Fmt.fullDay(x.recordDate)) 入金\(Fmt.fullDay(x.payDate))\(x.payDateKnown ? "(页面给的)" : "(推算)") 选\(x.include) 已存在\(x.exists)")
                }
            }
            save()
            let dv = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
            print("DIVPLAN 保存后 divs=\(dv.count) 未确认=\(dv.filter(\.needsReview).count)")
            for x in dv.sorted(by: { $0.recordDate < $1.recordDate }) {
                print("DIVPLAN   \(x.name) 権利\(Fmt.fullDay(x.recordDate)) 每株\(Int(x.perShare)) 数量\(Int(x.shares)) 额¥\(Int(x.amountJPY)) 状态\(x.statusTitle)")
            }
            exit(0)
        }
    }
    #endif

    private var pickerSection: some View {
        Section {
            PhotosPicker(selection: $pickerItems, matching: .images) {
                Label("从相册选择个股截图（可一次选很多张）", systemImage: "photo.on.rectangle.angled")
            }
            Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                Text("手机：个股页面「市況情報」那一栏（日本股有配当・配当落日・入金予定日，美股有配当・権利落日・配当支払日）。")
                Text("电脑：个股页面「配当・優待」那一栏（予想配当情報 / 確定配当情報 两张表）。")
                Text("识别在本机完成，截图不会上传。")
            }
        }
    }

    private var rowsSection: some View {
        Group {
        Section {
            HStack {
                Text(verbatim: L("已选 %lld / %lld", rows.filter(\.include).count, rows.count))
                    .font(.callout.weight(.medium))
                Spacer()
                Button("全选") { for i in rows.indices { rows[i].include = true } }.font(.callout)
                Text(verbatim: "/").foregroundStyle(.tertiary)
                Button("全不选") { for i in rows.indices { rows[i].include = false } }.font(.callout)
            }
        }
        ForEach($rows) { (r: Binding<PlanRow>) in
            Section {
                stockHeader(r)
                ForEach(r.installments) { (i: Binding<Installment>) in
                    installmentRow(r, i)
                }
            } footer: {
                if r.wrappedValue.shares <= 0 {
                    Text("库里还没有这只股票的数量，先导入持仓截图；也可以点上面那一行手改股数。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        }
    }

    private func bindingIndex(_ r: PlanRow) -> Int {
        rows.firstIndex { $0.id == r.id } ?? 0
    }

    // MARK: 行显示

    @ViewBuilder private func stockHeader(_ r: Binding<PlanRow>) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: r.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.wrappedValue.name.isEmpty ? L("未指定") : r.wrappedValue.name)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    if r.wrappedValue.currency == "USD" { Tag(text: "美股", color: .blue) }
                }
                Text(verbatim: "\(r.wrappedValue.code.isEmpty ? "" : r.wrappedValue.code + " · ")\(Fmt.shares(r.wrappedValue.shares, market: r.wrappedValue.market))")
                    .font(.caption).foregroundStyle(.secondary)
                Text(L("年間 %@%@ ÷ %lld 期 = 每期每株 %@円", nativeNum(r.wrappedValue.perYear),
                       r.wrappedValue.currency == "USD" ? " USD" : L(" 円"),
                       r.wrappedValue.timesPerYear, r.wrappedValue.perShareJPY.formatted(.number.precision(.fractionLength(0...2)))))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.jpy(r.wrappedValue.amountJPY)).font(.callout).monospacedDigit()
                Text(L("一期 · 税后 %@", Fmt.jpy(r.wrappedValue.afterTaxJPY))).font(.caption2).foregroundStyle(.secondary)
            }
            Button { editing = r.wrappedValue } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func installmentRow(_ r: Binding<PlanRow>, _ i: Binding<Installment>) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle("", isOn: i.include).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(L("第 %lld 期 · 権利 %@", installmentNo(r.wrappedValue, i.wrappedValue), Fmt.fullDay(i.wrappedValue.recordDate)))
                    .font(.caption)
                HStack(spacing: 5) {
                    if i.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                    Text(i.wrappedValue.payDateKnown
                         ? L("入金 %@", Fmt.fullDay(i.wrappedValue.payDate))
                         : L("预计 %@ 入金", Fmt.fullDay(i.wrappedValue.payDate)))
                        .font(.caption2).foregroundStyle(.secondary)
                    if let days = DividendPlan.daysText(i.wrappedValue.payDate) {
                        Text(days).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: 4)
            Text(Fmt.jpy(r.wrappedValue.amountJPY)).font(.caption).monospacedDigit()
        }
    }

    private func installmentNo(_ r: PlanRow, _ i: Installment) -> Int {
        (r.installments.firstIndex { $0.id == i.id } ?? 0) + 1
    }

    private func nativeNum(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...2)))
    }

    // MARK: 读图

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        working = true; message = nil
        defer { working = false; pickerItems = [] }
        var datas: [Data] = []
        for it in items {
            if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) }
        }
        await parse(datas)
    }

    private func pasteImages() {
        let datas = Clipboard.imageDatas()
        guard !datas.isEmpty else { message = L("剪贴板里没有图片"); return }
        Task { working = true; message = nil; await parse(datas); working = false }
    }

    private func parse(_ datas: [Data]) async {
        var found: [PlanRow] = []

        for d in datas {
            guard let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { continue }

            // ① 手机版「市況情報」：日本股 / 美股都能认
            let info = DividendInfoParser.parse(got.items, imageSize: got.size)
            if info.isDividendInfoPage {
                let stock = matchStock(code: info.code, name: info.name, price: info.price, isUS: info.isUS)
                var row = PlanRow()
                row.codeKey = stock?.codeKey ?? info.code
                row.code = info.code
                row.name = stock?.name ?? (info.name.isEmpty ? L("未指定") : info.name)
                row.market = stock?.market ?? (info.isUS ? "US" : "JP")
                row.currency = info.currency
                row.fxRate = info.currency == "USD" ? (stock?.fxRate ?? usdFxRate()) : 0
                row.shares = stock?.shares ?? 0
                row.perYear = info.perYear
                row.timesPerYear = timesPerYear(codeKey: row.codeKey, isUS: info.isUS)
                // 権利落ち日 + 1 天 = 権利確定日
                if let ex = info.exDate {
                    row.baseRecordDate = Calendar.current.date(byAdding: .day, value: 1, to: ex) ?? ex
                }
                // 入金日：页面上那个还在未来就直接用；否则按「権利落→支払」的间隔推
                if let last = info.lastPayDate, last > Date() {
                    row.basePayDate = last
                    row.basePayKnown = true
                } else if let last = info.lastPayDate, let ex = info.exDate, last > ex {
                    let gap = Calendar.current.dateComponents([.day], from: ex, to: last).day ?? 0
                    row.basePayDate = row.baseRecordDate.map {
                        Calendar.current.date(byAdding: .day, value: max(gap, 1), to: $0) ?? $0
                    }
                }
                found.append(row)
                continue
            }

            // ② 电脑版「配当・優待」：予想配当情報 表格（表里直接给每期金额）
            let screen = StockScreenParser.parse(got.items, imageSize: got.size)
            if !screen.dividends.isEmpty {
                let stock = matchStock(code: nil, name: nil, price: screen.dividendPrice, isUS: false)
                let future = screen.dividends.filter { $0.recordDate > Date() }.sorted { $0.recordDate < $1.recordDate }
                let pick = future.first ?? screen.dividends.max { $0.recordDate < $1.recordDate }
                if let p = pick {
                    var row = PlanRow()
                    row.codeKey = stock?.codeKey ?? ""
                    row.code = stock?.code ?? ""
                    row.name = stock?.name ?? L("未指定")
                    row.market = stock?.market ?? "JP"
                    row.currency = stock?.currency ?? "JPY"
                    row.fxRate = row.currency == "USD" ? (stock?.fxRate ?? usdFxRate()) : 0
                    row.shares = stock?.shares ?? 0
                    row.perYear = p.perShare
                    row.timesPerYear = 1                  // 表格里给的就是一期
                    row.fromTable = true
                    var inst = Installment()
                    inst.recordDate = p.recordDate
                    inst.payDate = p.payDate != .distantPast ? p.payDate
                        : estimatePay(recordDate: p.recordDate, codeKey: row.codeKey)
                    inst.payDateKnown = p.payDate != .distantPast && p.payDate > Date()
                    row.installments = [inst]
                    row.baseRecordDate = p.recordDate
                    row.basePayDate = inst.payDate
                    row.basePayKnown = inst.payDateKnown
                    found.append(row)
                }
            }
        }

        guard !found.isEmpty else {
            message = L("这几张图里没认出配当信息。手机请截个股页面的「市況情報」那一栏，电脑请截「配当・優待」那一栏。")
            return
        }
        // 同一只股票只留一条（最新的优先）
        var merged: [String: PlanRow] = [:]
        for r in found { merged[r.codeKey.isEmpty ? r.name : r.codeKey] = r }
        rows = Array(merged.values).sorted { $0.codeKey < $1.codeKey }

        for i in rows.indices where rows[i].installments.isEmpty {
            rebuild(&rows[i])
        }
        markExisting()

        let incomplete = rows.filter { $0.perYear <= 0 }
        if !incomplete.isEmpty {
            message = L("有 %lld 只没读出配当金额（%@），可以点那一行的滑杆手动填。",
                        incomplete.count,
                        incomplete.map(\.name).joined(separator: "、"))
        }
    }

    // MARK: 推算

    /// 生成各期的日期：从下一次権利確定日往后按周期排，一年几期就几条
    static func makeInstallments(row: PlanRow, all: [Dividend]) -> [Installment] {
        guard row.perYear > 0 else { return [] }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let times = max(1, row.timesPerYear)
        let cycle = max(1, 12 / times)

        // 第一次的権利確定日：已有的第一期 > 截图读到的 > 今天
        var base = row.installments.first?.recordDate ?? row.baseRecordDate ?? today
        if row.installments.isEmpty || base < today {
            var guardCount = 0
            while base < today, guardCount < 40 {
                base = cal.date(byAdding: .month, value: cycle, to: base) ?? base.addingTimeInterval(86400 * 30)
                guardCount += 1
            }
        }
        var basePay = row.installments.first?.payDate
            ?? row.basePayDate
            ?? DividendPlan.estimate(recordDate: base, codeKey: row.codeKey, all: all)
        var baseKnown = row.installments.first?.payDateKnown ?? row.basePayKnown
        if basePay < base {
            basePay = DividendPlan.estimate(recordDate: base, codeKey: row.codeKey, all: all)
            baseKnown = false
        }

        var list: [Installment] = []
        for k in 0..<times {
            var inst = Installment()
            inst.recordDate = cal.date(byAdding: .month, value: cycle * k, to: base) ?? base
            inst.payDate = cal.date(byAdding: .month, value: cycle * k, to: basePay) ?? basePay
            inst.payDateKnown = baseKnown
            list.append(inst)
        }
        return list
    }

    /// 按「権利落ち日 → 入金日」的间隔推入金日
    private func estimatePay(recordDate: Date, codeKey: String) -> Date {
        DividendPlan.estimate(recordDate: recordDate, codeKey: codeKey, all: dividends)
    }

    private func rebuild(_ row: inout PlanRow) {
        row.installments = Self.makeInstallments(row: row, all: dividends)
    }

    /// 一年几期：照以前记录里同一年最多几条；没历史日本股 2 期、美股 4 期
    private func timesPerYear(codeKey: String, isUS: Bool) -> Int {
        let mine = dividends.filter { $0.codeKey == codeKey }
        guard !mine.isEmpty else { return isUS ? 4 : 2 }
        var perYear = [Int: Int]()
        for d in mine {
            perYear[Calendar.current.component(.year, from: d.recordDate), default: 0] += 1
        }
        return max(1, min(4, perYear.values.max() ?? 1))
    }

    /// 没有持仓数据时，借用库里任意一只美股学到的汇率，最后兜底 160
    private func usdFxRate() -> Double {
        stocks.filter { $0.currency == "USD" && $0.fxRate > 0 }.map(\.fxRate).max() ?? 160
    }

    private func matchStock(code: String?, name: String?, price: Double?, isUS: Bool) -> Stock? {
        let open = stocks.filter { !$0.isClosed }
        if let c = code, !c.isEmpty {
            if let s = open.first(where: { $0.code == c }) { return s }
            // 美股：库里可能存成 "PG" 或者 "PG.US" 之类
            if let s = open.first(where: { $0.code.hasPrefix(c) && !c.isEmpty }) { return s }
        }
        if let n = name, !n.isEmpty, let s = open.first(where: { $0.name.hasPrefix(String(n.prefix(3))) }) { return s }
        if let p = price, p > 0 {
            let pool = open.filter { ($0.currency == "USD") == isUS }
            return (pool.isEmpty ? open : pool).min { abs($0.price - p) < abs($1.price - p) }
                .flatMap { abs($0.price - p) < p * 0.03 ? $0 : nil }
        }
        return nil
    }

    private func markExisting() {
        let cal = Calendar.current
        for ri in rows.indices {
            for ii in rows[ri].installments.indices {
                rows[ri].installments[ii].exists = dividends.contains {
                    $0.codeKey == rows[ri].codeKey
                        && cal.isDate($0.recordDate, inSameDayAs: rows[ri].installments[ii].recordDate)
                }
                rows[ri].installments[ii].include = !rows[ri].installments[ii].exists
            }
            rows[ri].include = rows[ri].installments.contains { $0.include }
        }
    }

    // MARK: 保存

    private func save() {
        for r in rows where r.include {
            for inst in r.installments where inst.include {
                let uid = "dividend:\(r.codeKey):\(StockSnapshot.dayKey(inst.recordDate))"
                let target: Dividend
                if let old = dividends.first(where: { $0.uid == uid }) {
                    target = old
                } else {
                    target = Dividend(codeKey: r.codeKey, name: r.name, recordDate: inst.recordDate,
                                      perShare: r.perShareJPY, shares: r.shares)
                    target.uid = uid
                    context.insert(target)
                }
                target.name = r.name
                target.perShare = r.perShareJPY
                target.shares = r.shares
                target.amountJPY = r.amountJPY
                target.payDate = inst.payDateKnown ? inst.payDate : .distantPast
                target.status = 0
                target.needsReview = true
                target.source = "shot"
                target.perYearJPY = r.yearTotalJPY
                target.currency = r.currency
                target.updatedAt = Date()
            }
        }
        try? context.save()
        dismiss()
    }
}

// MARK: - 手改一只股票

/// 识别错了或者库里没股数，就在这里改：股数、年間配当、一年几期、汇率
private struct PlanRowEdit: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Dividend.recordDate) private var dividends: [Dividend]
    @Binding var row: DividendPlanImportView.PlanRow

    @State private var shares: Double = 0
    @State private var perYear: Double = 0
    @State private var times: Int = 2
    @State private var fx: Double = 0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NumField(title: L("持有股数（%@）", row.market == "FUND" ? L("口") : L("株")), value: $shares)
                    NumField(title: L("年間一株あたり配当（%@）", row.currency == "USD" ? "USD" : "円"), value: $perYear)
                    Stepper(value: $times, in: 1...4) {
                        Text(L("一年 %lld 期", times))
                    }
                    if row.currency == "USD" {
                        NumField(title: L("汇率（1 美元 = 円）"), value: $fx)
                    }
                } footer: {
                    Text(L("一年几期就生成几条（年中和年末各一次的话选 2）。"))
                }
            }
            .navigationTitle(row.name.isEmpty ? L("修改") : row.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        row.shares = shares
                        row.perYear = perYear
                        row.timesPerYear = times
                        if fx > 0 { row.fxRate = fx }
                        row.installments = DividendPlanImportView.makeInstallments(row: row, all: dividends)
                        dismiss()
                    }
                }
            }
            .onAppear {
                shares = row.shares
                perYear = row.perYear
                times = row.timesPerYear
                fx = row.fxRate
            }
        }
    }
}

/// 标题已经本地化好的数字输入框
private struct NumField: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        LabeledContent {
            DecimalTextField(value: $value)
        } label: {
            Text(verbatim: title)
        }
    }
}
