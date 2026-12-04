import SwiftUI
import SwiftData

struct LedgerRow: View {
    let e: LedgerEntry
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.memo.isEmpty ? e.category : e.memo).lineLimit(1)
                Text("\(e.category) · \(e.account) · \(e.date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text((e.isExpense ? "-" : "+") + Fmt.money(e.amount, e.currency))
                .monospacedDigit()
                .foregroundStyle(e.isExpense ? Color.primary : Color.green)
        }
        .contentShape(Rectangle())
    }
}

struct LedgerEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let entry: LedgerEntry?

    @AppStorage("lastCurrency") private var lastCurrency = "JPY"
    @State private var kind = 0
    @State private var amount: Double?
    @State private var currency = "JPY"
    @State private var category = "其他支出"
    @State private var account = "现金"
    @State private var memo = ""
    @State private var date = Date()
    @State private var confirmDelete = false
    @FocusState private var amountFocused: Bool

    static let expenseCategories = ["餐饮", "超市购物", "咖啡饮料", "交通", "日用品", "一天开销", "房租", "水电网费", "话费", "保险税费", "医疗", "衣服", "网购", "家居数码", "学习", "娱乐", "人情往来", "还款", "其他支出"]
    static let incomeCategories = ["工资", "奖金", "副业", "其他收入"]

    private var categories: [String] {
        let base = kind == 0 ? Self.expenseCategories : Self.incomeCategories
        return base.contains(category) ? base : base + [category]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $kind) {
                        Text("支出").tag(0)
                        Text("收入").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    HStack(alignment: .firstTextBaseline) {
                        TextField("金额", value: $amount, format: .number, prompt: Text("0"))
                            .labelsHidden()
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .focused($amountFocused)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                        Picker("币种", selection: $currency) {
                            Text("日元").tag("JPY")
                            Text("人民币").tag("CNY")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                Section("分类") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                        ForEach(categories, id: \.self) { c in
                            Button { category = c } label: {
                                Text(c)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(category == c ? Color.accentColor : Color.secondary.opacity(0.12),
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(category == c ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    TextField("备注", text: $memo, prompt: Text("例如：超市、午饭"))
                    TextField("账户", text: $account)
                    DatePicker("时间", selection: $date)
                }

                if entry != nil {
                    Section {
                        Button("删除这笔记录", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm(minHeight: 560)
            .navigationTitle(entry == nil ? "记一笔" : "编辑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled((amount ?? 0) <= 0)
                }
            }
            .deleteConfirm($confirmDelete) {
                if let e = entry { context.delete(e) }
                dismiss()
            }
            .onAppear {
                if let e = entry {
                    kind = e.kind; amount = e.amount; currency = e.currency; category = e.category
                    account = e.account; memo = e.memo; date = e.date
                } else {
                    currency = lastCurrency
                    amountFocused = true
                }
            }
            .onChange(of: kind) { _, k in
                if entry == nil || !categories.contains(category) { category = k == 0 ? "其他支出" : "工资" }
            }
        }
    }

    private func save() {
        guard let amount, amount > 0 else { return }
        lastCurrency = currency
        if let e = entry {
            e.kind = kind; e.amount = amount; e.currency = currency; e.category = category
            e.account = account; e.memo = memo; e.date = date
        } else {
            context.insert(LedgerEntry(date: date, amount: amount, currency: currency, kind: kind,
                                       category: category, account: account, memo: memo))
        }
    }
}
