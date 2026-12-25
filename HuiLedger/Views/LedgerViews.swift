import SwiftUI
import SwiftData

struct LedgerRow: View {
    let e: LedgerEntry
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.memo.isEmpty ? Fmt.category(e.category) : e.memo).lineLimit(1)
                Text(verbatim: "\(Fmt.category(e.category)) · \(Fmt.category(e.account)) · \(e.date.formatted(date: .omitted, time: .shortened))")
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
    /// 金额框里的算式（计算器输入，例如「200+200」，按 = 变成「400」）
    @State private var expr = ""
    @State private var justEvaluated = false
    @State private var keypadShown = false
    @FocusState private var textFocused: Bool   // 备注、账户在输入时，计算器收起
    @State private var currency = "JPY"
    @State private var category = "其他支出"
    @State private var account = "现金"
    @State private var memo = ""
    @State private var date = Date()
    @State private var confirmDelete = false
    @State private var monthly = false          // 每月固定：今年每个月同一天各记一笔
    @State private var fromMonth = 1            // 从几月开始
    @State private var applyToLater = true      // 修改固定开销时，之后月份一起改
    @FocusState private var amountFocused: Bool
    /// 金额 = 算式的结果（没按 = 也按结果算）
    private var amount: Double? { CalcExpr.evaluate(expr) }
    #if os(macOS)
    private let showKeypad = true          // Mac 上计算器一直显示，也能直接用键盘打
    #else
    private var showKeypad: Bool { keypadShown }
    #endif

    private var cal: Calendar { Calendar.current }
    /// 固定开销会生成的日期：选中日期所在年份，fromMonth～12 月，每月同一天（小月取月末）
    private var monthlyDates: [Date] { Self.monthlyDates(from: date, fromMonth: fromMonth) }

    static func monthlyDates(from date: Date, fromMonth: Int) -> [Date] {
        let cal = Calendar.current
        let year = cal.component(.year, from: date)
        let day = cal.component(.day, from: date)
        let time = cal.dateComponents([.hour, .minute], from: date)
        return (fromMonth...12).compactMap { m in
            guard let first = cal.date(from: DateComponents(year: year, month: m, day: 1)),
                  let days = cal.range(of: .day, in: .month, for: first)?.count else { return nil }
            return cal.date(from: DateComponents(year: year, month: m, day: min(day, days), hour: time.hour, minute: time.minute))
        }
    }
    private var isSeries: Bool { !(entry?.seriesID.isEmpty ?? true) }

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
                        amountDisplay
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
                                Text(Fmt.category(c))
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
                        .focused($textFocused)
                    TextField("账户", text: $account)
                        .focused($textFocused)
                    DatePicker("时间", selection: $date)
                }

                if entry == nil {
                    Section {
                        Toggle("每月固定", isOn: $monthly.animation())
                        if monthly {
                            Picker("从几月开始", selection: $fromMonth) {
                                ForEach(1...12, id: \.self) { m in
                                    Text(Fmt.monthOnly(cal.date(from: DateComponents(year: 2000, month: m, day: 1))!)).tag(m)
                                }
                            }
                        }
                    } footer: {
                        if monthly {
                            let ds = monthlyDates
                            Text(L("会在 %@ 到 %@ 的每个月 %lld 日各记一笔，共 %lld 笔。", Fmt.month(ds.first ?? date), Fmt.month(ds.last ?? date),
                                   cal.component(.day, from: date), ds.count))
                        } else {
                            Text("房租、话费这类每月都有的开销，打开后会给今年每个月都记上一笔。")
                        }
                    }
                } else if isSeries {
                    Section {
                        Toggle("之后月份的这项也一起改", isOn: $applyToLater)
                    } footer: {
                        Text("这是一笔每月固定开销。打开后，金额、分类、备注、账户的修改会同步到之后月份的同一项。")
                    }
                }

                if entry != nil {
                    Section {
                        Button("删除这笔记录", role: .destructive) { confirmDelete = true }
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showKeypad {
                    #if os(macOS)
                    CalcKeypad(onKey: press)
                    #else
                    CalcKeypad(onKey: press, onClose: closeKeypad)
                        .transition(.move(edge: .bottom))
                    #endif
                }
            }
            .sheetForm(minHeight: macSheetHeight)
            .navigationTitle(entry == nil ? "记一笔" : "编辑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }.disabled((amount ?? 0) <= 0)
                }
            }
            .confirmationDialog(isSeries ? "这是每月固定开销，要删除哪些？" : "确定删除这笔记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(isSeries ? "只删这一笔" : "删除", role: .destructive) {
                    if let e = entry { context.delete(e) }
                    dismiss()
                }
                if isSeries {
                    Button("删除这一笔和之后的月份", role: .destructive) {
                        if let e = entry { for x in laterInSeries(e) { context.delete(x) }; context.delete(e) }
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("删除后无法恢复") }
            .onAppear {
                if let e = entry {
                    kind = e.kind; expr = CalcExpr.format(e.amount); justEvaluated = true; currency = e.currency; category = e.category
                    account = e.account; memo = e.memo; date = e.date
                } else {
                    currency = lastCurrency
                    #if os(macOS)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { amountFocused = true }
                    #else
                    keypadShown = true
                    #endif
                }
            }
            .onChange(of: textFocused) { _, f in
                if f { closeKeypad() }
            }
            .onChange(of: kind) { _, k in
                if entry == nil || !categories.contains(category) { category = k == 0 ? "其他支出" : "工资" }
            }
        }
    }

    #if os(macOS)
    private let macSheetHeight: CGFloat = 800
    #else
    private let macSheetHeight: CGFloat = 560
    #endif

    /// 金额框：显示算式，点一下弹出计算器（不用系统键盘）
    private var amountDisplay: some View {
        let shown = CalcExpr.display(expr)
        return Text(verbatim: shown.isEmpty ? "0" : shown)
            .font(.system(size: 34, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(shown.isEmpty ? Color.secondary.opacity(0.6) : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .onTapGesture { openKeypad() }
            #if os(macOS)
            .focusable()
            .focused($amountFocused)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { kp in
                guard let k = CalcExpr.key(for: kp) else { return .ignored }
                press(k)
                return .handled
            }
            #endif
            .accessibilityLabel(Text("金额"))
            .accessibilityValue(Text(verbatim: shown))
    }

    private func openKeypad() {
        #if os(macOS)
        amountFocused = true
        #else
        textFocused = false
        withAnimation(.easeOut(duration: 0.2)) { keypadShown = true }
        #endif
    }

    /// 收起计算器：没按 = 的算式也直接变成结果
    private func closeKeypad() {
        commitExpr()
        #if os(iOS)
        withAnimation(.easeOut(duration: 0.2)) { keypadShown = false }
        #endif
    }

    private func commitExpr() {
        if CalcExpr.hasOperation(expr), let v = amount {
            expr = CalcExpr.format(v)
            justEvaluated = true
        }
    }

    private func press(_ k: CalcExpr.Key) {
        #if os(macOS)
        amountFocused = true
        #endif
        if k == .equals {
            commitExpr()
            return
        }
        expr = CalcExpr.apply(k, to: expr, justEvaluated: justEvaluated)
        justEvaluated = false
    }

    private func save() {
        guard let amount, amount > 0 else { return }
        lastCurrency = currency
        if let e = entry {
            if isSeries && applyToLater {
                for x in laterInSeries(e) {
                    x.kind = kind; x.amount = amount; x.currency = currency; x.category = category
                    x.account = account; x.memo = memo
                }
            }
            e.kind = kind; e.amount = amount; e.currency = currency; e.category = category
            e.account = account; e.memo = memo; e.date = date
        } else if monthly {
            let series = UUID().uuidString
            for d in monthlyDates {
                let x = LedgerEntry(date: d, amount: amount, currency: currency, kind: kind,
                                    category: category, account: account, memo: memo)
                x.seriesID = series
                context.insert(x)
            }
        } else {
            context.insert(LedgerEntry(date: date, amount: amount, currency: currency, kind: kind,
                                       category: category, account: account, memo: memo))
        }
    }

    /// 同一项固定开销里、日期在这笔之后的记录
    private func laterInSeries(_ e: LedgerEntry) -> [LedgerEntry] {
        let sid = e.seriesID, d = e.date
        guard !sid.isEmpty else { return [] }
        return (try? context.fetch(FetchDescriptor<LedgerEntry>(predicate: #Predicate { $0.seriesID == sid && $0.date > d }))) ?? []
    }
}
