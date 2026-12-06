import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers

/// 选/粘贴 Revolut 截图 → 本机识别 → 逐条确认 → 保存
struct ScreenshotImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var existing: [Exchange]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var rows: [ReviewRow] = []
    @State private var working = false
    @State private var message: String?
    @State private var progress = (done: 0, total: 0)

    struct ReviewRow: Identifiable {
        var id = UUID()
        var item: ParsedExchange
        var date: Date
        var cny: Double
        var jpy: Double
        var include: Bool
        var duplicate: Bool
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选择截图（可一次选很多张）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                    Button { showFileImporter = true } label: { Label("从文件选择", systemImage: "folder") }
                } footer: {
                    Text("支持 Revolut 的「转账详情页」和「聊天列表页」截图，同一笔出现在多张图里会自动合并。识别在手机本地完成，截图不会上传。")
                }

                if working { HStack { ProgressView(); Text("识别中 \(progress.done)/\(progress.total)…") } }
                if let message { Text(message).foregroundStyle(.secondary) }

                if !rows.isEmpty {
                    Section("识别结果（勾选要保存的）") {
                        ForEach($rows) { $r in ReviewRowView(row: $r) }
                    }
                }
            }
            .navigationTitle("截图识别")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存 \(rows.filter(\.include).count) 笔") { save() }
                        .disabled(!rows.contains { $0.include })
                }
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    var datas: [Data] = []
                    for it in items { if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) } }
                    pickerItems = []
                    await process(datas)
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                let datas = urls.compactMap { url -> Data? in
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }
                Task { await process(datas) }
            }
            .sheetForm(minHeight: 600)
        }
    }

    private func pasteImages() {
        let datas = Clipboard.imageDatas()
        if datas.isEmpty { message = L("剪贴板里没有图片"); return }
        Task { await process(datas) }
    }

    private func process(_ datas: [Data]) async {
        working = true
        message = nil
        progress = (0, datas.count)
        var parsed: [ParsedExchange] = []
        for d in datas {
            let items: [ParsedExchange] = await Task.detached(priority: .userInitiated) {
                guard let lines = try? OCRService.recognizeLines(imageData: d) else { return [] }
                return RevolutParser.parse(lines: lines)
            }.value
            parsed += items
            progress.done += 1
        }

        // 和本次已识别的合并，再和数据库里已有的比对
        let merged = RevolutParser.merge(rows.map(\.item) + parsed)
        rows = merged.map { p in
            let old = rows.first { RevolutParser.sameTransfer($0.item, p) }
            let dup = existing.contains { e in
                abs(e.cnyAmount - (p.cny ?? -1)) < 0.01 && abs(e.jpyAmount - (p.jpy ?? -1)) < 0.5
                    && abs(e.date.timeIntervalSince(p.date ?? e.date)) < 3 * 86400
            }
            return ReviewRow(item: p,
                             date: old?.date ?? p.date ?? Date(),
                             cny: old?.cny ?? p.cny ?? 0,
                             jpy: old?.jpy ?? p.jpy ?? 0,
                             include: old?.include ?? (p.isComplete && !dup),
                             duplicate: dup)
        }
        working = false
        if parsed.isEmpty { message = L("没有识别到兑换信息，请确认是 Revolut 的转账截图") }
    }

    private func save() {
        for r in rows where r.include && r.cny > 0 && r.jpy > 0 {
            let e = Exchange(date: r.date, cnyAmount: r.cny, jpyAmount: r.jpy,
                             feeJPY: r.item.feeJPY, quotedRate: r.item.quotedRate ?? 0,
                             note: L("Revolut → 支付宝"), source: "screenshot")
            // 用内容生成固定 ID：Mac 和 iPhone 各自识别了同一张截图，同步后也只有一笔
            e.uid = "revolut:\(Int(r.date.timeIntervalSince1970 / 60)):\(r.cny):\(r.jpy)"
            context.insert(e)
        }
        dismiss()
    }
}

private struct ReviewRowView: View {
    @Binding var row: ScreenshotImportView.ReviewRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $row.include) {
                HStack {
                    Text(row.cny > 0 ? Fmt.cny(row.cny) : L("人民币金额缺失")).font(.headline)
                    Spacer()
                    if row.duplicate { Tag(text: "已存在", color: .orange) }
                    if !row.item.isComplete { Tag(text: "需补全", color: .red) }
                    Tag(text: LocalizedStringKey(row.item.kind.rawValue), color: .gray)
                }
            }
            DatePicker("时间", selection: $row.date).font(.caption)
            HStack {
                DecimalTextField(value: $row.cny, prompt: L("人民币"))
                    .textFieldStyle(.roundedBorder)
                Text("元 ←")
                DecimalTextField(value: $row.jpy, prompt: L("日元"))
                    .textFieldStyle(.roundedBorder)
                Text("円")
            }
            .font(.callout)
            if row.cny > 0 && row.jpy > 0 {
                Text(L("实际汇率 1 元 = %@ 円", Fmt.rate(row.jpy / row.cny)) + (row.item.quotedRate.map { L("（截图显示 %@）", Fmt.rate($0)) } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct Tag: View {
    let text: LocalizedStringKey
    let color: Color
    var body: some View {
        Text(text).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
    }
}

enum Clipboard {
    static func imageDatas() -> [Data] {
        #if os(iOS)
        return (UIPasteboard.general.images ?? []).compactMap { $0.pngData() }
        #else
        let pb = NSPasteboard.general
        var out: [Data] = []
        for item in pb.pasteboardItems ?? [] {
            if let d = item.data(forType: .png) ?? item.data(forType: .tiff) { out.append(d) }
            else if let s = item.string(forType: .fileURL), let url = URL(string: s), let d = try? Data(contentsOf: url) { out.append(d) }
        }
        return out
        #endif
    }

    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
