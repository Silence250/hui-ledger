import SwiftUI
import SwiftData
import PhotosUI

/// 从个股详情页截图推算「下次入金」。
///
/// 手机上截「市況情報」那一页（配当 / 配当落日 / 入金予定日），
/// 电脑上截「配当・優待」那一页（予想配当情報 + 確定配当情報 两张表）。
/// 认出来之后按下面这套算，全部标成「未确认」，等你在配当清单里点确认：
/// - 下次権利確定日 = 配当落日 + 1 天（日本的制度，权利落ち日的次日确定）
/// - 一株あたり（一次）= 年間配当 ÷ 一年几次（这只股票以前一年几次，没历史就当 2 次）
/// - 入金日 = 以前「権利確定日 → 入金日」隔了几天，没历史就当 3 个月后
struct DividendPlanImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var stocks: [Stock]
    @Query(sort: \Dividend.recordDate) private var dividends: [Dividend]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var working = false
    @State private var message: String?
    @State private var rows: [PlanRow] = []

    struct PlanRow: Identifiable {
        var id = UUID()
        var codeKey = ""
        var name = ""
        var code = ""
        var shares: Double = 0
        var perYear: Double = 0          // 年間一株あたり
        var timesPerYear: Int = 2        // 一年发几次
        var recordDate = Date()          // 下次権利確定日
        var payDate = Date()             // 推算的入金日
        var payDateKnown = false         // 页面上直接给了将来的入金日
        var include = true
        var exists = false
        var fromTable = false            // 来自电脑版配当表（表里直接有一株あたり）

        /// 一次的一株あたり
        var perShare: Double { timesPerYear > 0 ? perYear / Double(timesPerYear) : perYear }
        var amount: Double { perShare * shares }
        var afterTax: Double { amount * (1 - 0.20315) }
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选择个股截图（可一次选很多张）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                } footer: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("手机：个股页面「市況情報」那一栏（有配当・配当落日・入金予定日）。")
                        Text("电脑：个股页面「配当・優待」那一栏（予想配当情報 / 確定配当情報 两张表）。")
                        Text("识别在本机完成，截图不会上传。")
                    }
                }

                if working {
                    HStack { ProgressView(); Text("识别中…") }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }

                if !rows.isEmpty {
                    Section {
                        ForEach($rows) { $r in
                            rowView($r)
                        }
                    } header: {
                        Text("推算的配当 \(rows.count) 条")
                    } footer: {
                        Text("这些都是推算出来的，先标成「未确认」。金额按「每株 × 现在持有股数」算，股数变了要自己改。确认后到配当清单里点那一条的「确认」。")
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
            #if DEBUG
            .task {
                guard rows.isEmpty else { return }
                guard let dir = UserDefaults.standard.string(forKey: "preloadDivInfo") else { return }
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                    .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }.sorted()
                var datas: [Data] = []
                for n in names { if let d = FileManager.default.contents(atPath: dir + "/" + n) { datas.append(d) } }
                await parse(datas)
            }
            #endif
        }
    }

    // MARK: 行

    @ViewBuilder private func rowView(_ r: Binding<PlanRow>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: r.include).labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(r.wrappedValue.name.isEmpty ? L("未指定") : r.wrappedValue.name)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    if r.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                }
                Text(verbatim: "\(r.wrappedValue.code.isEmpty ? "" : r.wrappedValue.code + " · ")\(Fmt.shares(r.wrappedValue.shares, market: "JP"))")
                    .font(.caption).foregroundStyle(.secondary)
                Text(L("権利 %@ · 入金 %@", Fmt.fullDay(r.wrappedValue.recordDate),
                       r.wrappedValue.payDateKnown ? Fmt.fullDay(r.wrappedValue.payDate) : L("预计 %@", Fmt.fullDay(r.wrappedValue.payDate))))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(L("年間 %@ 円 ÷ %lld 回 = 每株 %@ 円", r.wrappedValue.perYear.formatted(),
                           r.wrappedValue.timesPerYear, r.wrappedValue.perShare.formatted()))
                        .font(.caption2).foregroundStyle(.tertiary)
                    Menu {
                        ForEach(1...4, id: \.self) { n in
                            Button(L("一年 %lld 回", n)) { r.wrappedValue.timesPerYear = n }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                if r.wrappedValue.shares <= 0 {
                    Text("库里还没有这只股票的数量，先导入持仓截图；或者之后在配当里手动改金额。")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.jpy(r.wrappedValue.amount)).font(.callout).monospacedDigit()
                Text(L("税后 %@", Fmt.jpy(r.wrappedValue.afterTax))).font(.caption2).foregroundStyle(.secondary)
            }
        }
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

            // ① 手机版「市況情報」：配当 / 配当落日 / 入金予定日
            let info = DividendInfoParser.parse(got.items, imageSize: got.size)
            if info.isDividendInfoPage {
                found.append(makeRow(code: info.code, name: info.name, perYear: info.perYear,
                                     exDate: info.exDate, lastPay: info.lastPayDate))
                continue
            }

            // ② 电脑版「配当・優待」：予想配当情報 表格（表里直接有每株金额）
            let screen = StockScreenParser.parse(got.items, imageSize: got.size)
            if !screen.dividends.isEmpty {
                let stock = matchStock(code: nil, name: nil, price: screen.dividendPrice)
                let future = screen.dividends.filter { $0.recordDate > Date() }.sorted { $0.recordDate < $1.recordDate }
                let pick = future.first ?? screen.dividends.max { $0.recordDate < $1.recordDate }
                if let p = pick {
                    var row = PlanRow()
                    row.codeKey = stock?.codeKey ?? ""
                    row.name = stock?.name ?? L("未指定")
                    row.code = stock?.code ?? ""
                    row.shares = stock?.shares ?? 0
                    row.perYear = p.perShare
                    row.timesPerYear = 1                  // 表格里给的就是一次的钱
                    row.recordDate = p.recordDate
                    row.payDate = p.payDate != .distantPast ? p.payDate
                        : estimatePay(recordDate: p.recordDate, codeKey: row.codeKey)
                    row.payDateKnown = p.payDate != .distantPast && p.payDate > Date()
                    row.fromTable = true
                    found.append(row)
                }
            }
        }

        guard !found.isEmpty else {
            message = L("这几张图里没认出配当信息。手机请截个股页面的「市況情報」那一栏，电脑请截「配当・優待」那一栏。")
            return
        }
        // 同一只股票只留一条（最新的优先）
        var byKey = [String: PlanRow]()
        for r in found { byKey[r.codeKey.isEmpty ? r.name : r.codeKey] = r }
        rows = Array(byKey.values).sorted { $0.recordDate < $1.recordDate }
        markExisting()
    }

    private func makeRow(code: String, name: String, perYear: Double, exDate: Date?, lastPay: Date?) -> PlanRow {
        let stock = matchStock(code: code, name: name, price: nil)
        var row = PlanRow()
        row.codeKey = stock?.codeKey ?? code
        row.code = code
        row.name = stock?.name ?? (name.isEmpty ? L("未指定") : name)
        row.shares = stock?.shares ?? 0
        row.perYear = perYear
        row.timesPerYear = timesPerYear(codeKey: row.codeKey)
        // 配当落日 = 権利落ち日，権利確定日是它的下一天
        if let ex = exDate {
            row.recordDate = Calendar.current.date(byAdding: .day, value: 1, to: ex) ?? ex
        }
        // 页面上写的「入金予定日」：还在将来就直接用（券商已经定了），过去的说明是上一次的
        if let last = lastPay, last > Date() {
            row.payDate = last
            row.payDateKnown = true
        } else {
            row.payDate = estimatePay(recordDate: row.recordDate, codeKey: row.codeKey)
            row.payDateKnown = false
        }
        return row
    }

    /// 这只股票一年发几次配当：照以前记录里同一年最多几条
    private func timesPerYear(codeKey: String) -> Int {
        let mine = dividends.filter { $0.codeKey == codeKey }
        guard !mine.isEmpty else { return 2 }        // 没历史就按日本最常见的年 2 回
        var perYear = [Int: Int]()
        for d in mine {
            perYear[Calendar.current.component(.year, from: d.recordDate), default: 0] += 1
        }
        return max(1, min(4, perYear.values.max() ?? 1))
    }

    /// 入金日：照以前「権利確定日 → 入金日」隔几天推，没历史就 3 个月后
    private func estimatePay(recordDate: Date, codeKey: String) -> Date {
        DividendPlan.estimate(recordDate: recordDate, codeKey: codeKey, all: dividends)
    }

    private func matchStock(code: String?, name: String?, price: Double?) -> Stock? {
        let open = stocks.filter { !$0.isClosed }
        if let c = code, !c.isEmpty, let s = open.first(where: { $0.code == c }) { return s }
        if let n = name, !n.isEmpty, let s = open.first(where: { $0.name.hasPrefix(String(n.prefix(3))) }) { return s }
        if let p = price, p > 0 {
            return open.min { abs($0.price - p) < abs($1.price - p) }
                .flatMap { abs($0.price - p) < p * 0.02 ? $0 : nil }
        }
        return nil
    }

    private func markExisting() {
        let cal = Calendar.current
        for i in rows.indices {
            rows[i].exists = dividends.contains {
                $0.codeKey == rows[i].codeKey && cal.isDate($0.recordDate, inSameDayAs: rows[i].recordDate)
            }
            rows[i].include = !rows[i].exists
        }
    }

    // MARK: 保存

    private func save() {
        for r in rows where r.include {
            let key = StockSnapshot.dayKey(r.recordDate)
            let uid = "dividend:\(r.codeKey):\(key)"
            let target: Dividend
            if let old = dividends.first(where: { $0.uid == uid }) {
                target = old
            } else {
                target = Dividend(codeKey: r.codeKey, name: r.name, recordDate: r.recordDate,
                                  perShare: r.perShare, shares: r.shares)
                target.uid = uid
                context.insert(target)
            }
            target.name = r.name
            target.perShare = r.perShare
            target.shares = r.shares
            target.amountJPY = r.amount
            target.payDate = r.payDateKnown ? r.payDate : .distantPast
            target.status = 0
            target.needsReview = true            // 等用户确认
            target.source = "shot"
            target.perYearJPY = r.perYear
            target.updatedAt = Date()
        }
        try? context.save()
        dismiss()
    }
}
