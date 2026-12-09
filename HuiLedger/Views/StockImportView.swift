import SwiftUI
import SwiftData
import PhotosUI

/// 券商截图 → 本机识别 → 逐条确认 → 保存成持仓和当天的快照
struct StockImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var stocks: [Stock]
    @Query private var snapshots: [StockSnapshot]
    @Query(sort: \Dividend.recordDate) private var dividends: [Dividend]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var working = false
    @State private var message: String?
    @State private var progress = (done: 0, total: 0)

    @State private var rows: [RowState] = []
    @State private var divs: [DivState] = []
    @State private var snapshotDate = Date()
    @State private var fxRate: Double = 0
    @State private var dateGuessed = false
    @State private var editing: RowState?
    @State private var showResult = false
    /// 这次截图里没出现的持仓（大概是卖掉了），勾上的就按「已卖出」处理
    @State private var missing: [MissingState] = []

    struct MissingState: Identifiable {
        var id = UUID()
        var codeKey = ""
        var name = ""
        var shares: Double = 0
        var market = "JP"
        var include = true
    }

    struct RowState: Identifiable {
        var id = UUID()
        var code = ""
        var name = ""
        var market = "JP"
        var account = ""
        var shares: Double = 0
        var avgCost: Double = 0
        var price: Double = 0
        var currency = "JPY"
        var valueJPY: Double = 0
        var pnlJPY: Double = 0
        var prevPrice: Double = -1
        var include = true
        var isNew = true
        /// 和库里已有记录比：新增 / 有变化 / 没变
        var state: Diff = .new
        var changeNote = ""

        enum Diff { case new, changed, same }

        var codeKey: String { code.isEmpty ? name : code }
        var shareScale: Double { market == "FUND" ? 0.0001 : 1 }
        func value(fx: Double) -> Double { valueJPY > 0 ? valueJPY : price * shares * shareScale * (currency == "USD" ? max(fx, 1) : 1) }
        func cost(fx: Double) -> Double { avgCost * shares * shareScale * (currency == "USD" ? max(fx, 1) : 1) }
        func profit(fx: Double) -> Double { valueJPY > 0 ? pnlJPY : value(fx: fx) - cost(fx: fx) }
    }

    struct DivState: Identifiable {
        var id = UUID()
        var codeKey = ""
        var stockName = ""
        var recordDate = Date()
        var perShare: Double = 0
        var payDate = Date.distantPast
        var confirmed = false
        var include = true
        var shares: Double = 0
        var amount: Double { perShare * shares }
        var exists = false
    }

    private var usableFx: Double { fxRate > 0 ? fxRate : 160 }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选择截图（可一次选很多张）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                } footer: {
                    Text("支持：电脑版「保有商品詳細」、手机版国内股/外貨持仓页、配当・優待页（予想配当 + 確定配当）。识别在本机完成，截图不会上传。同一张截图再导入不会重复。")
                }

                if working {
                    HStack { ProgressView(); Text("识别中 \(progress.done)/\(progress.total)…") }
                }
                if let message { Text(message).foregroundStyle(.secondary) }

                if !rows.isEmpty || !divs.isEmpty {
                    Section {
                        DatePicker("数据日期", selection: $snapshotDate, displayedComponents: .date)
                        if dateGuessed {
                            Text("截图上看不出日期，默认用今天。").font(.caption).foregroundStyle(.secondary)
                        }
                        if rows.contains(where: { $0.currency == "USD" }) {
                            AmountField(title: "汇率（1 美元 = 円）", value: $fxRate)
                        }
                    } header: {
                        Text("存到哪一天")
                    } footer: {
                        Text("每天导入一次，同一天再导入会覆盖那一天，用来画每天的曲线。")
                    }
                }

                if !rows.isEmpty {
                    Section {
                        HStack {
                            Text(verbatim: L("持仓 %lld 只", rows.count)).font(.callout.weight(.medium))
                            Spacer()
                            Button("全选") { setAll(true) }.font(.callout)
                            Text(verbatim: "/").foregroundStyle(.tertiary)
                            Button("全不选") { setAll(false) }.font(.callout)
                        }
                        ForEach($rows) { $r in
                            rowView($r)
                        }
                    } header: {
                        HStack {
                            Text(L("已选 %lld / %lld", rows.filter(\.include).count, rows.count))
                            Spacer()
                            if rows.contains(where: { $0.state == .same }) {
                                Text(L("%lld 只没变化", rows.filter { $0.state == .same }.count))
                            }
                        }
                    } footer: {
                        Text("和库里一样的已经自动取消勾选（标「没变化」），只有新增和改动过的会保存。全部没变化也可以点保存，会记下今天的快照，曲线才连得上。识别错了就点那一行改。")
                    }
                }

                if !missing.isEmpty {
                    Section {
                        HStack {
                            Text(verbatim: L("截图里没有 %lld 只", missing.count)).font(.callout.weight(.medium))
                            Spacer()
                            Button("全选") { setAllMissing(true) }.font(.callout)
                            Text(verbatim: "/").foregroundStyle(.tertiary)
                            Button("全不选") { setAllMissing(false) }.font(.callout)
                        }
                        ForEach($missing) { m in
                            HStack {
                                Toggle("", isOn: m.include).labelsHidden()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.wrappedValue.name).font(.callout.weight(.medium))
                                    Text(verbatim: L("原来 %@", Fmt.shares(m.wrappedValue.shares, market: m.wrappedValue.market)))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if m.wrappedValue.include {
                                    Tag(text: "按已卖出", color: .orange)
                                }
                            }
                        }
                    } header: {
                        Text("这次截图里没有的")
                    } footer: {
                        Text("这几个上次还在、这次截图里没出现，大概卖掉了。勾上就标记成「已卖出」，不再算进持仓和市值。如果这次只截了一部分（比如只截了美股），记得全部取消勾选。")
                    }
                }

                if !divs.isEmpty {
                    Section {
                        ForEach($divs) { $d in
                            divView($d)
                        }
                    } header: {
                        Text("配当金 \(divs.count) 条")
                    } footer: {
                        Text("「入金日」那格是「-」的是还没发的（予想配当）。金额按「每株 × 现在持有股数」算，股数变了要自己改。")
                    }
                }
            }
            .navigationTitle("导入持仓截图")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    // 就算全部「没变化」也能保存——要把今天的快照记下来，曲线才连得上
                    Button("保存") { save() }
                        .disabled(rows.isEmpty && divs.isEmpty)
                }
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await loadPhotos(items) }
            }
            .sheet(item: $editing) { r in
                StockRowEdit(row: $rows[bindingIndex(r)])
            }
            #if DEBUG
            // 仅测试用：-preloadStock <目录> 打开界面时自动读这个目录的截图，方便截图核对
            .task {
                guard rows.isEmpty, divs.isEmpty else { return }
                guard let dir = UserDefaults.standard.string(forKey: "preloadStock") else { return }
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                    .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }.sorted()
                var datas: [Data] = []
                for n in names {
                    if let d = FileManager.default.contents(atPath: dir + "/" + n) { datas.append(d) }
                }
                await parse(datas)
            }
            #endif
        }
    }

    private func bindingIndex(_ r: RowState) -> Int {
        rows.firstIndex { $0.id == r.id } ?? 0
    }

    // MARK: 行显示

    @ViewBuilder private func rowView(_ r: Binding<RowState>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: r.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.wrappedValue.name).font(.callout.weight(.medium)).lineLimit(1)
                    if r.wrappedValue.market == "US" { Tag(text: "美股", color: .blue) }
                    else if r.wrappedValue.market == "FUND" { Tag(text: "基金", color: .purple) }
                    switch r.wrappedValue.state {
                    case .new: Tag(text: "新增", color: .green)
                    case .changed: Tag(text: "有变化", color: .orange)
                    case .same: Tag(text: "没变化", color: .gray)
                    }
                }
                Text(verbatim: "\(r.wrappedValue.code.isEmpty ? "" : r.wrappedValue.code + " · ")\(Fmt.shares(r.wrappedValue.shares, market: r.wrappedValue.market))　\(costLine(r.wrappedValue))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if !r.wrappedValue.changeNote.isEmpty {
                    Text(r.wrappedValue.changeNote).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.jpy(r.wrappedValue.value(fx: usableFx))).font(.callout).monospacedDigit()
                Text(Fmt.signedYen(r.wrappedValue.profit(fx: usableFx)))
                    .font(.caption).foregroundStyle(StockColor.of(r.wrappedValue.profit(fx: usableFx))).monospacedDigit()
            }
            Button { editing = r.wrappedValue } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private func costLine(_ r: RowState) -> String {
        let digits: FloatingPointFormatStyle<Double>.Configuration.Precision =
            r.currency == "USD" ? .fractionLength(2) : .fractionLength(0...2)
        let priceDigits: FloatingPointFormatStyle<Double>.Configuration.Precision =
            r.currency == "USD" ? .fractionLength(2) : .fractionLength(0...1)
        let a = r.avgCost.formatted(.number.precision(digits))
        let p = r.price.formatted(.number.precision(priceDigits))
        let unit = r.currency == "USD" ? " USD" : ""
        return L("成本 %@%@ / 现价 %@%@", a, unit, p, unit)
    }

    @ViewBuilder private func divView(_ d: Binding<DivState>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: d.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(d.wrappedValue.stockName).font(.callout.weight(.medium))
                    Tag(text: d.wrappedValue.confirmed ? "已确定" : "预计",
                        color: d.wrappedValue.confirmed ? .blue : .orange)
                    if d.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                }
                Text(verbatim: "\(Fmt.fullDay(d.wrappedValue.recordDate)) · \(L("每株 %@ 円 × %@", d.wrappedValue.perShare.formatted(), d.wrappedValue.shares.formatted()))")
                    .font(.caption).foregroundStyle(.secondary)
                if d.wrappedValue.payDate != .distantPast {
                    Text(L("入金 %@", Fmt.fullDay(d.wrappedValue.payDate))).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(Fmt.jpy(d.wrappedValue.amount)).font(.callout).monospacedDigit()
        }
    }

    // MARK: 读图

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        working = true; message = nil
        progress = (0, items.count)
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
        Task {
            working = true; message = nil
            progress = (0, datas.count)
            await parse(datas)
            working = false
        }
    }

    private func parse(_ datas: [Data]) async {
        var gotDate: Date?
        var gotFX: Double?
        var gotFXFromRows = false
        var newRows: [StockScreenParser.Row] = []
        var newDivs: [StockScreenParser.DividendRow] = []
        var divPrice: Double?
        for (i, d) in datas.enumerated() {
            defer { progress = (i + 1, datas.count) }
            guard let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { continue }
            let r = StockScreenParser.parse(got.items, imageSize: got.size)
            if let dt = r.date, gotDate == nil { gotDate = dt }
            // 汇率优先级：① 从「时价评价额 ÷ 现价 ÷ 股数」反推的（券商自己用的那个）② 页面上写的
            let rowFx = r.rows.filter { $0.currency == "USD" && $0.valueJPY > 0 && $0.price > 0 && $0.shares > 0 }
                .map { $0.valueJPY / ($0.price * $0.shares) }
                .filter { (80...250).contains($0) }
            if !rowFx.isEmpty {
                if !gotFXFromRows { gotFX = rowFx.reduce(0, +) / Double(rowFx.count); gotFXFromRows = true }
            } else if gotFX == nil, !gotFXFromRows, let fx = r.fxRate {
                gotFX = fx
            }
            newRows += r.rows
            if !r.dividends.isEmpty {
                newDivs.append(contentsOf: r.dividends)
                if divPrice == nil { divPrice = r.dividendPrice }
            }
        }
        guard !newRows.isEmpty || !newDivs.isEmpty else {
            message = L("这张图里没认出持仓或配当。可以试试电脑版的「保有商品詳細（すべて）」页面，横着能看全所有列的截图。")
            return
        }
        // 合并重复行（同一代码 / 同一期权确定日）
        snapshotDate = gotDate ?? Calendar.current.startOfDay(for: Date())
        dateGuessed = gotDate == nil
        fxRate = gotFX ?? 0
        rows = Self.makeRows(newRows, existing: stocks, snapshotDate: snapshotDate)

        // 配当：找对应的股票（截图里只有价格，用价格对上）
        divs = newDivs.map { d in
            var s = DivState()
            s.recordDate = d.recordDate
            s.perShare = d.perShare
            s.payDate = d.payDate
            s.confirmed = d.confirmed
            let match = matchStock(price: divPrice)
            s.codeKey = match?.code ?? rows.first?.code ?? ""
            s.stockName = match?.name ?? rows.first(where: { $0.code == (match?.code ?? "") })?.name ?? L("未指定")
            s.shares = match?.shares ?? rows.first?.shares ?? 0
            return s
        }
        refreshFlags()
    }

    private func matchStock(price: Double?) -> Stock? {
        guard let p = price, p > 0 else { return nil }
        return stocks.filter { !$0.isClosed }.min { abs($0.price - p) < abs($1.price - p) }
            .flatMap { abs($0.price - p) < p * 0.02 ? $0 : nil }
    }

    /// 和已有的数据比对：标出「已存在」
    /// 全选 / 全不选
    private func setAll(_ on: Bool) {
        for i in rows.indices { rows[i].include = on }
    }
    private func setAllMissing(_ on: Bool) {
        for i in missing.indices { missing[i].include = on }
    }

    private func refreshFlags() {
        let byKey = Dictionary(stocks.map { ($0.codeKey, $0) }, uniquingKeysWith: { a, _ in a })
        computeMissing()
        for i in rows.indices {
            rows[i].isNew = byKey[rows[i].codeKey] == nil
            if let old = byKey[rows[i].codeKey] {
                // 手机截图没有日元市值，别把电脑版导入的好数据冲掉
                let sameDay = Calendar.current.isDate(old.snapshotDate, inSameDayAs: snapshotDate)
                if rows[i].valueJPY == 0, sameDay, old.valueJPY > 0 {
                    rows[i].valueJPY = old.valueJPY
                    rows[i].pnlJPY = old.pnlJPY
                }
            }
        }
        let existing = Set(dividends.map(\.uid))
        for i in divs.indices {
            let uid = "dividend:\(divs[i].codeKey):\(StockSnapshot.dayKey(divs[i].recordDate))"
            divs[i].exists = existing.contains(uid)
            divs[i].include = !divs[i].exists
        }
    }

    /// 这次截图里没出现的持仓：上次有、这次没有 → 大概卖掉了
    /// 只在「这次截图覆盖了那个市场」时才提示，免得只截了美股却把日股当成卖掉
    private func computeMissing() {
        let seen = Set(rows.map(\.codeKey))
        let seenMarkets = Set(rows.map(\.market))
        let day = Calendar.current.startOfDay(for: snapshotDate)
        missing = stocks
            .filter { !$0.isClosed && $0.shares > 0 }
            .filter { !seen.contains($0.codeKey) }
            .filter { seenMarkets.contains($0.market) }
            .filter { $0.snapshotDate < day }        // 补导入旧的日子时不提示
            .sorted { $0.marketValueJPY > $1.marketValueJPY }
            .map { st in
                var m = MissingState()
                m.codeKey = st.codeKey; m.name = st.name; m.shares = st.shares; m.market = st.market
                // 基金没有证券代码，截图里那一行少认一个字就整行不见了。这种不自动当「已卖出」，
                // 默认不勾，让用户自己看一下再决定（股票照旧默认勾上）
                m.include = !st.code.trimmingCharacters(in: .whitespaces).isEmpty
                return m
            }
    }

    // MARK: 保存

    private func save() {
        Self.commit(context: context, rows: rows, divs: divs, snapshotDate: snapshotDate, fxRate: fxRate,
                    closing: missing.filter(\.include).map(\.codeKey))
        dismiss()
    }

    /// 保存到数据库（界面和调试测试共用）
    @discardableResult
    static func commit(context: ModelContext, rows: [RowState], divs: [DivState], snapshotDate: Date,
                       fxRate: Double, closing: [String] = []) -> (stocks: Int, snapshots: Int, dividends: Int) {
        let cal = Calendar.current
        // 库里如果已经有多条同一只（账户列不同 / 名字被截断 / 两台机各导一次），先合成一条再比对
        StockDedupe.run(context)
        let stocks = (try? context.fetch(FetchDescriptor<Stock>())) ?? []
        let snapshots = (try? context.fetch(FetchDescriptor<StockSnapshot>())) ?? []
        let dividends = (try? context.fetch(FetchDescriptor<Dividend>())) ?? []
        let day = cal.startOfDay(for: snapshotDate)
        // 用「身份」认同一只，而不是只看 codeKey（老数据 codeKey 可能是被截断的名字）
        var byKey = Dictionary(stocks.map { (StockIdentity.key($0), $0) }, uniquingKeysWith: { a, b in
            a.updatedAt >= b.updatedAt ? a : b
        })
        // 精确对不上时再按「名字折行碎片」找一遍（基金的完整名和碎片名互为包含）。
        // 碎片可能同时套在两只基金上（「ファンド＜購入・換金手数料なし＞」），这时看价格：差 20% 以上不是同一只
        func findStock(_ ident: String, price: Double = 0) -> Stock? {
            if let s = byKey[ident] { return s }
            let cands = byKey.filter { StockIdentity.same($0.key, ident) }.map { $0.value }
            if cands.isEmpty { return nil }
            if cands.count == 1 {
                // 只有一条像的也要对价格（碎片名可能被另一只基金占了）
                let c = cands[0]
                if price > 0, c.price > 0, abs(c.price - price) / price > 0.2 { return nil }
                return c
            }
            if price > 0 {
                let near = cands.filter { $0.price <= 0 || abs($0.price - price) / price <= 0.2 }
                if near.count == 1 { return near[0] }
                if let best = near.min(by: { abs($0.price - price) < abs($1.price - price) }) { return best }
            }
            return nil
        }

        // ① 持仓
        for r in rows where r.include {
            let s: Stock
            let ident = StockIdentity.key(code: r.code, name: r.name)
            if let old = findStock(ident, price: r.price) {
                s = old
            } else {
                s = Stock(code: r.code, name: r.name, market: r.market, currency: r.currency)
                s.codeKey = StockIdentity.key(code: r.code, name: r.name)
                context.insert(s)
                byKey[StockIdentity.key(code: r.code, name: r.name)] = s
            }
            if !r.code.isEmpty { s.code = r.code }
            // 名字：别用手机截图那种被截断的（「WECエナ・・」）盖掉完整名
            if !r.name.isEmpty, !r.name.contains("…"), !r.name.contains("・…") { s.name = r.name }
            s.market = r.market
            s.account = r.account
            s.shares = r.shares
            s.avgCost = r.avgCost
            s.price = r.price
            s.currency = r.currency
            s.prevPrice = r.prevPrice
            s.valueJPY = r.valueJPY
            s.pnlJPY = r.pnlJPY
            s.dayChangeJPY = r.prevPrice > 0 ? (r.price - r.prevPrice) * r.shares * r.shareScale * (r.currency == "USD" ? max(fxRate, 1) : 1) : 0
            if r.currency == "USD", fxRate > 0 { s.fxRate = fxRate }
            // key 留住更完整的那个：名字被 OCR 折行的碎片（「ファンド＜…＞」）不要盖掉完整名
            if s.codeKey.isEmpty || !StockIdentity.same(s.codeKey, ident) || ident.count >= s.codeKey.count {
                s.codeKey = ident
            }
            s.snapshotDate = day
            s.isClosed = false
        }

        // 没勾的（没变化的）也记一下「今天见过」，下次才不会被当成卖掉了；
        // 之前在别的截图里被误标成「已卖出」的，这次截图里有就恢复成持有
        for r in rows where !r.include {
            if let st = findStock(StockIdentity.key(code: r.code, name: r.name), price: r.price) {
                st.snapshotDate = day
                st.isClosed = false
            }
        }

        // ①-2 截图里没有的：标记成已卖出（数量清零）
        for key in closing {
            let ident = StockIdentity.key(code: "", name: key)
            guard let st = findStock(key) ?? findStock(ident), !st.isClosed else { continue }
            st.shares = 0
            st.isClosed = true
            st.snapshotDate = day
            st.updatedAt = Date()
        }

        // ② 当天的快照
        let key = StockSnapshot.dayKey(day)
        let snap: StockSnapshot
        if let old = snapshots.first(where: { $0.uid == "stock-snap:\(key)" }) {
            snap = old
        } else {
            snap = StockSnapshot(date: day)
            context.insert(snap)
        }
        let active = byKey.values.filter { !$0.isClosed && $0.shares > 0 }
        snap.date = day
        snap.totalValueJPY = active.reduce(0) { $0 + $1.marketValueJPY }
        snap.totalCostJPY = active.reduce(0) { $0 + $1.costJPY }
        snap.totalPnlJPY = active.reduce(0) { $0 + $1.profitJPY }
        snap.dayChangeJPY = active.reduce(0) { $0 + $1.dayChange }
        StockSnapshotLine.rebuild(snap, lines: active.map {
            .init(uid: "line:\(key):\($0.codeKey)", codeKey: $0.codeKey, name: $0.name,
                  valueJPY: $0.marketValueJPY, pnlJPY: $0.profitJPY)
        }, in: context)

        // ③ 配当（同一期权确定日只留一条，取更确定的那份）
        var divCount = 0
        var divByUid = Dictionary(dividends.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for d in divs where d.include {
            let uid = "dividend:\(d.codeKey):\(StockSnapshot.dayKey(d.recordDate))"
            let target: Dividend
            if let old = divByUid[uid] {
                target = old
                // 已经登记的比这次更确定（入金 > 确定 > 预计）就保留原来的状态
                let newStatus = d.payDate == .distantPast ? (d.confirmed ? 1 : 0) : (d.payDate <= Date() ? 2 : 1)
                if old.status > newStatus { continue }
            } else {
                target = Dividend(codeKey: d.codeKey, name: d.stockName, recordDate: d.recordDate,
                                  perShare: d.perShare, shares: d.shares)
                context.insert(target)
                divByUid[uid] = target
            }
            // 美股的一株配当是美元：按汇率换成日元再存（以前直接当日元存，P&G 变成「5 円」）
            let owner = findStock(d.codeKey)
            let fx = owner?.currency == "USD" ? (owner?.fx ?? 160) : 1
            target.perShare = d.perShare * fx
            target.shares = d.shares
            target.amountJPY = d.perShare * fx * d.shares
            target.currency = owner?.currency ?? "JPY"
            target.payDate = d.payDate
            target.status = d.payDate == .distantPast ? (d.confirmed ? 1 : 0) : (d.payDate <= Date() ? 2 : 1)
            target.updatedAt = Date()
            divCount += 1
        }
        try? context.save()
        // 导入之后可能又留下来一条老碎片（同一只被认成两行），再合一次，一次导入就收敛
        StockDedupe.run(context)
        let alive = ((try? context.fetch(FetchDescriptor<Stock>())) ?? []).filter { !$0.isClosed && $0.shares > 0 }
        return (alive.count, 1, divCount)
    }

    /// 把解析结果转成确认界面用的行（界面和调试测试共用）
    static func makeRows(_ parsed: [StockScreenParser.Row], existing: [Stock], snapshotDate: Date) -> [RowState] {
        var merged: [String: RowState] = [:]
        for r in parsed {
            var s = RowState()
            s.code = r.code; s.name = r.name; s.market = r.market; s.account = r.account
            s.shares = r.shares; s.avgCost = r.avgCost; s.price = r.price; s.currency = r.currency
            s.valueJPY = r.valueJPY; s.pnlJPY = r.pnlJPY; s.prevPrice = r.prevPrice
            let k = s.codeKey
            if let old = merged[k] {
                if old.valueJPY == 0 && s.valueJPY > 0 { merged[k] = s }
            } else {
                merged[k] = s
            }
        }
        var out = merged.values.sorted { $0.value(fx: 160) > $1.value(fx: 160) }

        // 同一只占了两行（账户列不同 / 名字被 OCR 折行截断，基金最常见）→ 合成一行，数量和金额相加
        let identGroups = StockIdentity.clusters(out.map { StockIdentity.key(code: $0.code, name: $0.name) })
        func identGroup(_ r: RowState) -> (String, [String])? {
            let k = StockIdentity.key(code: r.code, name: r.name)
            return identGroups.first { $0.value.contains(k) }.map { ($0.key, $0.value) }
        }
        if identGroups.contains(where: { $0.value.count > 1 }) {
            var combined: [RowState] = []
            var done = Set<String>()
            for r in out {
                guard let (rep, keys) = identGroup(r) else { combined.append(r); continue }
                let group = out.filter { keys.contains(StockIdentity.key(code: $0.code, name: $0.name)) }
                guard group.count > 1 else {
                    if done.insert(rep).inserted { combined.append(r) }
                    continue
                }
                guard done.insert(rep).inserted else { continue }
                // 基准取市值最大的那条（它的名字和账户通常最完整）
                var base = group.max { $0.valueJPY < $1.valueJPY } ?? group[0]
                let others = group.filter { $0.id != base.id }
                let addShares = others.reduce(0.0) { $0 + $1.shares }
                let addValue = others.reduce(0.0) { $0 + $1.valueJPY }
                let addPnl = others.reduce(0.0) { $0 + $1.pnlJPY }
                let addCostJPY = others.reduce(0.0) { $0 + $1.cost(fx: 160) }
                let totalShares = base.shares + addShares
                if totalShares > 0 {
                    let costJPY = base.cost(fx: 160) + addCostJPY
                    base.avgCost = costJPY / (totalShares * base.shareScale * (base.currency == "USD" ? 160 : 1))
                    base.shares = totalShares
                }
                base.valueJPY += addValue
                base.pnlJPY += addPnl
                // 名字取最长的那个（OCR 折行的碎片名不要盖掉完整名）
                if let longName = group.map(\.name).max(by: { $0.count < $1.count }) { base.name = longName }
                // 账户名不丢：两个不同账户就用「特定 + NISA」这样表示
                let accounts = Set(group.map(\.account).filter { !$0.isEmpty })
                if accounts.count > 1 { base.account = accounts.sorted().joined(separator: " + ") }
                combined.append(base)
            }
            out = combined
        }
        let byKey = Dictionary(existing.map { (StockIdentity.key($0), $0) }, uniquingKeysWith: { a, b in
            a.updatedAt >= b.updatedAt ? a : b
        })
        for i in out.indices {
            guard let old = byKey[StockIdentity.key(code: out[i].code, name: out[i].name)] else {
                out[i].isNew = true
                out[i].state = .new
                out[i].include = true
                continue
            }
            out[i].isNew = false
            let sameDay = Calendar.current.isDate(old.snapshotDate, inSameDayAs: snapshotDate)
            if out[i].valueJPY == 0, sameDay, old.valueJPY > 0 {
                out[i].valueJPY = old.valueJPY
                out[i].pnlJPY = old.pnlJPY
            }
            // 和库里比：股数 / 成本 / 现价 / 是否有市值，全一样就算「没变」，不用再确认
            let same = abs(out[i].shares - old.shares) < 0.0001
                && abs(out[i].avgCost - old.avgCost) < 0.005
                && abs(out[i].price - old.price) < 0.005
                && out[i].currency == old.currency
                && (out[i].valueJPY == 0 || abs(out[i].valueJPY - old.valueJPY) < 0.5)
            if same {
                out[i].state = .same
                out[i].include = false
            } else {
                out[i].state = .changed
                out[i].include = true
                var notes: [String] = []
                if abs(out[i].shares - old.shares) >= 0.0001 {
                    notes.append(L("股数 %@ → %@", Fmt.shares(old.shares, market: old.market), Fmt.shares(out[i].shares, market: out[i].market)))
                }
                if abs(out[i].avgCost - old.avgCost) >= 0.005 {
                    notes.append(L("成本 %@ → %@", old.avgCost.formatted(), out[i].avgCost.formatted()))
                }
                if abs(out[i].price - old.price) >= 0.005 {
                    notes.append(L("现价 %@ → %@", old.price.formatted(), out[i].price.formatted()))
                }
                out[i].changeNote = notes.joined(separator: " · ")
            }
        }
        return out
    }
}

/// 单行修改
struct StockRowEdit: View {
    @Binding var row: StockImportView.RowState
    @Environment(\.dismiss) private var dismiss
    @State private var original: StockImportView.RowState?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $row.name)
                    TextField("代码", text: $row.code)
                    Picker("市场", selection: $row.market) {
                        Text("日股").tag("JP")
                        Text("美股").tag("US")
                        Text("基金").tag("FUND")
                    }
                    Picker("币种", selection: $row.currency) {
                        Text("日元").tag("JPY")
                        Text("美元").tag("USD")
                    }
                }
                Section {
                    AmountField(title: "持有数量", value: $row.shares)
                    AmountField(title: "平均成本", value: $row.avgCost)
                    AmountField(title: "现价", value: $row.price)
                }
                Section {
                    AmountField(title: "市值（円）", value: $row.valueJPY)
                    AmountField(title: "盈亏（円）", value: $row.pnlJPY)
                } footer: {
                    Text("市值留 0 就按「数量 × 现价」自己算。")
                }
            }
            .sheetForm()
            .navigationTitle("修改这一行")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 不保存直接退出：把这一行改回原样
                    Button("关闭") {
                        if let o = original { row = o }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { if original == nil { original = row } }
        }
    }
}
