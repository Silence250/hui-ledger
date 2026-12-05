import SwiftUI
import SwiftData

struct ExchangeListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Exchange.date, order: .reverse) private var exchanges: [Exchange]
    @State private var showImport = false
    @State private var editing: Exchange?
    @State private var addingManual = false
    @State private var pendingDelete: Exchange?

    private var grouped: [(Date, [Exchange])] {
        Dictionary(grouping: exchanges) { Stats.monthStart($0.date) }
            .sorted { $0.key > $1.key }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationStack {
            AppList {
                if exchanges.isEmpty {
                    ContentUnavailableView {
                        Label("还没有兑换记录", systemImage: "photo.on.rectangle")
                    } description: {
                        Text("把 Revolut 的转账截图一次全选进来，自动读出金额和汇率")
                    } actions: {
                        Button("截图识别") { showImport = true }.buttonStyle(.borderedProminent)
                    }
                }
                ForEach(grouped, id: \.0) { month, items in
                    Section {
                        ForEach(items) { e in
                            Button { editing = e } label: { ExchangeRow(e: e) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button { editing = e } label: { Label("编辑", systemImage: "pencil") }
                                    Button(role: .destructive) { pendingDelete = e } label: { Label("删除", systemImage: "trash") }
                                }
                                .swipeActions {
                                    Button(role: .destructive) { context.delete(e) } label: { Label("删除", systemImage: "trash") }
                                }
                        }
                    } header: {
                        let c = items.reduce(0) { $0 + $1.cnyAmount }
                        let j = items.reduce(0) { $0 + $1.jpyAmount }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Fmt.month(month)).font(.subheadline.bold())
                            Text("\(items.count) 笔 · \(Fmt.yen(j)) → \(Fmt.cny(c)) · 平均 \(Fmt.rate(c > 0 ? j / c : 0))")
                                .font(.caption).monospacedDigit()
                        }
                    }
                }
            }
            .navigationTitle("兑换记录")
            .toolbar {
                ToolbarItem {
                    Button { showImport = true } label: { Label("截图识别", systemImage: "text.viewfinder") }
                }
                ToolbarItem {
                    Button { addingManual = true } label: { Label("手动添加", systemImage: "plus") }
                }
            }
            .sheet(isPresented: $showImport) { ScreenshotImportView() }
            .sheet(item: $editing) { e in ExchangeEditView(exchange: e) }
            .sheet(isPresented: $addingManual) { ExchangeEditView(exchange: nil) }
            .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
                if let e = pendingDelete { context.delete(e) }
            }
        }
    }
}

struct ExchangeRow: View {
    let e: Exchange
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.cny(e.cnyAmount)).font(.headline).monospacedDigit()
                Text(e.date.formatted(Date.FormatStyle(locale: L10n.locale).month().day().hour().minute()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.yen(e.jpyAmount)).monospacedDigit()
                Text("1元 = \(Fmt.rate(e.effectiveRate))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct ExchangeEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let exchange: Exchange?

    @State private var date = Date()
    @State private var cny: Double = 0
    @State private var jpy: Double = 0
    @State private var fee: Double = 0
    @State private var note = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(title: "得到人民币", value: $cny, suffix: "元")
                    AmountField(title: "付出日元（合计）", value: $jpy, suffix: "円")
                    AmountField(title: "其中手续费", value: $fee, suffix: "円")
                    if cny > 0 && jpy > 0 {
                        LabeledContent("实际汇率", value: "1 元 = \(Fmt.rate(jpy / cny)) 円")
                    }
                }
                Section {
                    DatePicker("时间", selection: $date)
                    TextField("备注", text: $note)
                }
                if exchange != nil {
                    Section {
                        Button("删除这笔兑换", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm()
            .navigationTitle(exchange == nil ? "添加兑换" : "编辑兑换")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled(cny <= 0 || jpy <= 0)
                }
            }
            .deleteConfirm($confirmDelete) {
                if let e = exchange { context.delete(e) }
                dismiss()
            }
            .onAppear {
                if let e = exchange {
                    date = e.date; cny = e.cnyAmount; jpy = e.jpyAmount; fee = e.feeJPY; note = e.note
                }
            }
        }
    }

    private func save() {
        if let e = exchange {
            e.date = date; e.cnyAmount = cny; e.jpyAmount = jpy; e.feeJPY = fee; e.note = note
        } else {
            context.insert(Exchange(date: date, cnyAmount: cny, jpyAmount: jpy, feeJPY: fee, note: note))
        }
    }
}
