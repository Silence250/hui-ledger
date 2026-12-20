import SwiftUI
import SwiftData

/// 每月固定支出（会钱之类）：没有本金、利息，只有「每月几号交多少」。
/// 存成 Loan(isFixed = true)，这样还款记录、「接下来每月要还」、「按月份」、还款提醒都能直接用。
struct FixedExpenseEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let loan: Loan?
    var onDelete: (() -> Void)? = nil

    @State private var name = ""
    @State private var monthly: Double = 0
    @State private var dueDay = 0
    @State private var startDate = Date()
    @State private var hasTerm = false
    @State private var termMonths = 12
    @State private var note = ""
    @State private var paidThisMonth = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name, prompt: Text("例如：会钱、房租、保险"))
                    AmountField(title: "每月金额", value: $monthly, suffix: "元")
                    Picker("每月几号交", selection: $dueDay) {
                        Text("不固定").tag(0)
                        ForEach(1...31, id: \.self) { Text("\($0) 号").tag($0) }
                    }
                }
                Section {
                    DatePicker("从哪个月开始", selection: $startDate, displayedComponents: .date)
                    Toggle("有结束时间", isOn: $hasTerm)
                    if hasTerm {
                        Stepper(value: $termMonths, in: 1...600) {
                            LabeledContent("一共交几个月", value: L("%lld 个月", termMonths))
                        }
                        if let end = Calendar.current.date(byAdding: .month, value: termMonths - 1, to: Stats.monthStart(startDate)) {
                            LabeledContent("最后一个月", value: Fmt.month(end))
                        }
                    }
                } footer: {
                    Text("每个月都会自动算进「接下来每月要还」和「本月要还合计」。交了以后在列表里往右滑「本月已交」，就记一笔，也会算进「按月份」。")
                }
                if loan == nil {
                    Section {
                        Toggle("这个月已经交了", isOn: $paidThisMonth)
                    }
                }
                Section {
                    TextField("备注", text: $note, axis: .vertical)
                }
                if loan != nil {
                    Section {
                        Button("删除这项固定支出", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm(minHeight: 480)
            .navigationTitle(loan == nil ? "添加每月固定支出" : "编辑固定支出")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled(name.isEmpty || monthly <= 0)
                }
            }
            .deleteConfirm($confirmDelete, title: "删除这项固定支出和它的所有记录？") {
                if let l = loan { context.delete(l) }
                dismiss()
                onDelete?()
            }
            .onAppear {
                if let l = loan {
                    name = l.name; monthly = l.monthlyCNY; dueDay = l.dueDay
                    startDate = l.startDate; note = l.note
                    hasTerm = l.termMonths > 0
                    termMonths = l.termMonths > 0 ? l.termMonths : 12
                }
            }
        }
    }

    private func save() {
        let l = loan ?? {
            let n = Loan(name: name, principalCNY: 0)
            n.isFixed = true
            context.insert(n)
            return n
        }()
        l.name = name; l.monthlyCNY = monthly; l.dueDay = dueDay; l.note = note
        l.startDate = startDate
        l.termMonths = hasTerm ? termMonths : 0
        l.principalCNY = 0
        l.isFixed = true
        if loan == nil, paidThisMonth {
            context.insert(Repayment(date: FixedExpense.payDate(l), amountCNY: monthly, note: "", loan: l))
        }
        try? context.save()
    }
}

enum FixedExpense {
    /// 「本月已交」记账用的日期：这个月的交费日已经到了就记那天，没到就记今天
    static func payDate(_ l: Loan, now: Date = Date()) -> Date {
        if l.dueDay > 0, let d = UpcomingMonthsSection.dueDayDate(monthStart: Stats.monthStart(now), day: l.dueDay),
           d <= now { return d }
        return now
    }

    /// 一键记「本月已交」：金额 = 每月金额。这个月已经记过就不重复记
    static func markPaid(_ l: Loan, context: ModelContext, now: Date = Date()) {
        guard l.monthlyCNY > 0, !l.paidThisMonth(now) else { return }
        context.insert(Repayment(date: payDate(l, now: now), amountCNY: l.monthlyCNY, note: "", loan: l))
        try? context.save()
    }

    /// 旧数据：以前把会钱当借款录（本金 = 交的钱、没有还款日和每月金额），转成固定支出。
    /// 只转一次（转过 isFixed 就是 true 了）；每月金额先按本金填，交费日要用户自己补
    static func migrateLegacy(_ ctx: ModelContext) {
        guard let loans = try? ctx.fetch(FetchDescriptor<Loan>()) else { return }
        for l in loans where !l.isFixed && l.name.contains("会钱") && !l.hasDraws && (l.dues ?? []).isEmpty
            && l.monthlyCNY == 0 && l.method == 0 && l.principalCNY > 0 {
            l.isFixed = true
            l.monthlyCNY = l.principalCNY
            l.principalCNY = 0
            l.termMonths = 0
            l.isClosed = false
            if let first = (l.repayments ?? []).map(\.date).min(), first < l.startDate { l.startDate = first }
            l.updatedAt = Date()
        }
        if ctx.hasChanges { try? ctx.save() }
    }
}

/// 固定支出的详情：每月多少、交了哪几个月，可以记一笔 / 改 / 删
struct FixedExpenseDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Bindable var loan: Loan
    @State private var editing = false
    @State private var adding = false
    @State private var editingRep: Repayment?

    var body: some View {
        let reps = (loan.repayments ?? []).sorted { $0.date > $1.date }
        AppList {
            Section {
                LabeledContent("每月金额", value: Fmt.cny(loan.monthlyCNY))
                LabeledContent("每月几号交", value: loan.dueDay > 0 ? L("%lld 号", loan.dueDay) : L("不固定"))
                LabeledContent("开始", value: Fmt.month(loan.startDate))
                if loan.termMonths > 0 {
                    LabeledContent("一共交几个月", value: L("%lld 个月", loan.termMonths))
                    LabeledContent("还要交", value: Fmt.cny(loan.remainingCNY))
                }
                LabeledContent("已经交了", value: L("%@（%lld 次）", Fmt.cny(loan.paidCNY), reps.count))
                if loan.paidThisMonth() {
                    Label("本月已交", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button { FixedExpense.markPaid(loan, context: context) } label: {
                        Label(L("本月已交 %@", Fmt.cny(loan.monthlyCNY)), systemImage: "checkmark.circle")
                    }
                    .disabled(loan.monthlyCNY <= 0)
                }
            } footer: {
                if loan.dueDay == 0 {
                    Text("还没设每月几号交：点右上角「编辑」补上，到日子前会提醒你，也能算进以后几个月的「每月要还」。")
                }
            }
            Section {
                if reps.isEmpty {
                    Text("还没有记录").foregroundStyle(.secondary)
                }
                ForEach(reps) { r in
                    Button { editingRep = r } label: {
                        HStack {
                            Text(Fmt.monthDay(r.date))
                            if !r.note.isEmpty { Text(r.note).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(Fmt.cny(r.amountCNY)).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button(role: .destructive) { context.delete(r) } label: { Label("删除", systemImage: "trash") }
                    }
                }
            } header: {
                HStack {
                    Text("交费记录")
                    Spacer()
                    Button { adding = true } label: { Label("记一笔", systemImage: "plus") }
                        .font(.caption)
                }
            }
        }
        .navigationTitle(loan.name)
        .toolbar {
            ToolbarItem { Button("编辑") { editing = true } }
        }
        .sheet(isPresented: $editing) { FixedExpenseEditView(loan: loan, onDelete: { dismiss() }) }
        .sheet(isPresented: $adding) { RepaymentEditView(loan: loan, repayment: nil) }
        .sheet(item: $editingRep) { RepaymentEditView(loan: loan, repayment: $0) }
    }
}

/// 「按借款」列表里固定支出的一行
struct FixedExpenseRow: View {
    let loan: Loan
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary)
                Text(loan.name).font(.headline)
                if loan.paidThisMonth() { Tag(text: "本月已交", color: .green) }
                else { Tag(text: "本月未交", color: .orange) }
                Spacer()
                Text(L("%@/月", Fmt.cny(loan.monthlyCNY))).monospacedDigit()
            }
            HStack {
                Text(loan.dueDay > 0 ? L("每月 %lld 号", loan.dueDay) : L("还没设每月几号交"))
                if loan.termMonths > 0 {
                    Text(L("还要交 %@", Fmt.cny(loan.remainingCNY)))
                }
                Spacer()
                Text(L("已交 %@", Fmt.cny(loan.paidCNY)))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
