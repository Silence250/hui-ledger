import SwiftUI
import SwiftData

/// 借款与还款：从「记账」页右上角的「还款」按钮进来（不再单独占一个页签）
struct LoanHomeView: View {
    @State private var mode = 0
    @State private var adding = false
    @State private var importing = false

    var body: some View {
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
                ToolbarItem { Button { importing = true } label: { Label("导入借款截图", systemImage: "text.viewfinder") } }
                ToolbarItem { Button { adding = true } label: { Label("添加借款", systemImage: "plus") } }
            }
            .sheet(isPresented: $adding) { LoanEditView(loan: nil) }
            .sheet(isPresented: $importing) { LoanImportView() }
            #if DEBUG
            .onAppear {
                if UserDefaults.standard.bool(forKey: "demoAddLoan") { adding = true }
                if UserDefaults.standard.bool(forKey: "demoImport") { importing = true }
            }
            #endif
    }
}

/// 按借款看：每笔还剩多少
private struct LoansPage: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Loan.createdAt) private var loans: [Loan]
    @State private var quickRepay: Loan?
    @State private var pendingDelete: Loan?
    @State private var debugOpen: Loan?

    var body: some View {
        AppList {
            let open = loans.filter { !$0.isClosed }
            if loans.isEmpty {
                ContentUnavailableView("还没有借款", systemImage: "creditcard",
                                       description: Text("点右上角 + 添加，或者用截图按钮导入微粒贷等借款 App 的记录。每笔借款可以设每月还款日，到期前会提醒你"))
            } else {
                Section {
                    HStack(alignment: .top) {
                        StatCell(title: "总共还剩", value: Fmt.cny(open.reduce(0) { $0 + $1.remainingCNY }),
                                 sub: L("%lld 笔未还清", open.count))
                        if let next = UpcomingMonthsSection.plan(open, months: 1).first {
                            StatCell(title: "下一期要还合计", value: Fmt.cny(next.total))
                        } else {
                            StatCell(title: "下一期要还合计", value: "-")
                        }
                    }
                    HStack(alignment: .top) {
                        StatCell(title: "已还", value: Fmt.cny(loans.reduce(0) { $0 + $1.paidCNY }))
                        let interest = loans.compactMap(\.interestEstimate).reduce(0, +)
                        if loans.contains(where: { $0.interestEstimate != nil }) {
                            StatCell(title: "估算利息", value: Fmt.cny(interest))
                        }
                    }
                }
                UpcomingMonthsSection(loans: loans)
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
        .navigationDestination(item: $debugOpen) { LoanDetailView(loan: $0) }
        #if DEBUG
        .onAppear {
            // 仅调试版：-demoLoan <名称> 启动后直接打开这笔借款的详情（截图检查用）
            if let n = UserDefaults.standard.string(forKey: "demoLoan") { debugOpen = loans.first { $0.name == n } }
        }
        #endif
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
                    HStack(alignment: .top) {
                        StatCell(title: "\(Fmt.year(year)) 还款合计", value: Fmt.cny(yearItems.reduce(0) { $0 + $1.amountCNY }))
                        StatCell(title: "笔数", value: "\(yearItems.count)")
                    }
                }
                let byMonth = Dictionary(grouping: yearItems) { Stats.monthStart($0.date) }.sorted { $0.key > $1.key }
                ForEach(byMonth, id: \.key) { month, items in
                    // 平台型借款（微粒贷、借呗、闪电贷）每月同一天一笔扣走，明细却可能记成好几条：
                    // 同一天同一个借款的合成一行，点开看每一笔
                    let groups = Self.group(items)
                    Section {
                        ForEach(groups) { g in
                            if g.items.count > 1 {
                                DisclosureGroup {
                                    ForEach(g.items) { r in
                                        Button { editing = r } label: { row(r, compact: true).contentShape(Rectangle()) }
                                            .buttonStyle(.plain)
                                    }
                                } label: {
                                    row(g.items[0], total: g.total, count: g.items.count)
                                }
                            } else {
                                Button { editing = g.items[0] } label: { row(g.items[0]).contentShape(Rectangle()) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button { editing = g.items[0] } label: { Label("编辑", systemImage: "pencil") }
                                        Button(role: .destructive) { pendingDelete = g.items[0] } label: { Label("删除", systemImage: "trash") }
                                    }
                                    .swipeActions {
                                        Button(role: .destructive) { context.delete(g.items[0]) } label: { Label("删除", systemImage: "trash") }
                                    }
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

    /// 同一天、同一个借款的还款合成一组
    struct Group: Identifiable {
        var id: String
        var items: [Repayment]
        var total: Double
    }

    static func group(_ items: [Repayment]) -> [Group] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [Repayment]] = [:]
        for r in items.sorted(by: { $0.date < $1.date }) {
            let c = cal.dateComponents([.year, .month, .day], from: r.date)
            let key = String(format: "%04d-%02d-%02d|%@", c.year!, c.month!, c.day!, r.loan?.uid ?? "-")
            if map[key] == nil { order.append(key); map[key] = [] }
            map[key]!.append(r)
        }
        return order.map { k in
            let list = map[k]!
            return Group(id: k, items: list, total: list.reduce(0) { $0 + $1.amountCNY })
        }
    }

    private func row(_ r: Repayment, compact: Bool = false, total: Double? = nil, count: Int = 0) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.loan?.name ?? L("（借款已删除）"))
                    if count > 1 { Tag(text: LocalizedStringKey(L("%lld 笔", count)), color: .secondary) }
                }
                Text(r.date.formatted(Date.FormatStyle(locale: L10n.locale).month().day())
                     + (r.note.isEmpty ? "" : " · \(r.note)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Fmt.cny(total ?? r.amountCNY)).monospacedDigit()
        }
        .opacity(compact ? 0.85 : 1)
        .contentShape(Rectangle())
    }
}

struct LoanRow: View {
    let loan: Loan
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loan.name).font(.headline)
                if loan.isClosed { Tag(text: "已还清", color: .secondary) }
                else if loan.paidThisMonth() { Tag(text: "本月已还", color: .green) }
                Spacer()
                Text("剩 \(Fmt.cny(loan.remainingCNY))").monospacedDigit()
            }
            ProgressView(value: loan.progress)
            if loan.usesDrawLedger, !loan.isClosed, loan.drawsOwedKnown {
                Text(L("未还本金 %@ ＋ 剩余利息（估）%@", Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.drawsInterestTotal)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if loan.isClosed {
                    Text("已全部还清")
                } else if let d = loan.upcomingDues().first {
                    Text(L("%@ 要还 %@", Fmt.day(d.date), Fmt.cny(d.amountCNY)))
                } else {
                    if loan.dueDay > 0 { Text("每月 \(loan.dueDay) 号") }
                    if loan.monthlyCNY > 0 { Text("约 \(Fmt.cny(loan.monthlyCNY))/月") }
                }
                if loan.hasDraws, !loan.isClosed {
                    let n = (loan.draws ?? []).filter { !$0.isPaidOff }.count
                    Text(L("%lld 笔在还", n))
                }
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
    @State private var importing = false
    @State private var showAllDraws = false
    @State var editingDraw: LoanDraw?
    @State var addingDraw = false
    @State private var detailDraw: LoanDraw?

    var body: some View {
        AppList {
            if loan.hasDraws && loan.repayMethod == .none {
                // 微粒贷 / 借呗这类：多笔借款、每月固定日子把上个月借的钱汇总一起还
                drawsSummarySection
            }
            Section {
                LabeledContent(loan.hasDraws ? "累计借款" : "借款总额", value: Fmt.cny(loan.borrowedCNY))
                LabeledContent("已还", value: Fmt.cny(loan.paidCNY))
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("还剩", value: Fmt.cny(loan.remainingCNY))
                    if loan.usesDrawLedger, loan.drawsOwedKnown {
                        Text(L("= 未还本金 %@ ＋ 剩余需支付利息（估）%@", Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.drawsInterestTotal)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let ci = loan.cumulativeInterest, loan.repayMethod == .none {
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent("累计已付利息", value: Fmt.cny(ci))
                        Text("= 已还总额 − 已经还掉的本金（借入 − 现在还剩的本金）")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if loan.hasBalance, !loan.usesDrawLedger {
                    let after = loan.paidAfterBalance
                    let isLoan = loan.repayMethod != .none
                    let principal = max(0, loan.balancePrincipal - after)
                    // 本金和利息都来自截图、但平台本身没给"总共还欠"时（借呗这类），说清楚是怎么算的
                    let split = !isLoan && after <= 0 && loan.balancePrincipal >= 0
                        && loan.balanceCNY > loan.balancePrincipal + 0.01
                    if loan.isClosed {
                        Text("已全部还清（截图显示已结清）")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(after > 0
                             ? L("按 %@ 截图里平台显示的 %@，减去之后又还的 %@", Fmt.day(loan.balanceDate), Fmt.cny(loan.balanceCNY), Fmt.cny(after))
                             : isLoan
                             ? L("按 %@ 截图里的剩余本金（%@）；利息另算", Fmt.day(loan.balanceDate), Fmt.cny(loan.balanceCNY))
                             : split
                             ? L("剩余本金 %@ ＋ 还款计划里还要付的利息 %@（都来自截图）", Fmt.cny(principal), Fmt.cny(loan.balanceCNY - loan.balancePrincipal))
                             : L("按 %@ 截图里平台显示的数字（含利息）", Fmt.day(loan.balanceDate)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if loan.balancePrincipal > 0 { LabeledContent("其中剩余本金", value: Fmt.cny(principal)) }
                }
                if loan.repaymentsLookIncomplete, loan.repayMethod == .none {
                    Label("已还 + 还剩 比借的还少，还款记录可能还没导全，所以先不算利息。把还款记录从头截全再导入一次就好。", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let i = loan.interestEstimate, loan.repayMethod == .none {
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent("估算利息", value: Fmt.cny(i))
                        Text(L("= 累计已付利息 %@ ＋ 剩余需支付利息（估）%@", Fmt.cny(loan.cumulativeInterest ?? 0), Fmt.cny(loan.interestLeftEstimate ?? 0)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !loan.lender.isEmpty { LabeledContent("出借方", value: loan.lender) }
                if let next = loan.nextDueDate() {
                    LabeledContent("下次还款日", value: Fmt.day(next) + (loan.dueAmount(on: next) > 0 ? " · " + Fmt.cny(loan.dueAmount(on: next)) : ""))
                }
                if !loan.note.isEmpty { Text(loan.note).foregroundStyle(.secondary) }
                Toggle("已还清", isOn: $loan.isClosed)
            }
            if loan.repayMethod != .none { loanInfoSection }
            let upcoming = loan.upcomingDues()
            if !upcoming.isEmpty {
                Section {
                    ForEach(upcoming.prefix(12)) { dueRow($0) }
                    if upcoming.count > 12 {
                        DisclosureGroup(L("全部 %lld 期", upcoming.count)) {
                            ForEach(Array(upcoming.dropFirst(12))) { dueRow($0) }
                        }
                    }
                } header: {
                    Text("还款计划")
                } footer: {
                    Text(L("共 %lld 期，合计 %@", upcoming.count, Fmt.cny(upcoming.reduce(0) { $0 + $1.amountCNY })))
                }
            }
            if loan.hasDraws { drawsSection }
            Section {
                let reps = (loan.repayments ?? []).sorted { $0.date > $1.date }
                if reps.isEmpty { Text("还没有还款记录").foregroundStyle(.secondary) }
                ForEach(reps.prefix(12)) { r in repaymentRow(r) }
                if reps.count > 12 {
                    DisclosureGroup(L("全部 %lld 笔", reps.count)) {
                        ForEach(Array(reps.dropFirst(12))) { r in repaymentRow(r) }
                    }
                }
            } header: {
                Text("还款记录")
            } footer: {
                if loan.paidInterest > 0 {
                    Text(L("合计 %@，其中本金 %@、利息 %@", Fmt.cny(loan.paidCNY), Fmt.cny(loan.paidPrincipal), Fmt.cny(loan.paidInterest)))
                }
            }
        }
        .navigationTitle(loan.name)
        .toolbar {
            ToolbarItem { Button { importing = true } label: { Label("导入截图", systemImage: "text.viewfinder") } }
            ToolbarItem { Button("记一笔还款") { addingRepayment = true } }
            ToolbarItem { Button("编辑") { editing = true } }
        }
        .sheet(isPresented: $addingRepayment) { RepaymentEditView(loan: loan, repayment: nil) }
        .sheet(isPresented: $importing) { LoanImportView(preset: loan) }
        .sheet(item: $editingDraw) { LoanDrawEditView(loan: loan, draw: $0) }
        .sheet(item: $detailDraw) { LoanDrawDetailView(loan: loan, draw: $0) }
        .sheet(isPresented: $addingDraw) { LoanDrawEditView(loan: loan, draw: nil) }
        .sheet(item: $editingRepayment) { RepaymentEditView(loan: loan, repayment: $0) }
        .sheet(isPresented: $editing) { LoanEditView(loan: loan, onDelete: { dismiss() }) }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let r = pendingDelete { context.delete(r) }
        }
    }
}

extension LoanDetailView {
    /// 微粒贷 / 借呗这类「多笔借款 + 固定还款日汇总出账」的汇总
    @ViewBuilder var drawsSummarySection: some View {
        let active = (loan.draws ?? []).filter { !$0.isPaidOff }
        Section {
            HStack(alignment: .top) {
                StatCell(title: "本月应还", value: Fmt.cny(thisMonthDue()),
                         sub: loan.dueDay > 0 ? L("每月 %lld 号", loan.dueDay) : nil)
                StatCell(title: "本期应付利息", value: loan.currentPeriodInterest.map { Fmt.cny($0) } ?? "-",
                         sub: L("这一期要付的，不含已付的"))
            }
            // 「剩余本金」按「借款明细」每笔的还欠加起来（未还本金 + 剩余需支付利息估算），改一笔这里就变
            HStack(alignment: .top) {
                StatCell(title: "剩余本金", value: Fmt.cny(loan.remainingCNY),
                         sub: L("%lld 笔在还 · 含剩余利息（估）", active.count))
                StatCell(title: "其中未还本金", value: loan.principalLeftNow.map { Fmt.cny($0) } ?? "-")
            }
            HStack(alignment: .top) {
                StatCell(title: "估算利息", value: loan.interestEstimate.map { Fmt.cny($0) } ?? "-",
                         sub: L("已付 %@ ＋ 未付 %@", Fmt.cny(loan.cumulativeInterest ?? 0), Fmt.cny(loan.interestLeftEstimate ?? 0)))
                StatCell(title: "累计已付利息", value: loan.cumulativeInterest.map { Fmt.cny($0) } ?? "-")
            }
        } header: {
            Text("汇总")
        } footer: {
            Text("这几笔是在还的，上面的数字全都按「借款明细」里每一笔加起来：还剩 = 未还本金 ＋ 剩余需支付利息（估算）。改某一笔的金额，这里和其它页面立刻跟着变。")
        }
    }

    /// 这个月该还多少：有本月的计划就用计划，否则用「每月大约还」
    func thisMonthDue() -> Double {
        let cal = Calendar.current
        let now = Date()
        let dues = (loan.dues ?? []).filter { cal.isDate($0.date, equalTo: now, toGranularity: .month) }
        if !dues.isEmpty { return dues.reduce(0) { $0 + $1.amountCNY } }
        if let n = loan.nextDueDate(), cal.isDate(n, equalTo: now, toGranularity: .month) {
            return loan.dueAmount(on: n)
        }
        return max(0, loan.monthlyCNY)
    }

    /// 房贷、分期这类有固定还款方式的：期数、利率、利息
    @ViewBuilder var loanInfoSection: some View {
        let total = loan.termMonths
        let paidCount = loan.paidPeriods
        let future = loan.upcomingDues().reduce(0) { $0 + max(0, $1.interestPart) }
        Section {
            LabeledContent("还款方式", value: loan.repayMethod.title)
            if loan.annualRate > 0 {
                LabeledContent("年利率", value: String(format: "%.2f%%", loan.annualRate))
            }
            if total > 0 {
                LabeledContent("期数", value: paidCount.map { L("已还 %lld / %lld 期", $0, total) } ?? L("%lld 期", total))
                if let p = paidCount {
                    ProgressView(value: Double(p) / Double(total))
                }
            } else if loan.remainingMonths > 0 {
                LabeledContent("剩余期数", value: L("%lld 期", loan.remainingMonths))
            }
            if let end = loan.loanEndDate { LabeledContent("贷款到期", value: Fmt.fullDay(end)) }
            if loan.rateResetDate > Date.distantPast {
                LabeledContent("下次利率调整", value: Fmt.fullDay(loan.rateResetDate))
            }
            if loan.paidInterest > 0 { LabeledContent("已付利息", value: Fmt.cny(loan.paidInterest)) }
            if future > 0 { LabeledContent("以后还要付利息", value: Fmt.cny(future)) }
            if loan.paidInterest > 0, future > 0 {
                LabeledContent("利息总共", value: Fmt.cny(loan.paidInterest + future))
            }
        } header: {
            Text("贷款信息")
        } footer: {
            if !loan.isClosed {
                Text("每期金额是按「还款方式 + 利率 + 剩余期数」算的，和银行的计算方式一样。利率变了就重新截一张概要页导入，会按新利率重算。")
            }
        }
    }

    private func dueRow(_ d: LoanDue) -> some View {
        HStack {
            Text(Fmt.fullDay(d.date))
            Spacer()
            if d.interestPart >= 0, d.principalPart >= 0 {
                Text(L("本金 %@ + 利息 %@", Fmt.cny(d.principalPart), Fmt.cny(d.interestPart)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(Fmt.cny(d.amountCNY)).monospacedDigit()
        }
    }

    private func repaymentRow(_ r: Repayment) -> some View {
        Button { editingRepayment = r } label: {
            HStack {
                Text(r.date.formatted(date: .abbreviated, time: .omitted))
                if !r.note.isEmpty { Text(r.note).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if r.interestPart >= 0 {
                    Text(L("利息 %@", Fmt.cny(r.interestPart))).font(.caption).foregroundStyle(.secondary)
                }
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

    /// 借款明细：还在还的全部显示（每笔标出 未还本金 + 剩余利息（估） = 还欠），已还清的折叠
    @ViewBuilder var drawsSection: some View {
        let all = (loan.draws ?? []).sorted { $0.date > $1.date }
        let active = loan.drawOwedRows
        let done = all.filter(\.isPaidOff)
        Section {
            ForEach(active) { row in drawRow(row) }
            if !done.isEmpty {
                DisclosureGroup(L("已还清 %lld 笔，共 %@", done.count, Fmt.cny(done.reduce(0) { $0 + $1.amountCNY })), isExpanded: $showAllDraws) {
                    ForEach(done) { d in doneDrawRow(d) }
                }
            }
            Button { editingDraw = nil; addingDraw = true } label: { Label("添加借款明细", systemImage: "plus") }
        } header: {
            Text("借款明细")
        } footer: {
            if loan.usesDrawLedger, loan.drawsOwedKnown, !active.isEmpty {
                Text(L("在还 %lld 笔：未还本金 %@ ＋ 剩余利息（估）%@ ＝ 还欠 %@（和上面「剩余本金」是同一个数）",
                       active.count, Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.drawsInterestTotal), Fmt.cny(loan.drawsOwedTotal)))
            } else {
                Text(L("在还 %lld 笔、已还清 %lld 笔。点一笔看它的总借款、期数、利率和还剩多少（未还本金 ＋ 剩余利息）。", active.count, done.count))
            }
        }
    }

    private func drawRow(_ row: DrawOwed) -> some View {
        Button { detailDraw = row.draw } label: { drawLabel(row).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .swipeActions {
                Button(role: .destructive) { context.delete(row.draw) } label: { Label("删除", systemImage: "trash") }
            }
            .contextMenu {
                Button { detailDraw = row.draw } label: { Label("查看", systemImage: "info.circle") }
                Button { editingDraw = row.draw } label: { Label("编辑", systemImage: "pencil") }
                Button(role: .destructive) { context.delete(row.draw) } label: { Label("删除", systemImage: "trash") }
            }
    }

    private func doneDrawRow(_ d: LoanDraw) -> some View {
        Button { detailDraw = d } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(Fmt.fullDay(d.date)); Spacer()
                    Text(L("借 %@", Fmt.cny(d.amountCNY))).monospacedDigit()
                }
                Text("已还清").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) { context.delete(d) } label: { Label("删除", systemImage: "trash") }
        }
        .contextMenu {
            Button { detailDraw = d } label: { Label("查看", systemImage: "info.circle") }
            Button { editingDraw = d } label: { Label("编辑", systemImage: "pencil") }
            Button(role: .destructive) { context.delete(d) } label: { Label("删除", systemImage: "trash") }
        }
    }

    private func drawLabel(_ row: DrawOwed) -> some View {
        let d = row.draw
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(Fmt.fullDay(d.date))
                Spacer()
                Text(L("借 %@", Fmt.cny(d.amountCNY))).monospacedDigit()
            }
            HStack(spacing: 8) {
                if row.owed >= 0 { Text(L("还欠 %@", Fmt.cny(row.owed))).fontWeight(.medium) }
                if d.periodsLeft >= 0 { Text(L("还剩 %lld 期", d.periodsLeft)) }
                if !d.method.isEmpty { Text(d.method) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if row.owed >= 0 {
                Text(L("未还本金 %@ ＋ 剩余利息（估）%@", Fmt.cny(row.principal), Fmt.cny(row.interest)))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// 一笔借款的详细情况：总借款、总期数、已还/剩余期数、分期方式、利率、剩余本金
struct LoanDrawDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let loan: Loan
    let draw: LoanDraw
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("总借款", value: Fmt.cny(draw.amountCNY))
                    LabeledContent("借款日", value: Fmt.fullDay(draw.date))
                    LabeledContent("状态", value: draw.isPaidOff ? L("已还清") : L("还款中"))
                    if !draw.method.isEmpty { LabeledContent("分期方式", value: draw.method) }
                }
                if !draw.isPaidOff {
                    Section {
                        if let total = termTotal {
                            LabeledContent("总期数", value: L("%lld 期", total))
                            LabeledContent("已还期数", value: L("%lld 期", max(0, draw.paidPeriods)))
                            LabeledContent("剩余期数", value: L("%lld 期", max(0, total - max(0, draw.paidPeriods))))
                        } else if draw.periodsLeft >= 0 {
                            LabeledContent("剩余期数", value: L("%lld 期", draw.periodsLeft))
                        }
                        if draw.annualRate > 0 { LabeledContent("年利率", value: String(format: "%.2f%%", draw.annualRate)) }
                        if let per = perPeriod { LabeledContent("每期大约还", value: Fmt.cny(per)) }
                    } footer: {
                        if draw.termMonths > 0 && draw.paidPeriods == 0 {
                            Text("总期数是从截图里认出来的；如果没认到，就只显示剩余期数。")
                        }
                    }
                    // 剩余本金 = 「借款明细」里这一笔的「还欠」= 未还本金 + 剩余需支付利息（估算）
                    Section {
                        if let owed = draw.owedTotal {
                            VStack(alignment: .leading, spacing: 2) {
                                LabeledContent("剩余本金", value: Fmt.cny(owed))
                                Text(L("= 未还本金 %@ ＋ 剩余需支付利息（估）%@", Fmt.cny(draw.principalLeft ?? 0), Fmt.cny(draw.interestLeft ?? 0)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let p = draw.principalLeft, p > 0 { LabeledContent("其中未还本金", value: Fmt.cny(p)) }
                        if let i = draw.interestLeft, i > 0 { LabeledContent("剩余需支付利息（估）", value: Fmt.cny(i)) }
                        if draw.owedCNY > 0, let owed = draw.owedTotal, abs(draw.owedCNY - owed) > 1 {
                            LabeledContent("平台显示提前还清要还", value: Fmt.cny(draw.owedCNY))
                        }
                    } footer: {
                        Text("改了这笔的「还欠」，借款页的还剩、剩余本金、估算利息和每月计划会一起跟着变。")
                    }
                } else {
                    Section {
                        LabeledContent("这笔已经全部还清", value: Fmt.cny(draw.amountCNY))
                    }
                }
                Section {
                    Button { editing = true } label: { Label("编辑这笔", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("删除这笔", systemImage: "trash") }
                }
            }
            .navigationTitle("这笔借款")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(isPresented: $editing) { LoanDrawEditView(loan: loan, draw: draw) }
            .deleteConfirm($confirmDelete) {
                context.delete(draw)
                dismiss()
            }
        }
    }

    private var termTotal: Int? {
        if draw.termMonths > 0 { return draw.termMonths }
        if draw.paidPeriods > 0, draw.periodsLeft > 0 { return draw.paidPeriods + draw.periodsLeft }
        return nil
    }

    private var perPeriod: Double? {
        guard let n = termTotal, n > 1, draw.annualRate > 0, draw.amountCNY > 0 else { return nil }
        return LoanDraw.annuityPayment(principal: draw.amountCNY, monthlyRate: draw.annualRate / 1200, periods: n).rounded(to: 2)
    }
}

/// 编辑一笔借款明细
struct LoanDrawEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let loan: Loan
    let draw: LoanDraw?

    @State private var date = Date()
    @State private var amount: Double = 0
    @State private var paidOff = false
    @State private var method = ""
    @State private var confirmDelete = false
    @State private var interestOnly = false
    @State private var rate: Double = 0
    @State private var left = 0
    @State private var nextDate = Date()
    // 还剩 = 未还本金 + 剩余需支付利息（估算），三个格子互相联动
    @State private var principalField: Double = 0
    @State private var interestField: Double = 0
    @State private var owedField: Double = 0
    @State private var principalEdited = false
    @State private var interestEdited = false
    @State private var baselinePrincipal: Double = 0
    @State private var baselineInterest: Double = 0
    @State private var loaded = false
    @State private var syncing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("借款日期", selection: $date, displayedComponents: .date)
                    AmountField(title: "借款金额", value: $amount, suffix: "元")
                    Toggle("已还清", isOn: $paidOff)
                }
                if !paidOff {
                    Section {
                        AmountField(title: "还欠（未还本金 ＋ 剩余利息）", value: $owedField, suffix: "元")
                        AmountField(title: "其中未还本金", value: $principalField, suffix: "元")
                        AmountField(title: "剩余需支付利息（估）", value: $interestField, suffix: "元")
                        TextField("还款方式", text: $method, prompt: Text("例如：先息后本（可不填）"))
                    } header: {
                        Text("这笔还剩多少")
                    } footer: {
                        Text("三个数是一体的：改「还欠」会自动把差值算到未还本金上；改未还本金或利息，「还欠」跟着变。改完这里，借款页的还剩、剩余本金、估算利息和每月计划都会一起变。")
                    }
                    Section {
                        Toggle("这笔按先息后本还（每期只还利息）", isOn: $interestOnly)
                        if interestOnly {
                            HStack {
                                Text("年利率")
                                Spacer()
                                DecimalTextField(value: $rate).frame(width: 80)
                                Text("%")
                            }
                            Stepper(value: $left, in: 0...120) {
                                LabeledContent("还剩几期", value: left > 0 ? L("%lld 期", left) : L("不知道"))
                            }
                            DatePicker("下一期什么时候还", selection: $nextDate, displayedComponents: .date)
                        }
                    } footer: {
                        Text("先息后本：每期只还利息（本金 × 月利率），最后一期连本带利一起还。多笔借款各自算，同一天的加在一起。")
                    }
                }
                if draw != nil {
                    Section {
                        Button("删除这笔借款明细", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .sheetForm(minHeight: 480)
            .navigationTitle(draw == nil ? "添加借款明细" : "编辑借款明细")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled(amount <= 0)
                }
            }
            .deleteConfirm($confirmDelete) {
                if let d = draw { context.delete(d) }
                dismiss()
            }
            .onAppear {
                if let d = draw {
                    date = d.date; amount = d.amountCNY; paidOff = d.isPaidOff
                    method = d.method
                    interestOnly = d.method.contains("先息后本")
                    rate = max(0, d.annualRate)
                    left = max(0, d.periodsLeft)
                    nextDate = d.nextDueDate > Date.distantPast ? d.nextDueDate : Date()
                    let p = d.principalLeft ?? max(0, d.amountCNY)
                    let i = d.interestLeft ?? 0
                    principalField = p
                    interestField = i
                    owedField = (p + i).rounded(to: 2)
                }
                baselinePrincipal = principalField
                baselineInterest = interestField
                loaded = true
            }
            .onChange(of: principalField) { _, new in
                guard loaded, !syncing, new != baselinePrincipal else { return }
                principalEdited = true
                syncing = true
                owedField = (principalField + interestField).rounded(to: 2)
                syncing = false
            }
            .onChange(of: interestField) { _, new in
                guard loaded, !syncing, new != baselineInterest else { return }
                interestEdited = true
                syncing = true
                owedField = (principalField + interestField).rounded(to: 2)
                syncing = false
            }
            .onChange(of: owedField) { _, new in
                guard loaded, !syncing else { return }
                guard new != baselinePrincipal + baselineInterest else { return }
                principalEdited = true
                syncing = true
                principalField = max(0, (new - interestField).rounded(to: 2))
                syncing = false
            }
            .onChange(of: amount) { _, new in
                guard loaded, !principalEdited else { return }
                syncing = true
                principalField = new
                baselinePrincipal = new
                owedField = (new + interestField).rounded(to: 2)
                syncing = false
            }
        }
    }

    private func save() {
        let d: LoanDraw
        if let x = draw { d = x } else { d = LoanDraw(date: date, amountCNY: amount, loan: loan); context.insert(d) }
        d.date = date; d.amountCNY = amount; d.status = paidOff ? 1 : 0
        d.method = interestOnly ? L("先息后本") : method
        d.annualRate = interestOnly && rate > 0 ? rate : -1
        d.periodsLeft = interestOnly ? (left > 0 ? left : -1) : d.periodsLeft
        d.nextDueDate = interestOnly ? nextDate : d.nextDueDate
        if paidOff {
            d.owedCNY = 0; d.principalLeftCNY = 0; d.interestLeftCNY = 0
        } else {
            // 手工改过才写死，没改就留着让程序按利率/期数自动算
            if principalEdited || draw == nil { d.principalLeftCNY = max(0, principalField).rounded(to: 2) }
            d.interestLeftCNY = interestEdited ? max(0, interestField).rounded(to: 2) : -1
            d.owedCNY = d.owedTotal ?? -1
        }
        if interestOnly, loan.method == 0 { loan.method = RepayMethod.interestOnly.rawValue }
        loan.principalCNY = (loan.draws ?? []).reduce(0) { $0 + $1.amountCNY } + (draw == nil && !(loan.draws ?? []).contains(d) ? amount : 0)
    }
}

/// 接下来几个月每月要还多少（所有借款加起来），方便提前换日元
struct UpcomingMonthsSection: View {
    let loans: [Loan]

    var body: some View {
        let months = Self.plan(loans)
        if !months.isEmpty {
            Section {
                ForEach(months, id: \.month) { m in
                    DisclosureGroup {
                        ForEach(Array(m.items.enumerated()), id: \.offset) { _, it in
                            HStack(spacing: 6) {
                                Text(it.name)
                                Text(Fmt.day(it.date)).foregroundStyle(.secondary)
                                if it.paidOff { Tag(text: "已还清", color: .secondary) }
                                Spacer()
                                Text(Fmt.cny(it.amount)).monospacedDigit()
                            }
                            .font(.callout)
                        }
                    } label: {
                        HStack {
                            Text(Fmt.month(m.month))
                            Spacer()
                            Text(Fmt.cny(m.total)).monospacedDigit().bold()
                        }
                    }
                }
            } header: {
                Text("接下来每月要还")
            } footer: {
                Text("有还款计划的按计划金额，其他按「每月大约还」估算。已经还清的借款也列出来，后面标着「已还清」。")
            }
        }
    }

    struct Item { var name: String; var date: Date; var amount: Double; var paidOff: Bool = false }
    struct Month { var month: Date; var items: [Item]; var total: Double }

    static func plan(_ loans: [Loan], months count: Int = 6, now: Date = Date()) -> [Month] {
        let cal = Calendar.current
        let start = Stats.monthStart(now)
        guard let end = cal.date(byAdding: .month, value: count, to: start) else { return [] }
        var items: [Item] = []
        for l in loans {
            // 今天以后的计划
            let dues = l.upcomingDues(after: now).filter { $0.date < end }
            for d in dues { items.append(Item(name: l.name, date: d.date, amount: d.amountCNY)) }
            // 这个月已经还过、计划里又没有的（比如已经还清的闪电贷、本月 2 号已经扣过的微粒贷）：
            // 用实际的还款记录列出来，标上「已还清」
            let dueMonths = Set(dues.map { Stats.monthStart($0.date) })
            let reps = (l.repayments ?? []).filter { $0.date >= start && $0.date <= now && $0.date < end }
            for r in reps where !dueMonths.contains(Stats.monthStart(r.date)) {
                items.append(Item(name: l.name, date: r.date, amount: r.amountCNY, paidOff: l.isClosed))
            }
        }
        let grouped = Dictionary(grouping: items) { Stats.monthStart($0.date) }
        return grouped.keys.sorted().map { m in
            let its = grouped[m]!.sorted { $0.date < $1.date }
            return Month(month: m, items: its, total: its.reduce(0) { $0 + $1.amount })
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
    @State private var useBalance = false
    @State private var balance: Double = 0
    @State private var balancePrincipal: Double = 0
    @State private var balanceDate = Date()
    @State private var confirmClear = false
    @State private var method = 0
    @State private var annualRate: Double = 0
    @State private var termMonths = 0
    @State private var remainingMonths = 0
    @State private var rateResetDate = Date()
    @State private var hasRateReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name, prompt: Text("例如：借呗、信用卡分期"))
                    TextField("出借方", text: $lender, prompt: Text("可不填"))
                }
                Section {
                    if let l = loan, l.hasDraws {
                        LabeledContent("借款总额", value: Fmt.cny(l.borrowedCNY))
                    } else {
                        AmountField(title: "借款总额", value: $principal, suffix: "元")
                    }
                    if loan == nil {
                        AmountField(title: "之前已经还了", value: $alreadyPaid, suffix: "元")
                    }
                    AmountField(title: "每月大约还", value: $monthly, suffix: "元")
                    Picker("每月还款日", selection: $dueDay) {
                        Text("不固定").tag(0)
                        ForEach(1...31, id: \.self) { Text("\($0) 号").tag($0) }
                    }
                }
                if let l = loan, l.usesDrawLedger {
                    Section {
                        Text(L("这笔有多笔借款明细，还剩 = 每笔的「未还本金 ＋ 剩余需支付利息（估）」加起来。要改数字就去「借款明细」里改单笔，这里不用填。"))
                            .font(.callout).foregroundStyle(.secondary)
                    } header: {
                        Text("还剩多少")
                    }
                } else if loan != nil {
                    Section {
                        Toggle("按平台显示的数字算还剩", isOn: $useBalance)
                        if useBalance {
                            AmountField(title: "平台显示还欠（含利息）", value: $balance, suffix: "元")
                            AmountField(title: "其中剩余本金", value: $balancePrincipal, suffix: "元")
                            DatePicker("这是哪天的数字", selection: $balanceDate, displayedComponents: .date)
                        }
                    } header: {
                        Text("还剩多少")
                    } footer: {
                        Text(useBalance
                             ? "还剩 = 这个数字 − 这天之后又还的钱。剩余本金不知道就填 0。"
                             : "关掉时：还剩 = 借款总额 − 已还。")
                    }
                }
                Section {
                    Picker("还款方式", selection: $method) {
                        ForEach(RepayMethod.allCases) { m in Text(m.title).tag(m.rawValue) }
                    }
                    if method != 0 {
                        HStack {
                            Text("年利率")
                            Spacer()
                            DecimalTextField(value: $annualRate).frame(width: 80)
                            Text("%")
                        }
                        Stepper(value: $termMonths, in: 0...600) {
                            LabeledContent("总期数", value: termMonths > 0 ? L("%lld 期", termMonths) : L("不知道"))
                        }
                        Stepper(value: $remainingMonths, in: 0...600) {
                            LabeledContent("剩余期数", value: remainingMonths > 0 ? L("%lld 期", remainingMonths) : L("不知道"))
                        }
                        Toggle("有重定价日（浮动利率）", isOn: $hasRateReset)
                        if hasRateReset { DatePicker("下次利率调整", selection: $rateResetDate, displayedComponents: .date) }
                    }
                } header: {
                    Text("还款方式（房贷、分期这类）")
                } footer: {
                    Text("填了年利率和剩余期数，保存后会自动按这个算出以后每期的钱（先息后本＝前面只还利息、最后一期连本带利）。利率变了改这里的年利率再保存，就会重算。")
                }
                Section {
                    TextField("备注", text: $note, axis: .vertical)
                }
                if let l = loan, l.hasDraws || !(l.dues ?? []).isEmpty || (l.repayments ?? []).contains(where: { $0.uid.hasPrefix("rep:") }) {
                    Section {
                        Button("清空从截图导入的记录", role: .destructive) { confirmClear = true }
                            .frame(maxWidth: .infinity)
                    } footer: {
                        Text("删除这笔借款下所有截图导入的借款明细、还款记录和还款计划（手动记的还款保留），然后可以重新导入。")
                    }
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
            .deleteConfirm($confirmClear, title: "清空从截图导入的记录？") {
                if let l = loan { Self.clearImported(l, context: context) }
                dismiss()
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
                    useBalance = l.hasBalance
                    balance = max(0, l.balanceCNY); balancePrincipal = max(0, l.balancePrincipal)
                    balanceDate = l.hasBalance ? l.balanceDate : Date()
                    method = l.method; annualRate = l.annualRate
                    termMonths = l.termMonths; remainingMonths = l.remainingMonths
                    hasRateReset = l.rateResetDate > Date.distantPast
                    rateResetDate = hasRateReset ? l.rateResetDate : Date()
                }
            }
        }
    }

    static func clearImported(_ l: Loan, context: ModelContext) {
        for d in l.draws ?? [] { context.delete(d) }
        for d in l.dues ?? [] { context.delete(d) }
        for r in l.repayments ?? [] where r.uid.hasPrefix("rep:") { context.delete(r) }
        l.balanceCNY = -1; l.balancePrincipal = -1; l.balanceDate = .distantPast
        l.principalCNY = 0
        try? context.save()
    }

    private func save() {
        if let l = loan {
            l.name = name; l.lender = lender
            if !l.hasDraws { l.principalCNY = principal }
            l.monthlyCNY = monthly; l.dueDay = dueDay; l.note = note
            let rateChanged = l.method != method || l.annualRate != annualRate || l.remainingMonths != remainingMonths
            l.method = method; l.annualRate = annualRate
            l.termMonths = termMonths; l.remainingMonths = remainingMonths
            l.rateResetDate = hasRateReset ? rateResetDate : .distantPast
            if useBalance {
                // 选的是某一天：记成那天结束，当天的还款算在这个数字里
                let cal = Calendar.current
                let end = cal.date(byAdding: DateComponents(day: 1, second: -1), to: cal.startOfDay(for: balanceDate)) ?? balanceDate
                if l.balanceCNY != balance || !cal.isDate(l.balanceDate, inSameDayAs: balanceDate) || !l.hasBalance {
                    l.balanceDate = l.hasBalance && cal.isDate(l.balanceDate, inSameDayAs: balanceDate) ? l.balanceDate : end
                }
                l.balanceCNY = balance
                l.balancePrincipal = balancePrincipal > 0 ? balancePrincipal : -1
            } else {
                l.balanceCNY = -1; l.balancePrincipal = -1; l.balanceDate = .distantPast
            }
            // 改了还款方式 / 利率 / 期数 就按新数字重算以后的还款计划
            if method != 0, annualRate > 0, l.planMonths > 0, l.planPrincipal > 0, rateChanged {
                l.rebuildDues(context: context)
            }
        } else {
            let l = Loan(name: name, lender: lender, principalCNY: principal, monthlyCNY: monthly, dueDay: dueDay, note: note)
            context.insert(l)
            if alreadyPaid > 0 {
                context.insert(Repayment(date: Date(), amountCNY: alreadyPaid, note: L("录入前已还"), loan: l))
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
