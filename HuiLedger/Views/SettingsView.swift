import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var export = ExportCenter.shared
    @State private var showRestorer = false
    @State private var backupMessage: String?
    @AppStorage(L10n.storageKey) private var language = AppLanguage.ja.rawValue
    /// 仅调试：-testExportUI 打开设置页时自动点一次导出，验证「保存到哪」的对话框会弹出来
    @Binding var autoExport: Bool

    init(autoExport: Binding<Bool> = .constant(false)) { _autoExport = autoExport }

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
                    Button { exportBackup() } label: {
                        Label("导出完整备份", systemImage: "externaldrive.badge.checkmark")
                    }
                    Button { showRestorer = true } label: { Label("从备份恢复", systemImage: "arrow.counterclockwise.circle") }
                } header: { Text("备份") } footer: {
                    Text("换手机时：在旧设备上导出完整备份（一个 .json 文件，App 里所有数据都在里面），存到「文件」、iCloud 云盘或用 AirDrop 传，在新设备上点「从备份恢复」选这个文件即可。恢复是合并，不会删掉新设备上已有的记录。")
                }
                Section {
                    Button { exportCSV() } label: {
                        Label("导出表格（CSV）", systemImage: "tablecells")
                    }
                } header: { Text("导出") } footer: {
                    Text("把 App 里所有数据导出成一个 CSV：兑换、借款、用款明细、还款计划、还款、信用卡、记账（含每月固定开销）、股票、持仓快照、已实现损益、配当金、入金出金。可以用 Excel / Numbers 打开查看，但不能用来恢复数据——恢复请用上面的「导出完整备份」。")
                }
                if let msg = backupMessage {
                    Section { Text(msg).font(.callout).foregroundStyle(.secondary) }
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
            .fileImporter(isPresented: $showRestorer, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                restore(from: url)
            }
            .sheetForm(minHeight: 400)
            .onAppear {
                guard autoExport else { return }
                autoExport = false
                let csv = UserDefaults.standard.bool(forKey: "testExportCSV")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if csv { exportCSV() } else { exportBackup() }
                }
            }
        }
    }

    /// 先收起设置页再弹保存框：保存对话框（Mac 的面板 / iPhone 的「文件」）在另一个 sheet
    /// 上面是弹不出来的，点了会毫无反应
    private func exportBackup() { startExport(.backup) }

    private func exportCSV() { startExport(.csv) }

    /// Mac 上直接弹 NSSavePanel（设置页关不关都行）；iPhone 上得先收起设置页，
    /// 再弹系统的「文件」保存页——两个 sheet 叠着弹是弹不出来的
    private func startExport(_ kind: ExportCenter.Kind) {
        let ctx = context
        #if os(macOS)
        ExportCenter.shared.save(kind, context: ctx)
        #else
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            ExportCenter.shared.save(kind, context: ctx)
        }
        #endif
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

/// 完整备份文件（内容就是局域网同步用的同一份数据，JSON 格式）——保留给老地方引用
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
