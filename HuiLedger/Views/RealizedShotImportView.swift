import SwiftUI
import SwiftData
import PhotosUI

/// 从券商「実現損益」列表截图导入成交记录。
///
/// 截图的列表里没有成交日期（只有页面刷新时间），所以默认用截图那天，
/// 每一条都可以单独改。同一笔再次导入会自动跳过。
struct RealizedShotImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var stocks: [Stock]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var working = false
    @State private var message: String?
    @State private var rows: [ShotRow] = []
    @State private var defaultDate = Date()
    @State private var dateGuessed = true

    struct ShotRow: Identifiable {
        var id = UUID()
        var code = ""
        var name = ""
        var isSell = true
        var quantity: Double = 0
        var price: Double = 0
        var profitJPY: Double = 0
        var tradeDate = Date()
        var include = true
        var exists = false

        var codeKey: String { code.isEmpty ? name : code }
        var amountJPY: Double { quantity * price }
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选择「実現損益」截图", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                } footer: {
                    Text("把手机关户页面「実現損益」那一栏截图（能看到名称、买卖、损益、数量、单价就行），可一次选多张。识别在本机完成，截图不会上传。同一批再导入不会重复。")
                }

                if working {
                    HStack { ProgressView(); Text("识别中…") }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }

                if !rows.isEmpty {
                    Section {
                        DatePicker("成交日", selection: $defaultDate, displayedComponents: .date)
                        if dateGuessed {
                            Text("这个列表里没有成交日期，默认用截图那天。更早成交的点下面那行改。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("存到哪一天")
                    }

                    Section {
                        HStack {
                            Text(verbatim: L("已选 %lld / %lld", rows.filter(\.include).count, rows.count))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("全选") { for i in rows.indices { rows[i].include = true } }.font(.callout)
                            Text(verbatim: "/").foregroundStyle(.tertiary)
                            Button("全不选") { for i in rows.indices { rows[i].include = false } }.font(.callout)
                        }
                        ForEach($rows) { $r in
                            rowView($r)
                        }
                    } header: {
                        Text("成交 \(rows.count) 笔")
                    } footer: {
                        Text("合计 \(Fmt.signedYen(rows.filter(\.include).reduce(0) { $0 + $1.profitJPY }))")
                    }
                }
            }
            .navigationTitle("导入收益截图")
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
            .onChange(of: defaultDate) { _, d in
                if dateGuessed { for i in rows.indices { rows[i].tradeDate = d } }
            }
            #if DEBUG
            .task {
                guard rows.isEmpty else { return }
                guard let dir = UserDefaults.standard.string(forKey: "preloadRealized") else { return }
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                    .filter { $0.lowercased().hasSuffix(".png") || $0.lowercased().hasSuffix(".jpg") }.sorted()
                var datas: [Data] = []
                for n in names { if let d = FileManager.default.contents(atPath: dir + "/" + n) { datas.append(d) } }
                await parse(datas)
            }
            #endif
        }
    }

    @ViewBuilder private func rowView(_ r: Binding<ShotRow>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: r.include).labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.wrappedValue.name.isEmpty ? L("未指定") : r.wrappedValue.name)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    Tag(text: r.wrappedValue.isSell ? "卖出" : "买入", color: r.wrappedValue.isSell ? .orange : .blue)
                    if r.wrappedValue.exists { Tag(text: "已存在", color: .gray) }
                }
                Text(verbatim: "\(r.wrappedValue.code.isEmpty ? "" : r.wrappedValue.code + " · ")\(r.wrappedValue.quantity.formatted()) · \(r.wrappedValue.price.formatted())")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.signedYen(r.wrappedValue.profitJPY)).font(.callout).monospacedDigit()
                    .foregroundStyle(StockColor.of(r.wrappedValue.profitJPY))
                DatePicker("", selection: r.tradeDate, displayedComponents: .date).labelsHidden()
                    .fixedSize()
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
        var found: [ShotRow] = []
        var gotDate: Date?
        for d in datas {
            guard let got = try? OCRService.recognizeItemsWithSize(imageData: d) else { continue }
            let r = RealizedScreenParser.parse(got.items, imageSize: got.size)
            if let dt = r.date, gotDate == nil { gotDate = dt }
            for x in r.rows {
                var row = ShotRow()
                row.code = x.code
                row.name = x.name
                row.isSell = x.isSell
                row.quantity = x.quantity
                row.price = x.price
                row.profitJPY = x.profitJPY
                found.append(row)
            }
        }
        // 名称被截断（「明治ホールデ・・・」）就用我们库里的全名
        let known = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
        for i in found.indices {
            let code = found[i].code
            if let full = known.first(where: { $0.codeKey == code && $0.name.count > found[i].name.count })?.name {
                found[i].name = full
            } else if let full = stocks.first(where: { $0.code == code && $0.name.count > found[i].name.count })?.name {
                found[i].name = full
            }
        }
        guard !found.isEmpty else {
            message = L("这几张图里没认出成交记录。请截券商 App「実現損益」那一栏的列表。")
            return
        }
        let day = gotDate ?? Calendar.current.startOfDay(for: Date())
        defaultDate = day
        dateGuessed = gotDate == nil
        for i in found.indices { found[i].tradeDate = day }
        rows = found
        markExisting()
    }

    private func markExisting() {
        let existing = (try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []
        for i in rows.indices {
            rows[i].exists = existing.contains {
                $0.codeKey == rows[i].codeKey && abs($0.quantity - rows[i].quantity) < 0.01
                    && abs($0.priceNative - rows[i].price) < 0.01
                    && abs($0.profitJPY - rows[i].profitJPY) < 0.5
            }
            rows[i].include = !rows[i].exists
        }
    }

    // MARK: 保存

    private func save() {
        // 再加一道：同一笔（代码+日期+数量+金额+损益都一样）已经存过就跳过
        var seen = Set(((try? context.fetch(FetchDescriptor<RealizedPL>())) ?? []).map(\.dedupeKey))
        for r in rows where r.include {
            let key = RealizedPL.dedupeKey(market: "JP", codeKey: r.codeKey, code: r.code, date: r.tradeDate,
                                          quantity: r.quantity, amountJPY: r.amountJPY, profitJPY: r.profitJPY)
            if seen.contains(key) { continue }
            seen.insert(key)
            let m = RealizedPL(tradeDate: r.tradeDate, code: r.code, name: r.name, market: "JP",
                               side: r.isSell ? 1 : 0, quantity: r.quantity, profitJPY: r.profitJPY)
            m.priceNative = r.price
            m.currency = "JPY"
            m.amountJPY = r.amountJPY
            m.costJPY = r.amountJPY - r.profitJPY
            m.codeKey = r.codeKey
            m.source = "shot"
            context.insert(m)
        }
        try? context.save()
        dismiss()
    }
}
