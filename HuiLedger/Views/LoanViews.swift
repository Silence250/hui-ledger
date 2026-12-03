import SwiftUI
import SwiftData

struct LoanListView: View {
    @State private var mode = 0
    @State private var adding = false

    var body: some View {
        NavigationStack {
            Group {
                if mode == 0 { LoansPage() } else { RepaymentsByMonthPage() }
            }
            .navigationTitle("借款与还款")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("视图", selection: $mode) {
                        Text("按借款").tag(0)
                        Text("按月份").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                ToolbarItem { Button { adding = true } label: { Label("添加借款", systemImage: "plus") } }
            }
            .sheet(isPresented: $adding) { LoanEditView(loan: nil) }
        }
    }
}

/// 按借款看：每笔还剩多少
private struct LoansPage: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Loan.createdAt) private var loans: [Loan]
    @State private var quickRepay: Loan?
    @State private var pendingDelete: Loan?

    var body: some View {
        AppList {
            let open = loans.filter { !$0.isClosed }
            if loans.isEmpty {
                ContentUnavailableView("还没有借款", systemImage: "creditcard",
                                       description: Text("点右上角 + 添加。每笔借款可以设每月还款日，到期前会提醒你"))
            } else {
                Section {
                    HStack {
                        StatCell(title: "总共还剩", value: Fmt.cny(open.reduce(0) { $0 + $1.remainingCNY }))
                        StatCell(title: "已还", value: Fmt.cny(loans.reduce(0) { $0 + $1.paidCNY }))
                    }
                }
            }
            if !open.isEmpty {
                Section("进行中") {
                    ForEach(open) { loan in row(loan) }
                }
            }
            let closed = loans.filter(\.isClosed)
            if !closed.isEmpty {
                Section("已还清") {
                    ForEach(closed) { loan in row(loan) }
                }
            }
        }
        .sheet(item: $quickRepay) { RepaymentEditView(loan: $0, repayment: nil) }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                       title: "删除这笔借款和它的所有还款记录？") {
            if let l = pendingDelete { context.delete(l) }
        }
    }

    private func row(_ loan: Loan) -> some View {
        NavigationLink { LoanDetailView(loan: loan) } label: { LoanRow(loan: loan) }
            .contextMenu {
                Button { quickRepay = loan } label: { Label("记一笔还款", systemImage: "plus.circle") }
                Button(role: .destructive) { pendingDelete = loan } label: { Label("删除借款", systemImage: "trash") }
            }
            .swipeActions(edge: .leading) {
                Button("还一笔") { quickRepay = loan }.tint(.green)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { pendingDelete = loan } label: { Label("删除", systemImage: "trash") }
            }
    }
}

/// 按月份看：每个月一共还了多少，还给了谁
private struct RepaymentsByMonthPage: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Repayment.date, order: .reverse) private var repayments: [Repayment]
    @State private var editing: Repayment?
    @State private var pendingDelete: Repayment?

    var body: some View {
        AppList {
            if repayments.isEmpty {
                ContentUnavailableView("还没有还款记录", systemImage: "calendar",
                                       description: Text("在「按借款」里选一笔借款，记一笔还款"))
            }
            let byYear = Dictionary(grouping: repayments) { Calendar.current.component(.year, from: $0.date) }
                .sorted { $0.key > $1.key }
            ForEach(byYear, id: \.key) { year, yearItems in
                Section {
                    HStack {
                        StatCell(title: "\(String(year)) 年还款合计", value: Fmt.cny(yearItems.reduce(0) { $0 + $1.amountCNY }))
                        StatCell(title: "笔数", value: "\(yearItems.count)")
                    }
                }
                let byMonth = Dictionary(grouping: yearItems) { Stats.monthStart($0.date) }.sorted { $0.key > $1.key }
                ForEach(byMonth, id: \.key) { month, items in
                    Section {
                        ForEach(items) { r in
                            Button { editing = r } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.loan?.name ?? "（借款已删除）")
                                        Text(r.date.formatted(.dateTime.month().day()) + (r.note.isEmpty ? "" : " · \(r.note)"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Fmt.cny(r.amountCNY)).monospacedDigit()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { editing = r } label: { Label("编辑", systemImage: "pencil") }
                                Button(role: .destructive) { pendingDelete = r } label: { Label("删除", systemImage: "trash") }
                            }
                            .swipeActions {
                                Button(role: .destructive) { context.delete(r) } label: { Label("删除", systemImage: "trash") }
                            }
                        }
                    } header: {
                        HStack {
                            Text(Fmt.month(month))
                            Spacer()
                            Text("合计 \(Fmt.cny(items.reduce(0) { $0 + $1.amountCNY }))").monospacedDigit()
                        }
                    }
                }
            }
        }
        .sheet(item: $editing) { r in
            if let loan = r.loan { RepaymentEditView(loan: loan, repayment: r) }
        }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let r = pendingDelete { context.delete(r) }
        }
    }
}

struct LoanRow: View {
    let loan: Loan
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loan.name).font(.headline)
                if loan.paidThisMonth() { Tag(text: "本月已还", color: .green) }
                Spacer()
                Text("剩 \(Fmt.cny(loan.remainingCNY))").monospacedDigit()
            }
            ProgressView(value: loan.progress)
            HStack {
                if loan.dueDay > 0 { Text("每月 \(loan.dueDay) 号") }
                if loan.monthlyCNY > 0 { Text("约 \(Fmt.cny(loan.monthlyCNY))/月") }
                Spacer()
                Text("已还 \(Int(loan.progress * 100))%")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct LoanDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Bindable var loan: Loan
    @State private var addingRepayment = false
    @State private var editingRepayment: Repayment?
    @State private var editing = false
    @State private var pendingDelete: Repayment?

    var body: some View {
        AppList {
            Section {
                LabeledContent("借款总额", value: Fmt.cny(loan.principalCNY))
                LabeledContent("已还", value: Fmt.cny(loan.paidCNY))
                LabeledContent("还剩", value: Fmt.cny(loan.remainingCNY))
                if !loan.lender.isEmpty { LabeledContent("出借方", value: loan.lender) }
                if loan.dueDay > 0, let next = loan.nextDueDate() { LabeledContent("下次还款日", value: Fmt.day(next)) }
                if !loan.note.isEmpty { Text(loan.note).foregroundStyle(.secondary) }
                Toggle("已还清", isOn: $loan.isClosed)
            }
            Section("还款记录") {
                let reps = (loan.repayments ?? []).sorted { $0.date > $1.date }
                if reps.isEmpty { Text("还没有还款记录").foregroundStyle(.secondary) }
                ForEach(reps) { r in
                    Button { editingRepayment = r } label: {
                        HStack {
                            Text(r.date.formatted(date: .abbreviated, time: .omitted))
                            if !r.note.isEmpty { Text(r.note).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            Text(Fmt.cny(r.amountCNY)).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { pendingDelete = r } label: { Label("删除", systemImage: "trash") }
                    }
                    .swipeActions {
                        Button(role: .destructive) { context.delete(r) } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle(loan.name)
        .toolbar {
            ToolbarItem { Button("记一笔还款") { addingRepayment = true } }
            ToolbarItem { Button("编辑") { editing = true } }
        }
        .sheet(isPresented: $addingRepayment) { RepaymentEditView(loan: loan, repayment: nil) }
        .sheet(item: $editingRepayment) { RepaymentEditView(loan: loan, repayment: $0) }
        .sheet(isPresented: $editing) { LoanEditView(loan: loan, onDelete: { dismiss() }) }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let r = pendingDelete { context.delete(r) }
        }
    }
}

struct LoanEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let loan: Loan?
    var onDelete: (() -> Void)? = nil

    @State private var name = ""
    @State private var lender = ""
    @State private var principal: Double = 0
    @State private var monthly: Double = 0
    @State private var dueDay = 0
    @State private var note = ""
    @State private var alreadyPaid: Double = 0
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name, prompt: Text("例如：借呗、信用卡分期"))
                    TextField("出借方", text: $lender, prompt: Text("可不填"))
                }
                Section {
                    AmountField(title: "借款总额", value: $principal, suffix: "元")
                    if loan == nil {
                        AmountField(title: "之前已经还了", value: $alreadyPaid, suffix: "元")
                    }
                    AmountField(title: "每月大约还", value: $monthly, suffix: "元")
                    Picker("每月还款日", selection: $dueDay) {
                        Text("不固定").tag(0)
                        ForEach(1...31, id: \.self) { Text("\($0) 号").tag($0) }
                    }
                }
                Section {
                    TextField("备注", text: $note, axis: .vertical)
                }
                if loan != nil {
                    Section {
                        Button("删除这笔借款", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm(minHeight: 500)
            .navigationTitle(loan == nil ? "添加借款" : "编辑借款")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled(name.isEmpty)
                }
            }
            .deleteConfirm($confirmDelete, title: "删除这笔借款和它的所有还款记录？") {
                if let l = loan { context.delete(l) }
                dismiss()
                onDelete?()
            }
            .onAppear {
                if let l = loan {
                    name = l.name; lender = l.lender; principal = l.principalCNY
                    monthly = l.monthlyCNY; dueDay = l.dueDay; note = l.note
                }
            }
        }
    }

    private func save() {
        if let l = loan {
            l.name = name; l.lender = lender; l.principalCNY = principal
            l.monthlyCNY = monthly; l.dueDay = dueDay; l.note = note
        } else {
            let l = Loan(name: name, lender: lender, principalCNY: principal, monthlyCNY: monthly, dueDay: dueDay, note: note)
            context.insert(l)
            if alreadyPaid > 0 {
                context.insert(Repayment(date: Date(), amountCNY: alreadyPaid, note: "录入前已还", loan: l))
            }
        }
    }
}

struct RepaymentEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let loan: Loan
    let repayment: Repayment?

    @State private var date = Date()
    @State private var amount: Double = 0
    @State private var note = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("借款", value: loan.name)
                    AmountField(title: "还款金额", value: $amount, suffix: "元")
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    TextField("备注", text: $note)
                }
                if repayment != nil {
                    Section {
                        Button("删除这笔还款", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm(minHeight: 340)
            .navigationTitle(repayment == nil ? "记一笔还款" : "编辑还款")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled(amount <= 0)
                }
            }
            .deleteConfirm($confirmDelete) {
                if let r = repayment { context.delete(r) }
                dismiss()
            }
            .onAppear {
                if let r = repayment {
                    date = r.date; amount = r.amountCNY; note = r.note
                } else if loan.monthlyCNY > 0 {
                    amount = loan.monthlyCNY
                }
            }
        }
    }

    private func save() {
        if let r = repayment {
            r.date = date; r.amountCNY = amount; r.note = note
        } else {
            let paidBefore = loan.paidCNY
            context.insert(Repayment(date: date, amountCNY: amount, note: note, loan: loan))
            if loan.principalCNY > 0 && paidBefore + amount >= loan.principalCNY - 0.005 { loan.isClosed = true }
        }
    }
}
