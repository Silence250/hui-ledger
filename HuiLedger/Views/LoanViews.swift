import SwiftUI
import SwiftData

/// 借款与还款：从「记账」页右上角的「还款」按钮进来（不再单独占一个页签）
struct LoanHomeView: View {
    @State private var mode = 0
    @State private var adding = false
    @State private var importing = false
    @State private var addingCard = false
    @State private var importingCard = false
    @State private var addingFixed = false

    var body: some View {
            Group {
                if mode == 0 { LoansPage() } else { RepaymentsByMonthPage() }
            }
            #if DEBUG
            // 仅调试版：-loanMode 1 启动后直接看「按月份」（截图 / 卡顿检查用）
            .task {
                if UserDefaults.standard.integer(forKey: "loanMode") == 1 { mode = 1 }
            }
            #endif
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
                ToolbarItem {
                    Menu {
                        Button { adding = true } label: { Label("添加借款", systemImage: "plus") }
                        Button { addingCard = true } label: { Label("添加信用卡", systemImage: "creditcard") }
                        Button { addingFixed = true } label: { Label("添加每月固定支出", systemImage: "repeat") }
                    } label: { Label("添加", systemImage: "plus") }
                }
                ToolbarItem {
                    Menu {
                        Button { importing = true } label: { Label("导入借款截图", systemImage: "text.viewfinder") }
                        Button { importingCard = true } label: { Label("导入信用卡账单截图", systemImage: "creditcard.viewfinder") }
                    } label: { Label("导入", systemImage: "text.viewfinder") }
                }
            }
            .sheet(isPresented: $adding) { LoanEditView(loan: nil) }
            .sheet(isPresented: $importing) { LoanImportView() }
            .sheet(isPresented: $addingCard) { CreditCardEditView(card: nil) }
            .sheet(isPresented: $importingCard) { CreditCardImportView() }
            .sheet(isPresented: $addingFixed) { FixedExpenseEditView(loan: nil) }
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
    @Query(sort: \CreditCard.dueDate) private var cards: [CreditCard]
    @State private var quickRepay: Loan?
    @State private var pendingDelete: Loan?
    @State private var debugOpen: Loan?
    @State private var addingCard = false
    @State private var importingCard = false
    @State private var editingCard: CreditCard?
    @State private var pendingCardDelete: CreditCard?
    @State private var showPaidCards = false
    @State private var addingFixed = false
    @State private var editingFixed: Loan?

    var body: some View {
        AppList {
            // 普通借款和每月固定支出分开：固定支出没有「还剩」「利息」，不算进上面的欠款数字
            let debts = loans.filter { !$0.isFixed }
            let open = debts.filter { !$0.isClosed }
            let fixed = loans.filter { $0.isFixed && !$0.isClosed }
            if loans.isEmpty && cards.isEmpty {
                ContentUnavailableView("还没有借款", systemImage: "creditcard",
                                       description: Text("点右上角 + 添加，或者用截图按钮导入微粒贷等借款 App 的记录。每笔借款可以设每月还款日，到期前会提醒你"))
            } else {
                if !loans.isEmpty {
                    Section {
                        HStack(alignment: .top) {
                            StatCell(title: "总共还剩", value: Fmt.cny(open.reduce(0) { $0 + $1.remainingCNY }),
                                     sub: L("%lld 笔未还清", open.count))
                            // 这个月应还的总额：借款本月各期（已还 + 未还）+ 信用卡本期应还（到期日在这个月里的）
                            if let next = UpcomingMonthsSection.plan(loans, cards: cards, months: 1).first {
                                StatCell(title: "本月要还合计", value: Fmt.cny(next.total),
                                         sub: cardInNext(next))
                            } else {
                                StatCell(title: "本月要还合计", value: "-")
                            }
                        }
                        HStack(alignment: .top) {
                            StatCell(title: "已还", value: Fmt.cny(debts.reduce(0) { $0 + $1.paidCNY }))
                            let interest = debts.compactMap(\.interestEstimate).reduce(0, +)
                            if debts.contains(where: { $0.interestEstimate != nil }) {
                                StatCell(title: "估算利息", value: Fmt.cny(interest))
                            }
                        }
                    }
                }
                UpcomingMonthsSection(loans: loans, cards: cards)
            }
            if !open.isEmpty {
                Section {
                    ForEach(open) { loan in row(loan) }
                } header: {
                    HStack {
                        Text("借款")
                        Spacer()
                        Text(L("%lld 笔", open.count)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !fixed.isEmpty {
                Section {
                    ForEach(fixed) { l in fixedRow(l) }
                } header: {
                    HStack {
                        Text("每月固定支出")
                        Spacer()
                        Text(L("每月 %@", Fmt.cny(fixed.reduce(0) { $0 + $1.monthlyCNY }))).font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("会钱、房租这类每月固定要交的钱。往右滑「本月已交」一键记一笔；每个月都算进上面的「本月要还合计」和「按月份」。")
                }
            }
            creditCardSection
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
        .sheet(isPresented: $addingFixed) { FixedExpenseEditView(loan: nil) }
        .sheet(item: $editingFixed) { FixedExpenseEditView(loan: $0) }
        .task { CreditCard.backfillPayments(context) }
        .sheet(isPresented: $addingCard) { CreditCardEditView(card: nil) }
        .sheet(isPresented: $importingCard) { CreditCardImportView() }
        .sheet(item: $editingCard) { CreditCardEditView(card: $0) }
        .deleteConfirm(Binding(get: { pendingCardDelete != nil }, set: { if !$0 { pendingCardDelete = nil } }),
                       title: "删除这张信用卡？") {
            if let c = pendingCardDelete { context.delete(c) }
        }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                       title: "删除这笔借款和它的所有还款记录？") {
            if let l = pendingDelete { context.delete(l) }
        }
    }

    private func fixedRow(_ l: Loan) -> some View {
        NavigationLink { FixedExpenseDetailView(loan: l) } label: { FixedExpenseRow(loan: l) }
            .contextMenu {
                if !l.paidThisMonth() {
                    Button { FixedExpense.markPaid(l, context: context) } label: { Label("本月已交", systemImage: "checkmark.circle") }
                }
                Button { quickRepay = l } label: { Label("记一笔（改金额 / 日期）", systemImage: "plus.circle") }
                Button { editingFixed = l } label: { Label("修改", systemImage: "pencil") }
                Button(role: .destructive) { pendingDelete = l } label: { Label("删除", systemImage: "trash") }
            }
            .swipeActions(edge: .leading) {
                if !l.paidThisMonth() {
                    Button("本月已交") { FixedExpense.markPaid(l, context: context) }.tint(.green)
                }
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { pendingDelete = l } label: { Label("删除", systemImage: "trash") }
            }
    }

    private func row(_ loan: Loan) -> some View {
        NavigationLink {
            if loan.isFixed { FixedExpenseDetailView(loan: loan) } else { LoanDetailView(loan: loan) }
        } label: {
            if loan.isFixed { FixedExpenseRow(loan: loan) } else { LoanRow(loan: loan) }
        }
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

    // MARK: - 信用卡（和借款分开放：信用卡没有利息、没有期数，统计口径也不一样）

    @ViewBuilder private var creditCardSection: some View {
        let unpaid = cards.filter { !$0.isPaid }.sorted { $0.dueDate < $1.dueDate }
        let paid = cards.filter(\.isPaid).sorted { $0.dueDate > $1.dueDate }
        let total = unpaid.reduce(0) { $0 + $1.amountCNY }
        if !cards.isEmpty {
            Section {
                if unpaid.isEmpty {
                    Text("本期都还清了").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(unpaid) { c in cardRow(c) }
                if !paid.isEmpty {
                    DisclosureGroup(L("本期已还 %lld 张", paid.count), isExpanded: $showPaidCards) {
                        ForEach(paid) { c in cardRow(c) }
                    }
                }
            } header: {
                HStack {
                    Text("信用卡")
                    Spacer()
                    if total > 0 {
                        Text(L("本期应还 %@", Fmt.cny(total))).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("只记每张卡这一期要还多少；还款明细、分期和消费记录不在这里。点一行可以改金额和到期日。")
            }
        } else if !loans.isEmpty {
            Section {
                Button { addingCard = true } label: { Label("添加信用卡", systemImage: "creditcard") }
                Button { importingCard = true } label: { Label("导入信用卡账单截图", systemImage: "text.viewfinder") }
            } header: {
                Text("信用卡")
            } footer: {
                Text("信用卡账单可以手动加，也可以导入云闪付、支付宝、微信的「信用卡还款」截图。")
            }
        }
    }

    private func cardRow(_ c: CreditCard) -> some View {
        Button { editingCard = c } label: { CreditCardRow(card: c) }
            .buttonStyle(.plain)
            .contextMenu {
                Button { togglePaid(c) } label: {
                    Label(c.isPaid ? "改成本期未还" : "标记本期已还", systemImage: c.isPaid ? "arrow.uturn.left" : "checkmark.circle")
                }
                Button { editingCard = c } label: { Label("修改", systemImage: "pencil") }
                Button(role: .destructive) { pendingCardDelete = c } label: { Label("删除这张卡", systemImage: "trash") }
            }
            .swipeActions(edge: .leading) {
                Button(c.isPaid ? "改未还" : "已还清") { togglePaid(c) }.tint(.green)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { pendingCardDelete = c } label: { Label("删除", systemImage: "trash") }
            }
    }

    private func togglePaid(_ c: CreditCard) {
        c.isPaid.toggle()
        c.paidDate = c.isPaid ? Date() : .distantPast
        c.syncPaymentRecord(context: context)   // 记下 / 删掉这一期的信用卡还款（「按月份」统计用）
        try? context.save()
    }

    /// 「下一期要还合计」下面那行小字：这个月里含多少信用卡
    private func cardInNext(_ m: UpcomingMonthsSection.Month) -> String? {
        let cardItems = m.items.filter { $0.isCard && !$0.skipTotal }
        guard !cardItems.isEmpty else { return nil }
        let sum = cardItems.reduce(0) { $0 + $1.amount }
        return L("含信用卡 %@（%lld 张）", Fmt.cny(sum), cardItems.count)
    }
}

/// 按月份看：每个月实际还了多少
///
/// 最上面是所选年份的合计和笔数（年份可切换），下面从最新月份往下排，
/// 只列这一年的、已经发生过的月份——不列未来的月份（未来要还多少看「按借款」）。
/// 还款记录可能有几百条，这里预计算 + 按年过滤，Mac 上切换不会再卡。
struct RepaymentsByMonthPage: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Repayment.date, order: .reverse) private var repayments: [Repayment]
    @Query(sort: \CardPayment.date, order: .reverse) private var cardPayments: [CardPayment]
    @State private var pendingCardDelete: CardPayment?
    @State private var editing: Repayment?
    @State private var pendingDelete: Repayment?
    /// nil = 还没选过，用「有记录的最新年份」
    @State private var pickedYear: Int?

    var body: some View {
        let cal = Calendar.current
        let history = Self.historyBlocks(repayments, cards: cardPayments)
        let years = Self.years(history)
        let currentYear = cal.component(.year, from: Date())
        let year = pickedYear ?? years.first ?? currentYear
        let blocks = history.filter { cal.component(.year, from: $0.month) == year }
        let total = blocks.reduce(0) { $0 + $1.total }
        let count = blocks.reduce(0) { $0 + $1.count }

        LazyCardList {
            if history.isEmpty {
                ContentUnavailableView("还没有还款记录", systemImage: "calendar",
                                       description: Text("在「按借款」里选一笔借款，记一笔还款"))
            } else {
                Section {
                    HStack {
                        Text("年份")
                        Spacer()
                        Picker("年份", selection: Binding(get: { year }, set: { pickedYear = $0 })) {
                            ForEach(years, id: \.self) { Text(Fmt.year($0)).tag($0) }
                        }
                        .labelsHidden()
                    }
                    HStack(alignment: .top) {
                        StatCell(title: "\(Fmt.year(year)) 已还合计", value: Fmt.cny(total))
                        StatCell(title: "笔数", value: "\(count)")
                    }
                } footer: {
                    Text("这一年每个月实际还了多少（含本月已经还的），借款、每月固定支出和信用卡都算。信用卡标「本期已还」、固定支出点「本月已交」时自动记一笔。以后每个月要还多少，看「按借款」里的「接下来每月要还」。")
                }

                ForEach(blocks, id: \.month) { block in
                    Section {
                        ForEach(block.entries) { e in
                          switch e.kind {
                          case .card(let p):
                            cardRow(p)
                                .contextMenu {
                                    Button(role: .destructive) { pendingCardDelete = p } label: { Label("删除", systemImage: "trash") }
                                }
                                .swipeActions {
                                    Button(role: .destructive) { context.delete(p) } label: { Label("删除", systemImage: "trash") }
                                }
                          case .group(let g):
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
                        }
                    } header: {
                        HStack {
                            Text(Fmt.month(block.month))
                            Spacer()
                            Text("合计 \(Fmt.cny(block.total))").monospacedDigit()
                        }
                    }
                }

                if blocks.isEmpty {
                    Section {
                        Text("这一年还没有还款记录")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { CreditCard.backfillPayments(context) }
        .sheet(item: $editing) { r in
            if let loan = r.loan { RepaymentEditView(loan: loan, repayment: r) }
        }
        .deleteConfirm(Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            if let r = pendingDelete { context.delete(r) }
        }
        .deleteConfirm(Binding(get: { pendingCardDelete != nil }, set: { if !$0 { pendingCardDelete = nil } }),
                       title: "删除这笔信用卡还款记录？") {
            if let p = pendingCardDelete { context.delete(p) }
        }
    }

    private func cardRow(_ p: CardPayment) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "creditcard").font(.caption).foregroundStyle(.secondary)
                    Text(L("信用卡 %@", p.title))
                }
                Text(p.date.formatted(Date.FormatStyle(locale: L10n.locale).month().day()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Fmt.cny(p.amountCNY)).monospacedDigit()
        }
        .contentShape(Rectangle())
    }

    // MARK: 预计算

    /// 同一天、同一个借款的还款合成一组
    struct Group: Identifiable {
        var id: String
        var items: [Repayment]
        var total: Double
    }

    /// 一个月里的一行：借款还款（同一天同一笔借款合成一组）或一笔信用卡还款，按日期排在一起
    struct Entry: Identifiable {
        enum Kind { case group(Group), card(CardPayment) }
        var id: String
        var date: Date
        var kind: Kind
    }

    struct MonthBlock: Identifiable {
        var id: Date { month }
        var month: Date
        var groups: [Group]
        var cards: [CardPayment] = []
        var total: Double
        var count: Int
        /// 借款和信用卡按日期排好的行
        var entries: [Entry] {
            let a = groups.map { Entry(id: "g:" + $0.id, date: $0.items[0].date, kind: .group($0)) }
            let b = cards.map { Entry(id: "c:" + $0.uid, date: $0.date, kind: .card($0)) }
            return (a + b).sorted { $0.date < $1.date }
        }
    }

    /// 已经发生过的月份（含本月），从近到远。一次遍历算完，不在 body 里反复重算。
    static func historyBlocks(_ reps: [Repayment], cards: [CardPayment] = [], now: Date = Date()) -> [MonthBlock] {
        let cal = Calendar.current
        let thisMonth = Stats.monthStart(now)
        let nextMonth = cal.date(byAdding: .month, value: 1, to: thisMonth) ?? thisMonth
        var order: [Date] = []
        var byMonth: [Date: [Repayment]] = [:]
        for r in reps where r.date < nextMonth {
            let m = Stats.monthStart(r.date)
            if byMonth[m] == nil { order.append(m); byMonth[m] = [] }
            byMonth[m]!.append(r)
        }
        // 信用卡还款按还款那天归到月份
        var cardsByMonth: [Date: [CardPayment]] = [:]
        for p in cards where p.date < nextMonth {
            let m = Stats.monthStart(p.date)
            if byMonth[m] == nil { order.append(m); byMonth[m] = [] }
            cardsByMonth[m, default: []].append(p)
        }
        return order.sorted(by: >).map { m in
            let items = byMonth[m]!
            let monthCards = cardsByMonth[m] ?? []
            var gOrder: [String] = []
            var gMap: [String: [Repayment]] = [:]
            for r in items.sorted(by: { $0.date < $1.date }) {
                let c = cal.dateComponents([.year, .month, .day], from: r.date)
                let key = String(format: "%04d-%02d-%02d|%@", c.year ?? 0, c.month ?? 0, c.day ?? 0, r.loan?.uid ?? "-")
                if gMap[key] == nil { gOrder.append(key); gMap[key] = [] }
                gMap[key]!.append(r)
            }
            let groups = gOrder.map { k -> Group in
                let list = gMap[k]!
                return Group(id: k, items: list, total: list.reduce(0) { $0 + $1.amountCNY })
            }
            return MonthBlock(month: m, groups: groups, cards: monthCards,
                              total: items.reduce(0) { $0 + $1.amountCNY } + monthCards.reduce(0) { $0 + $1.amountCNY },
                              count: items.count + monthCards.count)
        }
    }

    /// 有记录的年份，从新到旧（今年一定有，这样刚用也能选）
    static func years(_ blocks: [MonthBlock], now: Date = Date()) -> [Int] {
        let cal = Calendar.current
        var set = Set(blocks.map { cal.component(.year, from: $0.month) })
        set.insert(cal.component(.year, from: now))
        return set.sorted(by: >)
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

/// 长列表用：List 是懒加载的（Form 在 Mac 上一次性建所有行，几百行会卡住）
private struct LazyCardList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        List { Group { content }.listRowBackground(Color.appCard) }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
        #else
        List { Group { content }.listRowBackground(Color.appCard) }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
        #endif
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
                Text(L("未还本金 %@ ＋ 剩余利息（估）%@", Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.interestLeftEstimate ?? loan.drawsInterestTotal)))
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
            summarySection
            if loan.repayMethod != .none { loanInfoSection }
            duePlanSection
            if loan.hasDraws { drawsSection }
            repaymentSection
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
        #if DEBUG
        .onAppear {
            // 仅调试版：-demoDrawAmount 15000 直接打开这一笔明细的编辑界面（截图检查用）
            let want = UserDefaults.standard.double(forKey: "demoDrawAmount")
            if want > 0 {
                let rows = loan.drawOwedRows
                editingDraw = rows.first { abs($0.draw.amountCNY - want) < 1 }?.draw
            }
        }
        #endif
    }

    /// 还款计划（银行给的逐期计划）
    @ViewBuilder
    private var duePlanSection: some View {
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
    }

    /// 还款记录
    @ViewBuilder
    private var repaymentSection: some View {
        let reps = (loan.repayments ?? []).sorted { $0.date > $1.date }
        Section {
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

    /// 顶部概览：累计借款 / 已还 / 还剩，以及平台数字的出处
    @ViewBuilder
    private var summarySection: some View {
        Section {
            LabeledContent(loan.hasDraws ? "累计借款" : "借款总额", value: Fmt.cny(loan.borrowedCNY))
            LabeledContent("已还", value: Fmt.cny(loan.paidCNY))
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent("还剩", value: Fmt.cny(loan.remainingCNY))
                if loan.usesDrawLedger, loan.drawsOwedKnown {
                    Text(L("= 未还本金 %@ ＋ 剩余需支付利息（估）%@", Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.interestLeftEstimate ?? loan.drawsInterestTotal)))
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
                balanceNote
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
    }

    /// 平台截图给的数字是怎么用的（余额含利息 / 只是本金）
    @ViewBuilder
    private var balanceNote: some View {
        let after = loan.paidAfterBalance
        let isLoan = loan.repayMethod != .none
        let principal = max(0, loan.balancePrincipal - after)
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
            // 「剩余应还」按「借款明细」每笔的还欠加起来（未还本金 + 剩余需支付利息估算），改一笔这里就变
            HStack(alignment: .top) {
                StatCell(title: "剩余应还", value: Fmt.cny(loan.remainingCNY),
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
                Text(L("在还 %lld 笔：未还本金 %@ ＋ 剩余利息（估）%@ ＝ 还欠 %@（和上面「剩余应还」是同一个数）",
                       active.count, Fmt.cny(loan.drawsPrincipalTotal), Fmt.cny(loan.interestLeftEstimate ?? loan.drawsInterestTotal), Fmt.cny(loan.remainingCNY)))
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
                if let left = d.periodsLeftNow, left >= 0 { Text(L("还剩 %lld 期", left)) }
                if !d.method.isEmpty { Text(RepayMethod.display(d.method)) }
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
                    if !draw.method.isEmpty { LabeledContent("分期方式", value: RepayMethod.display(draw.method)) }
                }
                if !draw.isPaidOff {
                    Section {
                        if let total = termTotal {
                            LabeledContent("总期数", value: L("%lld 期", total))
                            LabeledContent("已还期数", value: L("%lld 期", max(0, draw.paidPeriods)))
                            LabeledContent("剩余期数", value: L("%lld 期", max(0, total - max(0, draw.paidPeriods))))
                        } else if let left = draw.periodsLeftNow, left >= 0 {
                            LabeledContent("剩余期数", value: L("%lld 期", left))
                        }
                        if draw.annualRate > 0 { LabeledContent("年利率", value: String(format: "%.2f%%", draw.annualRate)) }
                        if let per = perPeriod { LabeledContent("每期大约还", value: Fmt.cny(per)) }
                    } footer: {
                        if draw.termMonths > 0 && draw.paidPeriods == 0 {
                            Text("总期数是从截图里认出来的；如果没认到，就只显示剩余期数。")
                        }
                    }
                    // 剩余应还 = 「借款明细」里这一笔的「还欠」= 未还本金 + 剩余需支付利息（估算）
                    Section {
                        if let owed = draw.owedTotal {
                            VStack(alignment: .leading, spacing: 2) {
                                LabeledContent("剩余应还", value: Fmt.cny(owed))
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
                        Text("三个数是一体的：改「还欠」会自动把差值算到未还本金上；改未还本金或利息，「还欠」跟着变。不用在这里算：没手动改过的数字，保存时按上面的金额、还款方式和利率重新算一遍，改完借款页的还剩、剩余本金、估算利息和每月计划都会一起跟着变。")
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
                    method = RepayMethod.display(d.method)
                    interestOnly = d.isInterestOnly
                    rate = max(0, d.annualRate)
                    left = max(0, d.periodsLeftNow ?? d.periodsLeft)
                    nextDate = d.nextDueDate > Date.distantPast ? d.nextDueDate : Date()
                    // 显示和列表上一致的数字
                    let row = loan.drawOwed(d)
                    var p = row?.principal ?? d.principalLeft ?? max(0, d.amountCNY)
                    var i = row?.interest ?? d.interestLeft ?? 0
                    if p < 0 { p = d.principalLeft ?? max(0, d.amountCNY) }
                    if i < 0 { i = 0 }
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
        var input = DrawEditWriter.Input(
            date: date, amount: amount, paidOff: paidOff,
            interestOnly: interestOnly, method: method, rate: rate, left: left, nextDate: nextDate,
            principalField: principalField, interestField: interestField,
            principalEdited: principalEdited, interestEdited: interestEdited)
        input.owedField = owedField
        DrawEditWriter.commit(input, into: draw, loan: loan, context: context)
    }
}

/// 把「编辑借款明细」界面上的输入写进模型
///
/// 关键规则（以前这里有个坑）：没手工改过的「未还本金 / 剩余利息」一律清成 -1，
/// 让程序按最新的金额、还款方式、利率、期数重新算；否则旧值（导入时写死的）会一直留着，
/// 用户改成先息后本、改了金额，界面上还是旧数字。
enum DrawEditWriter {
    struct Input {
        var date: Date
        var amount: Double
        var paidOff: Bool
        var interestOnly: Bool
        var method: String
        var rate: Double
        var left: Int
        var nextDate: Date
        var principalField: Double
        var interestField: Double
        var principalEdited: Bool
        var interestEdited: Bool
        var owedField: Double = 0
    }

    @discardableResult
    @MainActor
    static func commit(_ inp: Input, into existing: LoanDraw?, loan: Loan, context: ModelContext) -> LoanDraw {
        let d: LoanDraw
        if let x = existing { d = x }
        else { d = LoanDraw(date: inp.date, amountCNY: inp.amount, loan: loan); context.insert(d) }
        // 提交前这笔借款是不是已经有别的明细（有就说明是「多笔用款」的账，别再改整笔的方式）
        let hadOtherDraws = (loan.draws ?? []).contains { $0 !== d }

        d.date = inp.date
        d.amountCNY = inp.amount
        d.updatedAt = Date()   // 期数等数字是「今天」的快照，之后按还款日自动递减
        d.status = inp.paidOff ? 1 : 0
        // 存规范写法（不随界面语言变）；能认出来的旧值顺手规整一下
        d.method = inp.interestOnly ? RepayMethod.interestOnly.canonical
                                   : (RepayMethod.from(inp.method)?.canonical ?? inp.method)
        d.annualRate = inp.interestOnly && inp.rate > 0 ? inp.rate : -1
        d.periodsLeft = inp.interestOnly ? (inp.left > 0 ? inp.left : -1) : d.periodsLeft
        d.nextDueDate = inp.interestOnly ? inp.nextDate : d.nextDueDate

        if inp.paidOff {
            d.owedCNY = 0; d.principalLeftCNY = 0; d.interestLeftCNY = 0
        } else {
            // 手工改过就写死；没改过就清成 -1，按最新的金额 / 方式 / 利率 / 期数自动重算
            d.principalLeftCNY = inp.principalEdited ? max(0, inp.principalField).rounded(to: 2) : -1
            d.interestLeftCNY = inp.interestEdited ? max(0, inp.interestField).rounded(to: 2) : -1
            // 利息算不出来时保留平台原来的「还欠」，别越改越少
            if let owed = d.owedTotal, d.interestLeft != nil { d.owedCNY = owed }
        }

        // 有别的明细（多笔用款、各自还款方式不同）就不要改整笔借款的还款方式，
        // 否则「按明细算」会失效，明细改了总数也不动
        if inp.interestOnly, loan.method == RepayMethod.none.rawValue, !hadOtherDraws {
            loan.method = RepayMethod.interestOnly.rawValue
        }
        loan.principalCNY = (loan.draws ?? []).reduce(0) { $0 + $1.amountCNY }
            + ((loan.draws ?? []).contains(where: { $0 === d }) ? 0 : inp.amount)
        return d
    }
}

/// 接下来几个月每月要还多少（所有借款加起来），方便提前换日元
struct UpcomingMonthsSection: View {
    let loans: [Loan]
    var cards: [CreditCard] = []

    var body: some View {
        let months = Self.plan(loans, cards: cards)
        if !months.isEmpty {
            Section {
                ForEach(months, id: \.month) { m in
                    DisclosureGroup {
                        ForEach(Array(m.items.enumerated()), id: \.offset) { _, it in
                            HStack(spacing: 6) {
                                if it.isCard { Image(systemName: "creditcard").font(.caption).foregroundStyle(.secondary) }
                                Text(it.name)
                                Text(Fmt.day(it.date)).foregroundStyle(.secondary)
                                if it.paidOff { Tag(text: "已还清", color: .secondary) }
                                else if it.paid { Tag(text: "已还", color: .green) }
                                else if it.unconfirmed { Tag(text: "待确认", color: .orange) }
                                if it.estimated { Tag(text: "估算", color: .orange) }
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
                Text("不管借款、信用卡还是固定每月要还的钱，全都算进来，是这个月应还的总额：已经还了的（标「已还」）和还没还的都算。还款日已过、但 App 里还没有还款记录的标「待确认」，也算在合计里。没有逐期计划的按「每月要还」和还款日估算，标「估算」。每月固定支出（会钱等）每个月都算；信用卡已经还了的也算在合计里。")
            }
        }
    }

    struct Item { var name: String; var date: Date; var amount: Double; var paidOff: Bool = false; var isCard: Bool = false; var skipTotal: Bool = false; var estimated: Bool = false; var paid: Bool = false; var loanKey: String = ""; var unconfirmed: Bool = false }
    struct Month { var month: Date; var items: [Item]; var total: Double }

    static func plan(_ loans: [Loan], cards: [CreditCard] = [], months count: Int = 6, now: Date = Date()) -> [Month] {
        let cal = Calendar.current
        let start = Stats.monthStart(now)
        guard let end = cal.date(byAdding: .month, value: count, to: start) else { return [] }
        let today = cal.startOfDay(for: now)
        var items: [Item] = []
        for l in loans {
            // 这个月 1 号以后的还款计划：本月已经过了还款日的那几期也要算（这个月应还的总额 = 已还 + 未还）
            let dues = (l.dues ?? []).filter { $0.date >= start && $0.date < end }
            // 平台自动扣款可能晚一两天：还款日前后 3 天内有这笔借款的还款记录，就算这期已经还了
            let recent = (l.repayments ?? []).filter { $0.date >= cal.date(byAdding: .day, value: -3, to: start)! && $0.date <= now }
            for d in dues {
                let paid = recent.contains { abs($0.date.timeIntervalSince(d.date)) <= 3 * 86400 }
                items.append(Item(name: l.name, date: d.date, amount: d.amountCNY, paidOff: l.isClosed,
                                  paid: paid, loanKey: l.uid, unconfirmed: !paid && d.date < today))
            }
            // 计划里没有、但确实还了钱的（已经还清的闪电贷、平台没给计划的月份）：用真实还款记录
            let dueMonths = Set(dues.map { Stats.monthStart($0.date) })
            let reps = (l.repayments ?? []).filter { $0.date >= start && $0.date <= now && $0.date < end }
                .filter { r in !dues.contains { abs($0.date.timeIntervalSince(r.date)) <= 3 * 86400 } }
            let repMonths = Set(reps.map { Stats.monthStart($0.date) })
            for r in reps where !dueMonths.contains(Stats.monthStart(r.date)) {
                items.append(Item(name: l.name, date: r.date, amount: r.amountCNY, paidOff: l.isClosed,
                                  paid: true, loanKey: l.uid))
            }
            // 兜底（不管哪种借款都走这里）：还没还清、这个月既没有计划也没有还款记录的，
            // 按「每月还款日 + 每月要还（估算）」补一笔，标「估算」。
            // 中银E贷这种只有「每月大约还 / 每月 25 号」、没有逐期计划的，或者计划没导全的，都能自动出现在每月要还里。
            guard !l.isClosed, l.dueDay > 0 else { continue }
            // 每月固定支出（会钱等）：交费期内每个月都要交，没记的按每月金额补上
            if l.isFixed {
                guard l.monthlyCNY > 0 else { continue }
                for offset in 0..<count {
                    guard let mStart = cal.date(byAdding: .month, value: offset, to: start) else { break }
                    if repMonths.contains(mStart) || !l.fixedActive(inMonth: mStart) { continue }
                    guard let day = dueDayDate(monthStart: mStart, day: l.dueDay) else { continue }
                    let overdue = offset == 0 && day < today
                    items.append(Item(name: l.name, date: day, amount: l.monthlyCNY, estimated: !overdue,
                                      loanKey: l.uid, unconfirmed: overdue))
                }
                continue
            }
            let monthly = l.monthlyEstimateCNY
            guard monthly > 0 else { continue }
            // 计划已经排到还清（未来计划合计 ≥ 还剩）就不用再估了，免得重复
            let planSum = (l.dues ?? []).filter { $0.date >= cal.startOfDay(for: now) }.reduce(0) { $0 + $1.amountCNY }
            guard planSum < l.remainingCNY * 0.98 else { continue }
            let cap = l.remainingMonths > 0 ? l.remainingMonths : count    // 还剩几期就用几期
            for offset in 0..<count where offset < cap {
                guard let mStart = cal.date(byAdding: .month, value: offset, to: start) else { break }
                if dueMonths.contains(mStart) || repMonths.contains(mStart) { continue }
                guard let day = dueDayDate(monthStart: mStart, day: l.dueDay) else { continue }
                // 本月还款日已经过了又没有还款记录：数据不全，不瞎猜
                if offset == 0, day < cal.startOfDay(for: now) { continue }
                items.append(Item(name: l.name, date: day, amount: monthly, estimated: true))
            }
        }
        // 信用卡：一张卡一个月最多一笔（本期账单），按到期日放进对应的月份。已经还了的标「已还」，也算进合计（这个月应还的总额）
        for c in cards where c.amountCNY > 0 {
            let day = cal.startOfDay(for: c.dueDate)
            guard day >= start, day < end else { continue }
            items.append(Item(name: L("信用卡 %@", c.title), date: c.dueDate, amount: c.amountCNY,
                              isCard: true, paid: c.isPaid))
        }
        let grouped = Dictionary(grouping: items) { Stats.monthStart($0.date) }
        return grouped.keys.sorted().map { m in
            let its = grouped[m]!.sorted { $0.date < $1.date }
            return Month(month: m, items: its, total: its.filter { !$0.skipTotal }.reduce(0) { $0 + $1.amount })
        }
    }

    /// 某个月的「几号」：31 号在小月里按月末算
    static func dueDayDate(monthStart: Date, day: Int) -> Date? {
        let cal = Calendar.current
        guard var c = Optional(cal.dateComponents([.year, .month], from: monthStart)) else { return nil }
        let range = cal.range(of: .day, in: .month, for: monthStart) ?? 1..<29
        c.day = min(day, range.count)
        return cal.date(from: c)
    }

    /// 「某笔借款的某一天」当键用，判断这天是不是已经还过了
    static func dayKey(_ date: Date, _ uid: String) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%@|%04d-%02d-%02d", uid, c.year ?? 0, c.month ?? 0, c.day ?? 0)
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
