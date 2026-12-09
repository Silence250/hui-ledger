import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - 导入券商 CSV（配当金 / 已实现损益）

/// 选券商导出的 CSV（Shift-JIS 也能读），在本机解析后逐条确认再存
struct TradeImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var dividends: [Dividend]
    @Query private var realized: [RealizedPL]

    @State private var picking = false
    @State private var results: [TradeCSV.Result] = []
    @State private var working = false

    private var allDividends: [TradeCSV.DividendRow] { results.flatMap(\.dividends) }
    private var allRealized: [TradeCSV.RealizedRow] { results.flatMap(\.realized) }
    private var errors: [String] { results.compactMap { r in r.error.map { "\(r.fileName)：\($0)" } } }
    private var nothingPicked: Bool { results.isEmpty }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    Button { picking = true } label: {
                        Label("选择券商导出的 CSV 文件", systemImage: "doc.badge.plus")
                    }
                    .disabled(working)
                } footer: {
                    Text("支持：配当金・分配金・優待金一覧、実現損益（国内株式 / 投資信託 / 米国株式）。可以一次选多个文件。识别在本机完成，文件不会上传。同一批数据再导入不会重复。")
                }

                if working {
                    HStack { ProgressView(); Text("读取中…") }
                }

                ForEach(errors, id: \.self) { e in
                    Text(e).font(.callout).foregroundStyle(.orange)
                }

                if results.contains(where: { $0.skipped > 0 }) {
                    Text(L("有 %lld 行没导入：NISA 定投里的美股配当被再投资了、没有现金入账；或是合计行。", results.reduce(0) { $0 + $1.skipped }))
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !allDividends.isEmpty {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            StatCell(title: "笔数", value: String(allDividends.count))
                            StatCell(title: "税前", value: Fmt.jpy(allDividends.reduce(0) { $0 + $1.amountJPY }))
                            StatCell(title: "到手", value: Fmt.jpy(allDividends.reduce(0) { $0 + $1.netJPY }))
                        }
                        HStack {
                            Text(verbatim: L("已选 %lld / %lld", allDividends.filter(\.include).count, allDividends.count))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("全选") { setAllDividends(true) }.font(.callout)
                            Text(verbatim: "/").foregroundStyle(.tertiary)
                            Button("全不选") { setAllDividends(false) }.font(.callout)
                        }
                        ForEach(results.indices, id: \.self) { ri in
                            if !results[ri].dividends.isEmpty {
                                Text(results[ri].kind?.title ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(results[ri].dividends.indices, id: \.self) { di in
                                dividendRow($results[ri].dividends[di])
                            }
                        }
                    } header: {
                        Text(L("配当金 %lld 条", allDividends.count))
                    } footer: {
                        Text("CSV 里只有入金日，没有権利確定日；入库后显示为「入金 X」。")
                    }
                }

                if !allRealized.isEmpty {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            StatCell(title: "笔数", value: String(allRealized.count))
                            StatCell(title: "卖出额", value: Fmt.jpy(allRealized.filter(\.isSell).reduce(0) { $0 + $1.amountJPY }))
                            StatCell(title: "已实现损益", value: Fmt.signedYen(allRealized.reduce(0) { $0 + $1.profitJPY }))
                        }
                        HStack {
                            Text(verbatim: L("已选 %lld / %lld", allRealized.filter(\.include).count, allRealized.count))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("全选") { setAllRealized(true) }.font(.callout)
                            Text(verbatim: "/").foregroundStyle(.tertiary)
                            Button("全不选") { setAllRealized(false) }.font(.callout)
                        }
                        ForEach(results.indices, id: \.self) { ri in
                            if !results[ri].realized.isEmpty {
                                Text(results[ri].kind?.title ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(results[ri].realized.indices, id: \.self) { xi in
                                realizedRow($results[ri].realized[xi])
                            }
                        }
                    } header: {
                        Text(L("已实现损益 %lld 条", allRealized.count))
                    } footer: {
                        Text("这些是已经卖掉的成交记录，不会改动「持仓」里现在还有的股票。")
                    }
                }
            }
            .navigationTitle("导入 CSV")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled((allDividends.filter(\.include).isEmpty && allRealized.filter(\.include).isEmpty))
                }
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [.commaSeparatedText, .plainText, .text, .data],
                          allowsMultipleSelection: true) { result in
                handle(result)
            }
            #if DEBUG
            // 仅测试用：-preloadCSV <目录> 打开界面时自动读这个目录的 CSV，方便截图核对
            .task {
                guard results.isEmpty else { return }
                guard let dir = UserDefaults.standard.string(forKey: "preloadCSV") else { return }
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                    .filter { $0.lowercased().hasSuffix(".csv") }.sorted()
                var got: [TradeCSV.Result] = []
                for n in names {
                    guard let d = FileManager.default.contents(atPath: dir + "/" + n) else { continue }
                    got.append(TradeCSV.parse(data: d, fileName: n))
                }
                results = got
                markExisting()
            }
            #endif
        }
    }

    // MARK: 行显示

    @ViewBuilder private func dividendRow(_ d: Binding<TradeCSV.DividendRow>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: d.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(d.wrappedValue.name).font(.callout.weight(.medium)).lineLimit(1)
                    if d.wrappedValue.market == "US" { Tag(text: "美股", color: .blue) }
                    else if d.wrappedValue.market == "FUND" { Tag(text: "基金", color: .purple) }
                    if !d.wrappedValue.account.isEmpty { Tag(text: LocalizedStringKey(d.wrappedValue.account), color: .gray) }
                    if d.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                }
                Text(verbatim: "\(Fmt.fullDay(d.wrappedValue.payDate)) · \(sharesText(d.wrappedValue))")
                    .font(.caption).foregroundStyle(.secondary)
                if d.wrappedValue.taxJPY > 0 || d.wrappedValue.foreignTaxJPY > 0 {
                    Text(L("税 %@（其中外国税 %@）", Fmt.jpy(d.wrappedValue.taxJPY), Fmt.jpy(d.wrappedValue.foreignTaxJPY)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.jpy(d.wrappedValue.netJPY > 0 ? d.wrappedValue.netJPY : d.wrappedValue.amountJPY))
                    .font(.callout).monospacedDigit()
                Text(d.wrappedValue.netJPY > 0 ? L("税前 %@", Fmt.jpy(d.wrappedValue.amountJPY)) : L("未入金"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func sharesText(_ d: TradeCSV.DividendRow) -> String {
        let unit = d.market == "FUND" ? L("%@ 口") : L("%@ 股")
        // 単価[円/現地通貨]：美股那一列是美元
        let price = d.perShare.formatted() + (d.market == "US" ? " USD" : L(" 円"))
        return String(format: unit, d.shares.formatted()) + " · " + L("每株 %@", price)
    }

    @ViewBuilder private func realizedRow(_ x: Binding<TradeCSV.RealizedRow>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: x.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(x.wrappedValue.name).font(.callout.weight(.medium)).lineLimit(1)
                    Tag(text: LocalizedStringKey(x.wrappedValue.isSell ? "卖出" : "买入"),
                        color: x.wrappedValue.isSell ? .orange : .blue)
                    if x.wrappedValue.market == "US" { Tag(text: "美股", color: .blue) }
                    else if x.wrappedValue.market == "FUND" { Tag(text: "基金", color: .purple) }
                    if x.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                }
                Text(verbatim: "\(Fmt.fullDay(x.wrappedValue.tradeDate)) · \(x.wrappedValue.quantity.formatted()) · \(x.wrappedValue.priceNative.formatted())\(x.wrappedValue.currency == "USD" ? " USD" : "")")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                if !x.wrappedValue.account.isEmpty {
                    Text(x.wrappedValue.account).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.signedYen(x.wrappedValue.profitJPY))
                    .font(.callout).monospacedDigit().foregroundStyle(StockColor.of(x.wrappedValue.profitJPY))
                Text(Fmt.jpy(x.wrappedValue.amountJPY)).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 读文件

    private func handle(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result else { return }
        working = true
        Task {
            var got: [TradeCSV.Result] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    var r = TradeCSV.Result()
                    r.fileName = url.lastPathComponent
                    r.error = L("读不了这个文件")
                    got.append(r)
                    continue
                }
                got.append(TradeCSV.parse(data: data, fileName: url.lastPathComponent))
            }
            results = got
            // 已经登记过的先取消勾选
            markExisting()
            working = false
        }
    }

    private func setAllDividends(_ on: Bool) {
        for ri in results.indices {
            for di in results[ri].dividends.indices { results[ri].dividends[di].include = on }
        }
    }
    private func setAllRealized(_ on: Bool) {
        for ri in results.indices {
            for xi in results[ri].realized.indices { results[ri].realized[xi].include = on }
        }
    }

    /// 库里已有的：配当按「同一只 + 同一天入金 + 同金额」，已实现损益按成交内容一对一抵掉
    private func markExisting() {
        var divPool = [String: Int]()
        for d in dividends { divPool[divKey(d.codeKey, d.payDate, d.amountJPY), default: 0] += 1 }
        var rplPool = [String: Int]()
        for r in realized { rplPool[realizedKey(r), default: 0] += 1 }
        for ri in results.indices {
            for di in results[ri].dividends.indices {
                let key = divKey(results[ri].dividends[di].codeKey, results[ri].dividends[di].payDate,
                                 results[ri].dividends[di].amountJPY)
                if let n = divPool[key], n > 0 {
                    divPool[key] = n - 1
                    results[ri].dividends[di].include = false
                    results[ri].dividends[di].exists = true
                }
            }
            for xi in results[ri].realized.indices {
                let k = realizedKey(results[ri].realized[xi])
                if let n = rplPool[k], n > 0 {
                    rplPool[k] = n - 1
                    results[ri].realized[xi].include = false
                    results[ri].realized[xi].exists = true
                }
            }
        }
    }

    /// 同一天同一只可能有两笔（不同单价），金额一起构成键
    private func divKey(_ codeKey: String, _ date: Date, _ amount: Double) -> String {
        "\(codeKey)|\(StockSnapshot.dayKey(date))|\(Int(amount.rounded()))"
    }

    private func realizedKey(_ x: RealizedPL) -> String {
        "\(x.market)|\(x.codeKey)|\(StockSnapshot.dayKey(x.tradeDate))|\(x.quantity)|\(x.amountJPY)|\(x.profitJPY)"
    }
    private func realizedKey(_ x: TradeCSV.RealizedRow) -> String {
        "\(x.market)|\(x.codeKey)|\(StockSnapshot.dayKey(x.tradeDate))|\(x.quantity)|\(x.amountJPY)|\(x.profitJPY)"
    }

    // MARK: 保存

    private func save() {
        // 和库里已有的比一比：同一笔配当 / 同一笔买卖只记一次，重复导入不会翻倍
        var existingDivKeys = Set(dividends.map(\.dedupeKey))
        // 按「条数」比：同一天同一只、数量金额都一样的卖出本来就可能有两笔（券商 CSV 里就是两行），
        // 用集合去重会把第二笔吃掉；库里已有几条就跳过几条，多出来的才新增
        var existingRplCount: [String: Int] = [:]
        for x in realized { existingRplCount[x.dedupeKey, default: 0] += 1 }
        // 预览时已经标成「已登记」的那几行已经抵掉了库里的同样条数，这里不能再抵一次
        for r in results {
            for x in r.realized where x.exists {
                let key = RealizedPL.dedupeKey(market: x.market, codeKey: x.codeKey, code: x.code,
                                              date: x.tradeDate, quantity: x.quantity,
                                              amountJPY: x.amountJPY, profitJPY: x.profitJPY)
                if let n = existingRplCount[key], n > 0 { existingRplCount[key] = n - 1 }
            }
        }
        for r in results where r.kind?.isDividend ?? false {
            for d in r.dividends where d.include {
                let newUid = "dividend:csv:\(d.codeKey):\(StockSnapshot.dayKey(d.payDate)):\(Int(d.amountJPY.rounded()))"
                let key = Dividend.dedupeKey(codeKey: d.codeKey, name: d.name, date: d.payDate, amountJPY: d.amountJPY)
                if existingDivKeys.contains(key) { continue }
                existingDivKeys.insert(key)
                let x = Dividend(codeKey: d.codeKey, name: d.name, recordDate: d.payDate,
                                 perShare: d.perShare, shares: d.shares)
                x.kind = d.kind
                x.account = d.account
                x.currency = d.currency
                x.amountJPY = d.amountJPY
                x.grossJPY = d.grossJPY
                x.foreignTaxJPY = d.foreignTaxJPY
                x.taxJPY = d.taxJPY
                x.netJPY = d.netJPY
                x.payDate = d.payDate
                x.status = d.payDate <= Date() ? 2 : 1
                x.recordDateKnown = false
                x.source = "csv"
                // 同一天同一只可能有两笔，uid 带上金额才不会撞
                x.uid = "dividend:csv:\(d.codeKey):\(StockSnapshot.dayKey(d.payDate)):\(Int(d.amountJPY.rounded()))"
                context.insert(x)
            }
        }

        for r in results {
            for x in r.realized where x.include {
                let key = RealizedPL.dedupeKey(market: x.market, codeKey: x.codeKey, code: x.code,
                                              date: x.tradeDate, quantity: x.quantity,
                                              amountJPY: x.amountJPY, profitJPY: x.profitJPY)
                if let n = existingRplCount[key], n > 0 { existingRplCount[key] = n - 1; continue }
                let m = RealizedPL(tradeDate: x.tradeDate, code: x.code, name: x.name, market: x.market,
                                   side: x.isSell ? 1 : 0, quantity: x.quantity, profitJPY: x.profitJPY)
                m.settleDate = x.settleDate
                m.account = x.account
                m.priceNative = x.priceNative
                m.currency = x.currency
                m.amountJPY = x.amountJPY
                m.costJPY = x.costJPY
                m.fxRate = x.fxRate
                m.codeKey = x.codeKey
                m.source = "csv"
                context.insert(m)
            }
        }

        try? context.save()
        dismiss()
    }
}

// MARK: - 收益记录（已实现损益）

struct RealizedListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \RealizedPL.tradeDate, order: .reverse) private var items: [RealizedPL]
    @State private var year: Int = Calendar.current.component(.year, from: Date())
    @State private var importing = false
    @State private var shotImporting = false

    private var years: [Int] {
        let s = Set(items.map { Calendar.current.component(.year, from: $0.tradeDate) })
        return Array(s.union([Calendar.current.component(.year, from: Date())])).sorted(by: >)
    }
    private var shown: [RealizedPL] {
        items.filter { Calendar.current.component(.year, from: $0.tradeDate) == year }
    }
    private var sells: [RealizedPL] { shown.filter(\.isSell) }
    private var profit: Double { sells.reduce(0) { $0 + $1.profitJPY } }
    private var soldAmount: Double { sells.reduce(0) { $0 + $1.amountJPY } }
    private var winCount: Int { sells.filter { $0.profitJPY > 0 }.count }

    var body: some View {
        AppList {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    StatCell(title: "已实现损益", value: Fmt.signedYen(profit), sub: Fmt.pct(soldAmount > 0 ? profit / soldAmount : 0))
                    StatCell(title: "卖出额", value: Fmt.jpy(soldAmount), sub: L("%lld 笔", sells.count))
                    StatCell(title: "赚 / 亏", value: L("%lld / %lld", winCount, sells.count - winCount),
                             sub: L("胜率 %@", Fmt.ratio(sells.isEmpty ? 0 : Double(winCount) / Double(sells.count))))
                }
                Picker("年份", selection: $year) {
                    ForEach(years, id: \.self) { Text(verbatim: String($0) + L(" 年")).tag($0) }
                }
            }

            if !byMarket.isEmpty {
                Section("按市场") {
                    ForEach(byMarket, id: \.0) { row in
                        HStack {
                            Text(row.0).font(.callout)
                            Spacer()
                            Text(Fmt.signedYen(row.1)).font(.callout.monospacedDigit())
                                .foregroundStyle(StockColor.of(row.1))
                            Text(L("%lld 笔", row.2)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                if shown.isEmpty {
                    Text("这一年还没有记录").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(shown) { x in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(x.name).font(.callout).lineLimit(1)
                                Tag(text: LocalizedStringKey(x.sideTitle),
                                    color: x.isSell ? .orange : .blue)
                            }
                            Text(verbatim: "\(Fmt.fullDay(x.tradeDate)) · \(x.quantity.formatted()) · \(x.priceNative.formatted())\(x.currency == "USD" ? " USD" : "")"
                                + (x.account.isEmpty ? "" : " · " + x.account))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(x.isSell ? Fmt.signedYen(x.profitJPY) : "—")
                                .font(.callout).monospacedDigit()
                                .foregroundStyle(x.isSell ? StockColor.of(x.profitJPY) : .secondary)
                            Text(Fmt.jpy(x.amountJPY)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { context.delete(x) } label: { Label("删除", systemImage: "trash") }
                    }
                }
            } header: {
                Text(L("%@ 成交", Fmt.year(year)))
            }
        }
        .navigationTitle("收益记录")
        .appChrome()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { shotImporting = true } label: { Label("从截图导入", systemImage: "photo.on.rectangle.angled") }
                    Button { importing = true } label: { Label("导入券商 CSV", systemImage: "square.and.arrow.down") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $importing) { TradeImportView() }
        .sheet(isPresented: $shotImporting) { RealizedShotImportView() }
    }

    private var byMarket: [(String, Double, Int)] {
        let groups = Dictionary(grouping: sells) { $0.market }
        return groups.map { (m, list) in
            (m == "US" ? L("美股") : m == "FUND" ? L("基金") : L("日股"),
             list.reduce(0) { $0 + $1.profitJPY }, list.count)
        }.sorted { abs($0.1) > abs($1.1) }
    }
}
