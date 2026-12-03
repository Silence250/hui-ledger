import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var showMyMoney = false
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section("导入") {
                    Button { showMyMoney = true } label: { Label("导入随手记数据", systemImage: "square.and.arrow.down") }
                }
                Section {
                    Button { exportURL = try? CSVExporter.export(context: context) } label: {
                        Label("导出全部数据（CSV）", systemImage: "square.and.arrow.up")
                    }
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("分享导出的文件", systemImage: "doc") }
                    }
                } header: { Text("备份") } footer: {
                    Text("导出的 CSV 可以用 Excel / Numbers 打开。")
                }
                Section("关于") {
                    LabeledContent("汇率数据", value: "欧洲央行 (Frankfurter)")
                    LabeledContent("截图识别", value: "本机 Vision，离线")
                }
            }
            .navigationTitle("设置")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(isPresented: $showMyMoney) { MyMoneyImportView() }
            .sheetForm(minHeight: 400)
        }
    }
}

struct MyMoneyImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var picking = false
    @State private var result: MyMoneyImporter.Result?
    @State private var jpyStart = Date()
    @State private var useSwitch = true
    @State private var error: String?
    @State private var importing = false
    @State private var done: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("选择 mymoney.sqlite 文件") { picking = true }
                } footer: {
                    Text("在随手记里备份/导出得到的 mymoney.sqlite。可以先用 AirDrop 或「文件」App 存到手机上。")
                }
                if let error { Text(error).foregroundStyle(.red) }
                if let r = result {
                    Section("文件内容") {
                        LabeledContent("收支记录", value: "\(r.rows.count) 笔")
                        if let f = r.rows.first?.date, let l = r.rows.last?.date {
                            LabeledContent("时间范围", value: "\(f.formatted(date: .numeric, time: .omitted)) – \(l.formatted(date: .numeric, time: .omitted))")
                        }
                        if r.skippedOtherTypes > 0 { LabeledContent("转账等其它记录（不导入）", value: "\(r.skippedOtherTypes) 笔") }
                    }
                    Section {
                        Toggle("按日期区分币种", isOn: $useSwitch)
                        if useSwitch {
                            DatePicker("从这天起是日元", selection: $jpyStart, displayedComponents: .date)
                            preview
                        }
                    } header: { Text("币种") } footer: {
                        Text("随手记里所有账户都标成人民币，但你到日本以后记的其实是日元。系统根据金额突然变大自动推测了切换日期，可以看下面的例子确认，不对就手动改。关闭则全部按随手记里账户的币种。")
                    }
                    Section {
                        Button(importing ? "导入中…" : "开始导入") { Task { await runImport(r) } }
                            .disabled(importing)
                        if let done { Text(done).foregroundStyle(.green) }
                    } footer: { Text("重复导入同一个文件不会产生重复记录。") }
                }
            }
            .navigationTitle("导入随手记")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data, .database, .item]) { res in
                guard case .success(let url) = res else { return }
                do {
                    let r = try MyMoneyImporter.load(from: url)
                    result = r
                    jpyStart = r.suggestedJPYStart ?? Date.distantFuture
                    useSwitch = r.suggestedJPYStart != nil
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
            .sheetForm(minHeight: 560)
        }
    }

    /// 切换日期前后各 3 笔，帮用户确认
    @ViewBuilder private var preview: some View {
        if let r = result {
            let before = r.rows.filter { $0.date < jpyStart }.suffix(3)
            let after = r.rows.filter { $0.date >= jpyStart }.prefix(3)
            ForEach(Array(before) + Array(after), id: \.id) { row in
                HStack {
                    Text(row.date.formatted(date: .numeric, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    Text(row.memo).lineLimit(1).font(.caption)
                    Spacer()
                    Text(Fmt.money(row.amount, currency(for: row))).font(.caption).monospacedDigit()
                }
            }
        }
    }

    private func currency(for row: MyMoneyImporter.Row) -> String {
        guard useSwitch else { return row.accountCurrency == "JPY" ? "JPY" : "CNY" }
        return row.date >= jpyStart ? "JPY" : "CNY"
    }

    private func runImport(_ r: MyMoneyImporter.Result) async {
        importing = true
        defer { importing = false }
        let existingKeys = Set(((try? context.fetch(FetchDescriptor<LedgerEntry>())) ?? []).map(\.sourceKey))
        var added = 0
        for row in r.rows {
            let key = "mymoney:\(row.id)"
            guard !existingKeys.contains(key) else { continue }
            context.insert(LedgerEntry(date: row.date, amount: row.amount, currency: currency(for: row),
                                       kind: row.type == 1 ? 1 : 0,
                                       category: row.category.isEmpty ? (row.type == 1 ? "其他收入" : "其他支出") : row.category,
                                       account: row.account.isEmpty ? "现金" : row.account,
                                       memo: row.memo, sourceKey: key))
            added += 1
            if added % 500 == 0 { try? context.save(); await Task.yield() }
        }
        try? context.save()
        done = "完成：新增 \(added) 笔，跳过已导入 \(r.rows.count - added) 笔"
    }
}

enum CSVExporter {
    static func export(context: ModelContext) throws -> URL {
        func esc(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let iso = ISO8601DateFormatter()
        var out = "\u{FEFF}"  // BOM，Excel 打开中文不乱码
        out += "表,日期,类型,金额,币种,人民币,日元,汇率,分类/借款,账户,备注\n"
        for e in try context.fetch(FetchDescriptor<Exchange>(sortBy: [SortDescriptor(\.date)])) {
            out += "兑换,\(iso.string(from: e.date)),兑换,,,\(e.cnyAmount),\(e.jpyAmount),\(e.effectiveRate),,,\(esc(e.note))\n"
        }
        for r in try context.fetch(FetchDescriptor<Repayment>(sortBy: [SortDescriptor(\.date)])) {
            out += "还款,\(iso.string(from: r.date)),还款,\(r.amountCNY),CNY,,,,\(esc(r.loan?.name ?? "")),,\(esc(r.note))\n"
        }
        for e in try context.fetch(FetchDescriptor<LedgerEntry>(sortBy: [SortDescriptor(\.date)])) {
            out += "记账,\(iso.string(from: e.date)),\(e.isExpense ? "支出" : "收入"),\(e.amount),\(e.currency),,,,\(esc(e.category)),\(esc(e.account)),\(esc(e.memo))\n"
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("汇账本导出-\(Date().formatted(.iso8601.year().month().day())).csv")
        try out.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
