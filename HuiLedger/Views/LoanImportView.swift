import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers

/// 借款 App 截图 → 本机识别 → 逐条确认 → 保存到某个借款平台
struct LoanImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Loan.createdAt) private var loans: [Loan]
    var preset: Loan? = nil

    @State private var loanUID = ""          // 空 = 新建
    @State private var newName = ""
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var working = false
    @State private var message: String?
    @State private var progress = (done: 0, total: 0)

    @State private var results: [LoanScreenResult] = []
    @State private var merged = LoanScreenResult()
    @State private var bankResults: [LoanBankResult] = []
    @State private var bank: LoanBankResult?
    @State private var cbePages: [LoanCbeResult] = []      // 中银E贷：每张截图一条
    @State private var cbe: LoanCbeResult?                 // 合并后的结果
    @State private var importPaid = true
    @State private var showPaidDetail = false
    @State private var draws: [DrawRow] = []
    @State private var repays: [RepRow] = []
    @State private var dues: [DueRow] = []
    @State private var groupYear: [Int: Int] = [:]     // 推不出年份的截图：用户选的年份

    struct DrawRow: Identifiable {
        let id: String           // 识别内容生成的固定标识（同一截图再导入不会重复）
        var p: ParsedDraw
        var date: Date
        var include = true
        var exists = false
        var group: Int { p.group }
    }
    struct RepRow: Identifiable {
        let id: String
        var amount: Double
        var date: Date
        var principal: Double = -1       // 其中本金，-1 = 不知道
        var interest: Double = -1        // 其中利息
        var guessed: Bool
        var group = -1
        var include = true
        var exists = false       // 已经导入过
        var similar = false      // 手动记过同一天同金额的
    }
    struct DueRow: Identifiable {
        let id: String
        var amount: Double
        var date: Date
        var principal: Double = -1       // 其中本金，-1 = 不知道
        var interest: Double = -1        // 其中利息
        var include = true
    }

    private var loan: Loan? { loans.first { $0.uid == loanUID && !loanUID.isEmpty } }
    private var canSave: Bool {
        (loan != nil || !newName.trimmingCharacters(in: .whitespaces).isEmpty)
            && (!merged.isEmpty || bank != nil || cbe != nil)
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    Picker("保存到", selection: $loanUID) {
                        Text("新建一个借款平台").tag("")
                        ForEach(loans) { l in Text(l.name).tag(l.uid) }
                    }
                    if loan == nil {
                        TextField("平台名称", text: $newName, prompt: Text("例如：微粒贷、借呗"))
                    }
                } footer: {
                    Text("截图上通常没有平台名字，所以要选一下这些记录属于哪一个。")
                }

                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选择截图（可一次选很多张）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { pasteImages() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                    Button { showFileImporter = true } label: { Label("从文件选择", systemImage: "folder") }
                } footer: {
                    Text("支持：借款记录、还款记录、提前还清 / 提前还款（每笔还欠多少）、查账还款、还款计划，以及房贷这类贷款的概要页 + 剩余/历史还款记录；借呗的「借款记录 / 还款记录」列表、「借款详情」、「还款计划」也认；中银 E 贷的「用款记录 / 用款明细 / 还款记录 / 还款计划」也认。列表很长就分几屏截，重叠的部分会自动合并；同一张截图以后再导入也不会重复。识别在本机完成，截图不会上传。")
                }

                if let bank, bank.hasSummary {
                    Section {
                        Text("这是房贷这类按固定方式还的贷款：只要概要页那一张，剩下的期数我按「还款方式 + 利率 + 剩余期数」自己算，再和银行的计划核对。以后利率变了，重新截一张概要页导入就行，会按新利率重算。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if working { HStack { ProgressView(); Text("识别中 \(progress.done)/\(progress.total)…") } }
                if let message { Text(message).foregroundStyle(.secondary) }

                if let bank { bankSection(bank) }
                if let cbe { cbeSection(cbe) }
                yearGroupSection
                if !merged.isEmpty { summarySection }
                if !draws.isEmpty {
                    Section("借款明细（\(draws.count) 笔）") {
                        ForEach($draws) { $r in drawRow($r) }
                    }
                }
                if !repays.isEmpty {
                    Section {
                        ForEach($repays) { $r in repRow($r) }
                    } header: {
                        Text("还款记录（\(repays.count) 笔）")
                    } footer: {
                        if repays.contains(where: \.guessed) {
                            Text("标「年份?」的：截图里没拍到年份标题，是推测的，请核对日期。")
                        }
                    }
                }
                if !dues.isEmpty {
                    Section {
                        ForEach($dues) { $r in
                            Toggle(isOn: $r.include) {
                                HStack {
                                    Text(Fmt.fullDay(r.date))
                                    if r.principal > 0 {
                                        Text(L("含本金 %@", Fmt.cny(r.principal))).font(.caption).foregroundStyle(.secondary)
                                    } else if r.interest > 0 {
                                        Text(L("利息 %@", Fmt.cny(r.interest))).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Fmt.cny(r.amount)).monospacedDigit()
                                }
                            }
                        }
                    } header: {
                        Text("还款计划（\(dues.count) 期）")
                    } footer: {
                        Text("先息后本的计划：前面每期只付利息，最后一期连本带利。这些是平台给的计划，保存后到期就会出现在「下个月要还」里。")
                    }
                }
            }
            .navigationTitle("导入借款截图")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(!canSave)
                }
            }
            .onAppear {
                if let p = preset { loanUID = p.uid }
                #if DEBUG
                // 仅调试版：-autoImport <截图目录> 打开这一页后自动识别里面的图片（截图检查用）
                if let dir = UserDefaults.standard.string(forKey: "autoImport") {
                    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
                    let datas = files.compactMap { FileManager.default.contents(atPath: dir + "/" + $0) }
                    Task { await process(datas) }
                }
                #endif
            }
            .onChange(of: loanUID) { _, _ in refreshFlags() }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    var datas: [Data] = []
                    for it in items { if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) } }
                    pickerItems = []
                    await process(datas)
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                let datas = urls.compactMap { url -> Data? in
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }
                Task { await process(datas) }
            }
            .sheetForm(minHeight: 640)
        }
    }

    // MARK: - 识别结果

    // MARK: - 中银 E 贷

    /// 中国银行「中银 E 贷」：一个平台下好几笔用款，每笔各自分期
    @ViewBuilder private func cbeSection(_ c: LoanCbeResult) -> some View {
        Section {
            if !c.pages.isEmpty { LabeledContent("认出的页面", value: c.pages.joined(separator: L("、"))) }
            if let n = c.declaredCount {
                LabeledContent("待还款", value: L("%lld 笔", n))
            }
            if !c.draws.isEmpty {
                LabeledContent("借入", value: Fmt.cny(c.draws.reduce(0) { $0 + $1.amount }))
                LabeledContent("未还本金", value: Fmt.cny(c.draws.reduce(0) { $0 + $1.principalLeft }))
                let lefts = c.draws.compactMap { $0.interestLeft }
                if !lefts.isEmpty {
                    LabeledContent("剩余利息（按计划）", value: Fmt.cny(lefts.reduce(0, +)))
                }
            }
            if !c.repays.isEmpty {
                LabeledContent("还款记录", value: L("%lld 笔，共 %@", c.repays.count, Fmt.cny(c.repays.reduce(0) { $0 + $1.amount })))
                let interest = c.repays.reduce(0) { $0 + max(0, $1.interest) }
                LabeledContent("累计已付利息", value: Fmt.cny(interest))
            }
        } header: {
            Text("中银 E 贷")
        } footer: {
            Text("每笔「用款」就是一笔借款：用款日、贷款金额、未还本金、年利率、期限和还款方式都取自「用款明细」页。剩余的利息按「还款计划」一期期加起来，和银行页面一分不差。")
        }

        // 每笔用款
        Section {
            ForEach(Array(c.draws.enumerated()), id: \.offset) { i, d in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("借 %@", Fmt.cny(d.amount))).font(.headline)
                        Tag(text: LocalizedStringKey(RepayMethod.init(rawValue: d.method)?.title ?? "-"), color: .blue)
                        Spacer()
                        Text(L("还欠本金 %@", Fmt.cny(d.principalLeft))).monospacedDigit().foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Text(Fmt.fullDay(d.drawDate))
                        if d.rate > 0 { Text(String(format: "年息 %.2f%%", d.rate)) }
                        if d.termMonths > 0 { Text(L("%lld 个月", d.termMonths)) }
                        if let n = d.periodsLeft { Text(L("还剩 %lld 期", n)) }
                        if let v = d.interestLeft { Text(L("剩余利息 %@", Fmt.cny(v))) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let rs = c.repaysByDraw[i], !rs.isEmpty {
                        Text(L("已还 %lld 期（%@）", rs.count, Fmt.cny(rs.reduce(0) { $0 + $1.amount })))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("用款明细（\(c.draws.count) 笔）")
        } footer: {
            if c.draws.contains(where: { $0.periodsLeft == nil }) {
                Text("有笔用款没认出「还款计划」，剩余利息会按利率估，数字可能差几块钱。把那一笔的「还款计划」页也截图导进来就准了。")
            }
        }
    }

    /// 中银E贷的结果转成通用的「借款明细 / 还款记录」行
    static func cbeRows(_ c: LoanCbeResult) -> ([DrawRow], [RepRow]) {
        var draws: [DrawRow] = []
        for (i, d) in c.draws.enumerated() {
            var p = ParsedDraw(date: d.drawDate, amount: d.amount)
            p.status = 0
            p.method = RepayMethod(rawValue: d.method)?.canonical ?? ""
            p.periodsLeft = d.periodsLeft
            p.termMonths = d.termMonths
            p.paidPeriods = d.paidPeriods
            p.annualRate = d.rate > 0 ? d.rate : nil
            p.principalLeft = d.principalLeft
            p.interestLeft = d.interestLeft
            // 「还欠」= 未还本金 + 剩余利息（银行「提前还清要还」就是这个数）
            if let i = d.interestLeft, i >= 0 { p.owed = (d.principalLeft + i).rounded(to: 2) }
            draws.append(DrawRow(id: "cbe:draw:\(LoanScreenParser.key(d.drawDate, d.amount))", p: p, date: d.drawDate))
        }
        var seen: [String: Int] = [:]
        let reps = c.repays.map { x -> RepRow in
            let k = LoanScreenParser.key(x.date, x.amount)
            let n = seen[k, default: 0]; seen[k] = n + 1
            return RepRow(id: "cbe:rep:\(k)#\(n)", amount: x.amount, date: x.date,
                          principal: x.principal, interest: x.interest, guessed: false)
        }
        return (draws, reps)
    }

    /// 房贷这类：概要 + 已还记录 + 自己算出来的剩余计划
    @ViewBuilder private func bankSection(_ b: LoanBankResult) -> some View {
        Section {
            if !b.pages.isEmpty { LabeledContent("认出的页面", value: b.pages.joined(separator: L("、"))) }
            if let v = b.loanAmount { LabeledContent("贷款金额", value: Fmt.cny(v)) }
            if b.closed { LabeledContent("状态") { Text("已结清").foregroundStyle(.green) } }
            if let t = b.termMonths, let n = b.paidCount ?? b.paidPeriods {
                LabeledContent("总期数", value: L("%lld 期（已还 %lld 期）", t, n))
            } else if let t = b.termMonths {
                LabeledContent("总期数", value: L("%lld 期", t))
            }
            if let m = b.remainingMonths, !b.closed { LabeledContent("剩余期数", value: L("%lld 期", m)) }
            if let p = b.paidTotal { LabeledContent("已还贷款（平台给的合计）", value: Fmt.cny(p)) }
            if let d = b.startDate { LabeledContent("借款日", value: Fmt.fullDay(d)) }
            if let d = b.endDate { LabeledContent("到期日", value: Fmt.fullDay(d)) }
            if let d = b.closingDate { LabeledContent("结清日", value: Fmt.fullDay(d)) }
            if !b.loanNumber.isEmpty { LabeledContent("贷款编号", value: b.loanNumber) }
            if let r = b.rate {
                LabeledContent("年利率", value: String(format: "%.2f%%", r) + (b.floating == true ? L("（浮动）") : ""))
            }
            if let d = b.rateResetDate { LabeledContent("下次利率调整", value: Fmt.fullDay(d)) }
            if let m = b.method { LabeledContent("还款方式", value: RepayMethod(rawValue: m)?.title ?? "") }
            if let v = b.payment { LabeledContent("本期应还", value: Fmt.cny(v)) }
            if let d = b.nextDate { LabeledContent("下次还款日", value: Fmt.fullDay(d)) }
            if let v = b.remainingPrincipal { LabeledContent("剩余本金", value: Fmt.cny(v)) }
        } header: {
            Text("贷款概要")
        } footer: {
            if let t = b.loanAmount, let p = b.remainingPrincipal {
                let paid = paidRows(b)
                let principal = paid.reduce(0) { $0 + ($1.principal ?? 0) }
                if !paid.isEmpty, abs(t - p - principal) > 1 {
                    Text(L("注意：贷款金额 − 剩余本金 = %@，但已还记录里的本金加总是 %@，可能还有还款记录没截全。", Fmt.cny(t - p), Fmt.cny(principal)))
                        .foregroundStyle(.orange)
                }
            }
        }

        let paid = paidRows(b)
        if !paid.isEmpty {
            Section {
                Toggle(isOn: $importPaid) {
                    Text(L("导入这 %lld 笔已还记录", paid.count))
                }
                DisclosureGroup(isExpanded: $showPaidDetail) {
                    ForEach(paid, id: \.date) { x in
                        HStack {
                            Text(Fmt.fullDay(x.date))
                            Spacer()
                            if let i = x.interest { Text(L("利息 %@", Fmt.cny(i))).font(.caption).foregroundStyle(.secondary) }
                            Text(Fmt.cny(x.amount ?? 0)).monospacedDigit()
                        }
                    }
                } label: {
                    Text(L("合计 %@（其中本金 %@、利息 %@）",
                           Fmt.cny(paid.reduce(0) { $0 + ($1.amount ?? 0) }),
                           Fmt.cny(paid.reduce(0) { $0 + ($1.principal ?? 0) }),
                           Fmt.cny(paid.reduce(0) { $0 + ($1.interest ?? 0) })))
                }
            } footer: {
                if let t = b.paidTotal, !paid.isEmpty {
                    let sum = paid.reduce(0) { $0 + ($1.amount ?? 0) }
                    if abs(t - sum) > 0.05 {
                        Text(L("平台显示已还 %@，但这 %lld 笔加起来是 %@，差了 %@，可能还有还款记录没截全。",
                               Fmt.cny(t), paid.count, Fmt.cny(sum), Fmt.cny(t - sum)))
                            .foregroundStyle(.orange)
                    } else {
                        Text("带上本金和利息，才知道一共付了多少利息。")
                    }
                } else {
                    Text("带上本金和利息，才知道一共付了多少利息。")
                }
            }
        }

        if b.hasSummary {
            let plan = planRows(b)
            if !plan.isEmpty {
                Section {
                    LabeledContent("剩余期数", value: L("%lld 期", plan.count))
                    LabeledContent("以后要还", value: Fmt.cny(plan.reduce(0) { $0 + $1.amount }))
                    LabeledContent("其中利息", value: Fmt.cny(plan.reduce(0) { $0 + $1.interest }))
                } header: {
                    Text("以后每期（按当前利率算）")
                } footer: {
                    Text("算法和银行一样：先算月供，再用「剩余本金 × 月利率」拆出每期利息。你已经截图的那几期如果和这里对不上，会以银行的为准。")
                }
            }
        }
    }

    private func paidRows(_ b: LoanBankResult) -> [BankInstallment] {
        b.paidInstallments.filter { $0.amount != nil }
    }

    /// 按概要里的数字算出以后的每期（和银行的贷款试算一个算法）
    private func planRows(_ b: LoanBankResult) -> [LoanSchedule.Item] {
        guard let p = b.remainingPrincipal, let months = b.remainingMonths, let first = b.nextDate else { return [] }
        return LoanSchedule.generate(principal: p, annualRate: b.rate ?? 0, months: months,
                                     method: b.method ?? RepayMethod.annuity.rawValue,
                                     firstDate: first, payment: b.payment)
    }

    private var summarySection: some View {
        Section {
            if !merged.pages.isEmpty {
                LabeledContent("认出的页面", value: merged.pages.joined(separator: L("、")))
            }
            if let t = merged.balanceTotal {
                LabeledContent("现在总共还欠（含利息）", value: Fmt.cny(t))
            }
            if let p = merged.balancePrincipal { LabeledContent("剩余本金", value: Fmt.cny(p)) }
            if let i = merged.interest { LabeledContent("当前利息", value: Fmt.cny(i)) }
            if let d = merged.dueDay { LabeledContent("每月还款日", value: L("%lld 号", d)) }
        } header: {
            Text("识别结果")
        } footer: {
            if merged.balanceTotal != nil || merged.balancePrincipal != nil {
                Text("「还欠多少」以平台显示的为准，保存后会记下今天的日期；以后再截一张更新就行。")
            }
        }
    }

    private func drawRow(_ r: Binding<DrawRow>) -> some View {
        let x = r.wrappedValue
        return Toggle(isOn: r.include) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(L("借 %@", Fmt.cny(x.p.amount))).font(.headline)
                    if let s = x.p.status {
                        Tag(text: s == 1 ? "已还清" : "还款中", color: s == 1 ? .gray : .orange)
                    }
                    if x.exists { Tag(text: "已存在，会更新", color: .blue) }
                    Spacer()
                    if let o = x.p.owed, x.p.status != 1 {
                        Text(L("还欠 %@", Fmt.cny(o))).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    if x.p.yearGuessed {
                        DatePicker("日期", selection: r.date, displayedComponents: .date).labelsHidden()
                        Tag(text: "年份?", color: .red)
                    } else {
                        Text(Fmt.fullDay(x.date))
                    }
                    if !x.p.method.isEmpty { Text(RepayMethod.display(x.p.method)) }
                    if let n = x.p.periodsLeft { Text(L("还剩 %lld 期", n)) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func repRow(_ r: Binding<RepRow>) -> some View {
        let x = r.wrappedValue
        return Toggle(isOn: r.include) {
            HStack {
                if x.guessed {
                    DatePicker("日期", selection: r.date, displayedComponents: .date).labelsHidden()
                    Tag(text: "年份?", color: .red)
                } else {
                    Text(Fmt.fullDay(x.date))
                }
                if x.exists { Tag(text: "已导入过", color: .orange) }
                else if x.similar { Tag(text: "可能重复", color: .orange) }
                Spacer()
                Text(Fmt.cny(x.amount)).monospacedDigit()
            }
        }
    }

    // MARK: - 处理

    private func pasteImages() {
        let datas = Clipboard.imageDatas()
        if datas.isEmpty { message = L("剪贴板里没有图片"); return }
        Task { await process(datas) }
    }

    private func process(_ datas: [Data]) async {
        working = true
        message = nil
        progress = (0, datas.count)
        var found = 0
        for d in datas {
            let r: LoanScreenResult = await Task.detached(priority: .userInitiated) {
                guard let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { return LoanScreenResult() }
                return LoanScreenParser.parse(lines: lines)
            }.value
            if !r.isEmpty { results.append(r); found += 1 }
            let b: LoanBankResult = await Task.detached(priority: .userInitiated) {
                guard let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { return LoanBankResult() }
                return LoanBankParser.parse(lines: lines)
            }.value
            if !b.isEmpty { bankResults.append(b); found += 1 }
            let c: LoanCbeResult? = await Task.detached(priority: .userInitiated) {
                guard let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { return nil }
                return LoanCbeParser.parse(lines: lines)
            }.value
            if let c, !c.isEmpty { cbePages.append(c); found += 1 }
            progress.done += 1
        }
        working = false
        if found < datas.count {
            message = found == 0 ? L("没有识别到借款或还款信息，请确认是借款 App 的记录截图")
                                 : L("有 %lld 张没认出内容，已跳过", datas.count - found)
        }
        rebuild()
    }

    /// 重新合并所有截图，保留用户已经改过的勾选和日期
    private func rebuild() {
        merged = LoanScreenParser.merge(results)
        bank = LoanBankParser.merge(bankResults)
        cbe = LoanCbeParser.merge(cbePages)
        var (nd, nr, nu) = Self.rows(from: merged)
        if let cbe {
            let (cd, cr) = Self.cbeRows(cbe)
            nd += cd
            nr += cr
        }
        let oldD = Dictionary(draws.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldR = Dictionary(repays.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldU = Dictionary(dues.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        draws = nd.map { r in var r = r; if let o = oldD[r.id] { r.include = o.include; r.date = o.date }; return r }
        repays = nr.map { r in var r = r; if let o = oldR[r.id] { r.include = o.include; r.date = o.date }; return r }
        dues = nu.map { r in var r = r; if let o = oldU[r.id] { r.include = o.include }; return r }
        for (g, y) in groupYear { applyYear(y, toGroup: g) }
        refreshFlags()
    }

    // MARK: - 推不出年份的截图：整张选一次年份

    private var yearGroups: [Int] {
        Array(Set(draws.map(\.group) + repays.map(\.group)).filter { $0 >= 0 }).sorted()
    }

    private static func setYear(_ d: Date, _ y: Int) -> Date {
        let cal = Calendar.current
        var c = cal.dateComponents([.month, .day, .hour], from: d)
        c.year = y
        return cal.date(from: c) ?? d
    }

    private func applyYear(_ y: Int, toGroup g: Int) {
        for i in draws.indices where draws[i].group == g { draws[i].date = Self.setYear(draws[i].date, y) }
        for i in repays.indices where repays[i].group == g { repays[i].date = Self.setYear(repays[i].date, y) }
    }

    @ViewBuilder private var yearGroupSection: some View {
        let groups = yearGroups
        if !groups.isEmpty {
            Section {
                ForEach(groups, id: \.self) { g in
                    let ds = draws.filter { $0.group == g }
                    let rs = repays.filter { $0.group == g }
                    let first = ds.map(\.date).first ?? rs.map(\.date).first ?? Date()
                    let nowYear = Calendar.current.component(.year, from: Date())
                    let sample = (ds.prefix(3).map { Fmt.monthDay($0.date) + " " + L("借 %@", Fmt.cny($0.p.amount)) }
                                  + rs.prefix(3).map { Fmt.monthDay($0.date) + " " + Fmt.cny($0.amount) })
                        .prefix(3).joined(separator: L("、"))
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(selection: Binding(
                            get: { groupYear[g] ?? Calendar.current.component(.year, from: first) },
                            set: { y in groupYear[g] = y; applyYear(y, toGroup: g); refreshFlags() })) {
                            ForEach((2010...nowYear).reversed(), id: \.self) { Text(verbatim: String($0)).tag($0) }
                        } label: {
                            Text(L("%lld 笔是哪一年？", ds.count + rs.count))
                        }
                        Text(sample + "…").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } header: {
                Text("这几屏没拍到年份，请选一下")
            } footer: {
                Text("这些截图里没有「2025 年」这样的年份标题，也和其他截图对不上。看一下金额和日期，选对年份再保存；整屏一起改。")
            }
        }
    }

    /// 识别结果 → 预览行。行的 id 由日期+金额+第几次出现生成，同一张截图再导入得到相同的 id
    static func rows(from merged: LoanScreenResult) -> ([DrawRow], [RepRow], [DueRow]) {
        var seen: [String: Int] = [:]
        let d = merged.draws.map { p -> DrawRow in
            let k = LoanScreenParser.key(p.date, p.amount)
            let n = seen[k, default: 0]; seen[k] = n + 1
            return DrawRow(id: "\(k)#\(n)", p: p, date: p.date)
        }
        seen = [:]
        let r = merged.repays.map { p -> RepRow in
            let k = LoanScreenParser.key(p.date, p.amount)
            let n = seen[k, default: 0]; seen[k] = n + 1
            return RepRow(id: "\(k)#\(n)", amount: p.amount, date: p.date, guessed: p.yearGuessed, group: p.group)
        }
        let u = merged.dues.map {
            DueRow(id: LoanScreenParser.key($0.date, 0), amount: $0.amount, date: $0.date,
                   principal: $0.principalPart, interest: $0.interestPart)
        }
        return (d, r, u)
    }

    /// 和所选平台里已有的记录比对
    private func refreshFlags() {
        let l = loan
        let drawUIDs = Set((l?.draws ?? []).map(\.uid))
        let repUIDs = Set((l?.repayments ?? []).map(\.uid))
        let cal = Calendar.current
        for i in draws.indices {
            draws[i].exists = l.map { drawUIDs.contains(Self.uid("draw", $0, draws[i].id)) } ?? false
        }
        for i in repays.indices {
            let r = repays[i]
            let exists = l.map { repUIDs.contains(Self.uid("rep", $0, r.id)) } ?? false
            let similar = !exists && (l?.repayments ?? []).contains {
                abs($0.amountCNY - r.amount) < 0.005 && cal.isDate($0.date, inSameDayAs: r.date)
            }
            if exists != repays[i].exists || similar != repays[i].similar {
                repays[i].exists = exists
                repays[i].similar = similar
                repays[i].include = !exists && !similar
            }
        }
    }

    static func uid(_ kind: String, _ loan: Loan, _ id: String) -> String { "\(kind):\(loan.uid):\(id)" }

    // MARK: - 保存

    private func save() {
        // 借款 App（微粒贷这类）和银行贷款（房贷这类）各自独立，两类截图同时选了也不打架
        if !merged.isEmpty {
            Self.commit(context: context, loan: loan, newName: newName, merged: merged, draws: draws, repays: repays, dues: dues)
        }
        if let bank, !bank.isEmpty {
            // 只有列表页（没截概要）时 plan 传空，按列表里的计划存
            Self.commitBank(context: context, loan: loan, newName: newName, bank: bank,
                            includePaid: importPaid, plan: bank.hasSummary ? planRows(bank) : [])
        }
        if let cbe, !cbe.isEmpty { Self.commitCbe(context: context, loan: loan, newName: newName, cbe: cbe) }
        dismiss()
    }

    /// 中银 E 贷：补上「每月几号还」「每月一共要还多少」，再和普通借款明细一起存好
    static func commitCbe(context: ModelContext, loan: Loan?, newName: String, cbe: LoanCbeResult) {
        let (d, r) = cbeRows(cbe)
        Self.commit(context: context, loan: loan, newName: newName, merged: LoanScreenResult(),
                    draws: d, repays: r, dues: [])
        // 找刚存好的那个平台，补上还款日和每月合计
        var found: Loan? = loan
        if found == nil {
            let all = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
            found = all.first { $0.name == newName.trimmingCharacters(in: .whitespaces) }
        }
        guard let target = found else { return }
        if let day = cbe.draws.compactMap({ $0.dueDate }).first.map({ Calendar.current.component(.day, from: $0) }) {
            target.dueDay = day
        }
        let monthly = cbe.draws.compactMap { $0.periodAmount }.reduce(0, +)
        if monthly > 0 { target.monthlyCNY = monthly.rounded(to: 2) }
        // 「未还本金」已经是今天的最新数字，别再拿以前的还款去扣一遍
        target.balanceDate = Date()
        try? context.save()
    }

    /// 房贷这类：概要 + 已还记录 + 自己算出来的剩余计划
    static func commitBank(context: ModelContext, loan: Loan?, newName: String, bank: LoanBankResult,
                           includePaid: Bool, plan: [LoanSchedule.Item]) {
        let cal = Calendar.current
        let target: Loan
        if let l = loan {
            target = l
        } else {
            target = Loan(name: newName.trimmingCharacters(in: .whitespaces), principalCNY: 0)
            context.insert(target)
        }
        if target.uid.isEmpty { target.uid = UUID().uuidString }

        if let v = bank.loanAmount { target.principalCNY = v }
        if let m = bank.method { target.method = m }
        if let r = bank.rate { target.annualRate = r }
        if let t = bank.termMonths { target.termMonths = t }
        if let n = bank.remainingMonths { target.remainingMonths = n }
        if let d = bank.rateResetDate { target.rateResetDate = d }
        if let d = bank.startDate { target.startDate = d }
        if let p = bank.payment { target.monthlyCNY = p }
        if let d = bank.nextDate { target.dueDay = cal.component(.day, from: d) }
        if let p = bank.remainingPrincipal {
            target.balancePrincipal = p
            target.balanceCNY = p          // 房贷"还欠"就是剩余本金，利息另外按计划算
            target.balanceDate = cal.date(byAdding: DateComponents(day: 1, second: -1), to: cal.startOfDay(for: Date())) ?? Date()
        }
        // 已经全部还清（招行「贷款结清明细」这类）：还剩 0，列在「已还清」里
        if bank.closed {
            target.isClosed = true
            target.balanceCNY = 0
            target.balancePrincipal = 0
            target.remainingMonths = 0
            target.balanceDate = cal.date(byAdding: DateComponents(day: 1, second: -1), to: cal.startOfDay(for: Date())) ?? Date()
            if target.monthlyCNY == 0, let p = bank.installments.last?.amount { target.monthlyCNY = p }
        } else {
            target.isClosed = false
        }

        // 贷款本身记成一条借款明细（借了多少）
        if let amount = bank.loanAmount, amount > 0 {
            let uid = Self.uid("draw", target, "bank")
            if let old = (target.draws ?? []).first(where: { $0.uid == uid }) {
                old.amountCNY = amount
                if let s = bank.startDate { old.date = s }
                if bank.closed { old.status = 1 }
            } else {
                let d = LoanDraw(date: bank.startDate ?? Date(), amountCNY: amount, loan: target)
                d.uid = uid
                d.status = bank.closed ? 1 : 0
                if let m = bank.method { d.method = RepayMethod(rawValue: m)?.canonical ?? "" }
                context.insert(d)
            }
        }

        // 已还的记录：带本金和利息，以后重复导入只更新数字
        if includePaid {
            var byUID = Dictionary((target.repayments ?? []).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for x in bank.paidInstallments {
                guard let amount = x.amount else { continue }
                // 之前按计划自动记的那一期，现在有银行的真实记录了：删掉自动的
                for old in target.repayments ?? [] where old.uid.hasPrefix(LoanAutoRecord.prefix)
                    && abs(old.amountCNY - amount) < 0.01 && abs(old.date.timeIntervalSince(x.date)) < 4 * 86400 {
                    context.delete(old)
                }
                let uid = Self.uid("rep", target, LoanScreenParser.key(x.date, amount) + "#0")
                let r: Repayment
                if let old = byUID[uid] {
                    r = old
                } else {
                    r = Repayment(date: x.date, amountCNY: amount, loan: target)
                    r.uid = uid
                    context.insert(r)
                    byUID[uid] = r
                }
                r.amountCNY = amount
                r.principalPart = x.principal ?? -1
                r.interestPart = x.interest ?? -1
            }
        }

        // 还款计划：算出来的（或截图里的）替换掉今天以后的旧计划
        let planItems: [LoanSchedule.Item]
        if plan.isEmpty {
            planItems = bank.installments.filter { !$0.paid && ($0.amount ?? 0) > 0 }
                .map { .init(date: $0.date, amount: $0.amount ?? 0, principal: $0.principal ?? -1, interest: $0.interest ?? -1) }
        } else {
            planItems = plan
        }
        let keep = Set(planItems.map { Self.uid("due", target, "auto:" + LoanScreenParser.key($0.date, $0.amount)) })
        // 上一次算出来的计划全删掉重建（利率变了金额就变，旧的要清干净，包括已经过去的那几期）
        var deleted = Set<String>()
        for old in target.dues ?? [] where old.uid.contains(":auto:") && !keep.contains(old.uid) {
            deleted.insert(old.uid); context.delete(old)
        }
        var dueByUID = Dictionary((target.dues ?? []).filter { !deleted.contains($0.uid) }.map { ($0.uid, $0) },
                                  uniquingKeysWith: { a, _ in a })
        for x in planItems where x.amount > 0 {
            let uid = Self.uid("due", target, "auto:" + LoanScreenParser.key(x.date, x.amount))
            let d: LoanDue
            if let old = dueByUID[uid] {
                d = old
            } else {
                d = LoanDue(date: x.date, amountCNY: x.amount, loan: target)
                d.uid = uid
                context.insert(d)
                dueByUID[uid] = d
            }
            d.date = x.date; d.amountCNY = x.amount
            d.principalPart = x.principal; d.interestPart = x.interest
        }
        try? context.save()
    }

    static func commit(context: ModelContext, loan: Loan?, newName: String, merged: LoanScreenResult,
                       draws: [DrawRow], repays: [RepRow], dues: [DueRow]) {
        let target: Loan
        if let l = loan {
            target = l
        } else {
            target = Loan(name: newName.trimmingCharacters(in: .whitespaces), principalCNY: 0)
            context.insert(target)
        }
        if target.uid.isEmpty { target.uid = UUID().uuidString }
        let cal = Calendar.current

        // 借款明细：已有的更新状态和还欠，没有的新加
        var drawByUID = Dictionary((target.draws ?? []).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        for r in draws where r.include {
            let uid = Self.uid("draw", target, r.id)
            let d: LoanDraw
            if let old = drawByUID[uid] {
                d = old
            } else {
                d = LoanDraw(date: r.date, amountCNY: r.p.amount, loan: target)
                d.uid = uid
                context.insert(d)
                drawByUID[uid] = d
            }
            if let s = r.p.status { d.status = s }
            if d.status == 1 { d.owedCNY = 0 } else if let o = r.p.owed { d.owedCNY = o }
            if !r.p.method.isEmpty { d.method = r.p.method }
            if let n = r.p.periodsLeft { d.periodsLeft = n }
            if let n = r.p.termMonths, n > 0 { d.termMonths = n }
            if let n = r.p.paidPeriods, n > 0 { d.paidPeriods = n }
            if let v = r.p.annualRate, v > 0 { d.annualRate = v }
            if let v = r.p.principalLeft, v >= 0 { d.principalLeftCNY = v }
            if let v = r.p.interestLeft, v >= 0 { d.interestLeftCNY = v }
        }

        // 还款记录：导入过的跳过
        let repUIDs = Set((target.repayments ?? []).map(\.uid))
        var newReps: [Repayment] = []
        for r in repays where r.include {
            let uid = Self.uid("rep", target, r.id)
            guard !repUIDs.contains(uid) else { continue }
            let x = Repayment(date: r.date, amountCNY: r.amount, loan: target)
            x.uid = uid
            if r.principal >= 0 { x.principalPart = r.principal }
            if r.interest >= 0 { x.interestPart = r.interest }
            context.insert(x)
            newReps.append(x)
        }

        // 还款计划：用这次的替换掉今天以后的旧计划
        if !dues.isEmpty {
            let keep = Set(dues.filter(\.include).map { Self.uid("due", target, $0.id) })
            let today = cal.startOfDay(for: Date())
            for old in target.dues ?? [] where old.date >= today && !keep.contains(old.uid) { context.delete(old) }
            let byUID = Dictionary((target.dues ?? []).map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for r in dues where r.include {
                let uid = Self.uid("due", target, r.id)
                if let old = byUID[uid] {
                    old.amountCNY = r.amount
                    old.principalPart = r.principal
                    old.interestPart = r.interest
                    continue
                }
                let x = LoanDue(date: r.date, amountCNY: r.amount, loan: target)
                x.uid = uid
                x.principalPart = r.principal
                x.interestPart = r.interest
                context.insert(x)
            }
        }

        // 平台显示的还欠多少
        if let total = merged.balanceTotal ?? merged.balancePrincipal {
            target.balanceCNY = total
            target.balancePrincipal = merged.balancePrincipal ?? -1
            target.balanceDate = Date()
        }

        // 借款总额 = 明细加总；有还在还的就不是"已还清"
        let allDraws = Array(drawByUID.values)
        if !allDraws.isEmpty {
            target.principalCNY = allDraws.reduce(0) { $0 + $1.amountCNY }
            if let first = allDraws.map(\.date).min() { target.startDate = first }
            // 多笔借款的平台（微粒贷、借呗）：不按"房贷那种固定还款方式"算，每笔各自分期
            if allDraws.count > 1 {
                target.method = RepayMethod.none.rawValue
                target.termMonths = 0
                target.remainingMonths = 0
            }
            if allDraws.contains(where: { $0.status == 0 }) { target.isClosed = false }
            else if target.hasBalance == false || target.balanceCNY < 0.01 { target.isClosed = true }
        }

        // 每月还款日：识别到就用；否则看最近的还款是不是总在同一天
        let reps = ((target.repayments ?? []) + newReps).sorted { $0.date > $1.date }
        let today = cal.startOfDay(for: Date())
        let nextDue = (target.dues ?? []).filter { $0.date >= today }.min { $0.date < $1.date }
        if let d = merged.dueDay {
            target.dueDay = d
        } else if target.dueDay == 0 {
            let days = reps.prefix(6).map { cal.component(.day, from: $0.date) }
            if let (day, n) = Dictionary(days.map { ($0, 1) }, uniquingKeysWith: +).max(by: { $0.value < $1.value }), n >= 3 {
                target.dueDay = day
            }
        }
        // 每月大约还多少：有还款计划就用最近一期，比拿上一次还款金额猜准
        if let due = nextDue {
            target.monthlyCNY = due.amountCNY
        } else if target.monthlyCNY == 0, target.dueDay > 0,
                  let last = reps.first(where: { cal.component(.day, from: $0.date) == target.dueDay }) {
            target.monthlyCNY = last.amountCNY
        }
        try? context.save()
    }
}
