import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var exportURL: URL?
    @State private var backupDoc: BackupDocument?
    @State private var showBackupExporter = false
    @State private var showRestorer = false
    @State private var backupMessage: String?
    @AppStorage(L10n.storageKey) private var language = AppLanguage.ja.rawValue

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("语言", selection: $language) {
                        ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).tag($0.rawValue) }
                    }
                } footer: {
                    Text("切换后界面会立即换成所选语言。")
                }
                Section {
                    NavigationLink { SyncView() } label: { Label("局域网同步", systemImage: "arrow.triangle.2.circlepath") }
                } footer: {
                    Text("同一 Wi-Fi 下的 Mac 和 iPhone 互相同步数据，不经过云端。")
                }
                Section {
                    Button { exportBackup() } label: { Label("导出完整备份", systemImage: "externaldrive.badge.checkmark") }
                    Button { showRestorer = true } label: { Label("从备份恢复", systemImage: "arrow.counterclockwise.circle") }
                    if let backupMessage { Text(backupMessage).font(.callout).foregroundStyle(.secondary) }
                } header: { Text("备份") } footer: {
                    Text("换手机时：在旧设备上导出完整备份（一个 .json 文件，可以存到「文件」、iCloud 云盘或用 AirDrop 传），在新设备上点「从备份恢复」选这个文件即可。恢复是合并，不会删掉新设备上已有的记录。")
                }
                Section {
                    Button { exportURL = try? CSVExporter.export(context: context) } label: {
                        Label("导出表格（CSV）", systemImage: "tablecells")
                    }
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("分享导出的文件", systemImage: "doc") }
                    }
                } footer: {
                    Text("CSV 可以用 Excel / Numbers 打开查看，但不能用来恢复数据。")
                }
                Section("关于") {
                    LabeledContent("汇率数据", value: L("欧洲央行 (Frankfurter)"))
                    LabeledContent("截图识别", value: L("本机 Vision，离线"))
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .fileExporter(isPresented: $showBackupExporter, document: backupDoc, contentType: .json,
                          defaultFilename: L("汇账本备份") + "-" + Date().formatted(.iso8601.year().month().day())) { result in
                if case .success = result { backupMessage = L("备份已保存") }
            }
            .fileImporter(isPresented: $showRestorer, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                restore(from: url)
            }
            .sheetForm(minHeight: 400)
        }
    }

    private func exportBackup() {
        do {
            backupDoc = BackupDocument(data: try Backup.export(context))
            showBackupExporter = true
        } catch {
            backupMessage = L("导出失败：%@", error.localizedDescription)
        }
    }

    private func restore(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let n = try Backup.restore(Data(contentsOf: url), into: context)
            backupMessage = L("恢复完成：新增或更新了 %lld 条记录", n)
        } catch {
            backupMessage = L("这个文件不是汇账本的备份，或者已损坏（%@）", error.localizedDescription)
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

    static func restore(_ data: Data, into ctx: ModelContext) throws -> Int {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try SyncStore.merge(dec.decode(SyncSnapshot.self, from: data), into: ctx)
    }
}

/// 完整备份文件（内容就是局域网同步用的同一份数据，JSON 格式）
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

enum CSVExporter {
    static func export(context: ModelContext) throws -> URL {
        func esc(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let iso = ISO8601DateFormatter()
        var out = "\u{FEFF}"  // BOM，Excel 打开中文不乱码
        out += L("表,日期,类型,金额,币种,人民币,日元,汇率,分类/借款,账户,备注") + "\n"
        for e in try context.fetch(FetchDescriptor<Exchange>(sortBy: [SortDescriptor(\.date)])) {
            out += "\(L("兑换")),\(iso.string(from: e.date)),\(L("兑换")),,,\(e.cnyAmount),\(e.jpyAmount),\(e.effectiveRate),,,\(esc(e.note))\n"
        }
        for r in try context.fetch(FetchDescriptor<Repayment>(sortBy: [SortDescriptor(\.date)])) {
            out += "\(L("还款")),\(iso.string(from: r.date)),\(L("还款")),\(r.amountCNY),CNY,,,,\(esc(r.loan?.name ?? "")),,\(esc(r.note))\n"
        }
        for e in try context.fetch(FetchDescriptor<LedgerEntry>(sortBy: [SortDescriptor(\.date)])) {
            out += "\(L("记账")),\(iso.string(from: e.date)),\(e.isExpense ? L("支出") : L("收入")),\(e.amount),\(e.currency),,,,\(esc(Fmt.category(e.category))),\(esc(Fmt.category(e.account))),\(esc(e.memo))\n"
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(L("汇账本导出") + "-\(Date().formatted(.iso8601.year().month().day())).csv")
        try out.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
