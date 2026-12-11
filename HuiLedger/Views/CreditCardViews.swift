import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers

// MARK: - 一行信用卡（借款页「进行中 › 信用卡」里用）

struct CreditCardRow: View {
    let card: CreditCard

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "creditcard.fill")
                .foregroundStyle(card.isPaid ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                .font(.title3)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(card.title).font(.headline).lineLimit(1)
                    if card.isPaid { Tag(text: "本期已还", color: .green) }
                    else if card.daysLeft < 0 { Tag(text: "已过期", color: .red) }
                    else if card.daysLeft <= 3 { Tag(text: "快到期", color: .orange) }
                }
                Text(dueText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.cny(card.amountCNY)).font(.callout.weight(.medium)).monospacedDigit()
                if card.minimumCNY >= 0 {
                    Text(L("最低 %@", Fmt.cny(card.minimumCNY))).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var dueText: String {
        let day = Fmt.monthDay(card.dueDate)
        if card.isPaid { return L("%@ 已还", day) }
        if card.daysLeft == 0 { return L("%@ 今天到期", day) }
        if card.daysLeft < 0 { return L("%@ 到期，已过 %lld 天", day, -card.daysLeft) }
        return L("%@ 到期，还有 %lld 天", day, card.daysLeft)
    }
}

// MARK: - 手动添加 / 修改一张卡

struct CreditCardEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let card: CreditCard?

    @State private var bank = ""
    @State private var last4 = ""
    @State private var amount = 0.0
    @State private var dueDate = Date()
    @State private var minimum = 0.0
    @State private var hasMinimum = false
    @State private var isPaid = false
    @State private var note = ""

    private static let commonBanks = ["招商银行", "中国银行", "工商银行", "建设银行", "农业银行", "交通银行",
                                      "中信银行", "光大银行", "民生银行", "兴业银行", "浦发银行", "平安银行",
                                      "广发银行", "华夏银行", "邮储银行"]

    var body: some View {
        NavigationStack {
            Form {
                Section("哪张卡") {
                    TextField("银行（比如 招商银行）", text: $bank)
                    TextField("卡号后 4 位（可不填）", text: $last4)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.commonBanks, id: \.self) { b in
                                Button(b) { bank = b }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                Section("本期账单") {
                    HStack {
                        Text("本期应还")
                        DecimalTextField(value: $amount, prompt: "0")
                            .multilineTextAlignment(.trailing)
                        Text("元").foregroundStyle(.secondary)
                    }
                    DatePicker("到期还款日", selection: $dueDate, displayedComponents: .date)
                    Toggle("记最低还款额", isOn: $hasMinimum)
                    if hasMinimum {
                        HStack {
                            Text("最低还款")
                            DecimalTextField(value: $minimum, prompt: "0")
                                .multilineTextAlignment(.trailing)
                            Text("元").foregroundStyle(.secondary)
                        }
                    }
                    Toggle("本期已经还了", isOn: $isPaid)
                }
                Section {
                    TextField("备注（可不填）", text: $note, axis: .vertical)
                }
            }
            .navigationTitle(card == nil ? "添加信用卡" : "修改信用卡")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(bank.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard let c = card else { return }
                bank = c.bank; last4 = c.last4; amount = c.amountCNY; dueDate = c.dueDate
                minimum = max(c.minimumCNY, 0); hasMinimum = c.minimumCNY >= 0
                isPaid = c.isPaid; note = c.note
            }
            .sheetForm(minHeight: 520)
        }
    }

    private func save() {
        let target: CreditCard
        let previousDue = card?.dueDate
        let wasPaid = card?.isPaid ?? false
        if let c = card {
            target = c
        } else {
            target = CreditCard(bank: bank.trimmingCharacters(in: .whitespaces))
            target.uid = "card:" + target.bank + "#" + last4.trimmingCharacters(in: .whitespaces)
            context.insert(target)
        }
        target.bank = bank.trimmingCharacters(in: .whitespaces)
        target.last4 = last4.trimmingCharacters(in: .whitespaces)
        target.amountCNY = amount
        target.dueDate = dueDate
        target.minimumCNY = hasMinimum ? minimum : -1
        target.isPaid = isPaid
        // 本来就是已还的，保留原来的还款日；新标已还的记今天
        if !(isPaid && wasPaid && target.paidDate > .distantPast) {
            target.paidDate = isPaid ? Date() : .distantPast
        }
        target.note = note
        target.source = card == nil ? "manual" : target.source
        target.syncPaymentRecord(context: context, previousDue: previousDue)
        try? context.save()
        dismiss()
    }
}

// MARK: - 截图导入（云闪付 / 支付宝 / 微信 的信用卡还款列表）

struct CreditCardImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var existing: [CreditCard]

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var rows: [Row] = []
    @State private var working = false
    @State private var message: String?
    @State private var progress = (done: 0, total: 0)

    struct Row: Identifiable {
        var id = UUID()
        var bank: String
        var last4: String
        var amount: Double
        var dueDate: Date
        var minimum: Double
        var include: Bool
        var existing: Bool     // 库里已经有这张卡（保存时更新它）
        var complete: Bool { !bank.isEmpty && amount > 0 }
    }

    var body: some View {
        NavigationStack {
            AppList {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images) {
                        Label("从相册选截图（可一次选多张）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { paste() } label: { Label("粘贴剪贴板里的截图", systemImage: "doc.on.clipboard") }
                    Button { showFileImporter = true } label: { Label("从文件选择", systemImage: "folder") }
                } footer: {
                    Text("支持云闪付（银联）、支付宝、微信的「信用卡还款」列表截图：能认出银行、卡号后 4 位、本期应还和到期日。同一张卡在几张图里重复出现会自动合并，认错的地方可以直接在下面改。识别在本机完成，截图不会上传。")
                }

                if working { HStack { ProgressView(); Text("识别中 \(progress.done)/\(progress.total)…") } }
                if let message { Text(message).foregroundStyle(.secondary) }

                if !rows.isEmpty {
                    Section("识别结果（勾选要保存的，数字可以直接改）") {
                        ForEach($rows) { $r in ReviewRow(row: $r) }
                    }
                }
            }
            .navigationTitle("导入信用卡账单")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存 \(rows.filter(\.include).count) 张") { save() }
                        .disabled(!rows.contains { $0.include && $0.complete })
                }
            }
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
            .sheetForm(minHeight: 620)
        }
    }

    private func paste() {
        let datas = Clipboard.imageDatas()
        if datas.isEmpty { message = L("剪贴板里没有图片"); return }
        Task { await process(datas) }
    }

    private func process(_ datas: [Data]) async {
        working = true
        message = nil
        progress = (0, datas.count)
        var parsed: [CreditCardParser.Card] = []
        for (n, d) in datas.enumerated() {
            let one: [CreditCardParser.Card] = await Task.detached(priority: .userInitiated) {
                guard let lines = try? OCRService.recognizeLines(imageData: d, languages: OCRService.chinese) else { return [] }
                return CreditCardParser.parse(lines: lines, page: n)
            }.value
            parsed += one
            progress.done += 1
        }
        let merged = CreditCardParser.merge(rows.map { c in
            CreditCardParser.Card(bank: c.bank, last4: c.last4, amountCNY: c.amount,
                                  dueDate: c.dueDate, minimumCNY: c.minimum)
        } + parsed)
        rows = merged.map { c in
            let old = rows.first { $0.bank == c.bank && $0.last4 == c.last4 }
            let has = existing.contains { $0.bank == c.bank && $0.last4 == c.last4 }
            return Row(bank: c.bank, last4: c.last4,
                       amount: old?.amount ?? max(c.amountCNY, 0),
                       dueDate: old?.dueDate ?? c.dueDate ?? Date(),
                       minimum: old?.minimum ?? max(c.minimumCNY, -1),
                       include: old?.include ?? c.isUsable,
                       existing: has)
        }
        working = false
        if rows.isEmpty { message = L("没有认出信用卡，确认是「信用卡还款」列表的截图（一张卡要能看到银行名和应还金额）") }
    }

    private func save() {
        let cards = rows.filter { $0.include && $0.complete }.map { r in
            CreditCardParser.Card(bank: r.bank, last4: r.last4, amountCNY: r.amount,
                                  dueDate: r.dueDate, minimumCNY: r.minimum)
        }
        _ = Self.commit(context: context, cards: cards)
        dismiss()
    }

    /// 保存：同一张卡（银行 + 后 4 位）已存在就更新本期数字并重新标记「未还」
    @MainActor
    @discardableResult
    static func commit(context: ModelContext, cards: [CreditCardParser.Card]) -> (added: Int, updated: Int) {
        let now = (try? context.fetch(FetchDescriptor<CreditCard>())) ?? []
        var byKey = Dictionary(now.map { ($0.bank + "#" + $0.last4, $0) }, uniquingKeysWith: { a, _ in a })
        var added = 0, updated = 0
        for c in cards {
            let key = c.bank + "#" + c.last4
            if let old = byKey[key] {
                let changed = abs(old.amountCNY - c.amountCNY) > 0.005 || c.dueDate.map { abs($0.timeIntervalSince(old.dueDate)) > 86400 } == true
                let prevPaymentUID = old.paymentUID()
                old.bank = c.bank
                old.amountCNY = c.amountCNY
                if let d = c.dueDate { old.dueDate = d }
                old.minimumCNY = c.minimumCNY
                old.source = "screenshot"
                if changed {
                    old.isPaid = false; old.paidDate = .distantPast   // 新一期账单来了，重新算未还
                    // 还是同一期（只是金额更新了）：这一期的还款记录跟着撤掉；换了新一期的，旧一期的还款记录留着当历史
                    if old.paymentUID() == prevPaymentUID { old.syncPaymentRecord(context: context) }
                }
                updated += 1
            } else {
                let card = CreditCard(bank: c.bank, last4: c.last4, amountCNY: c.amountCNY,
                                      dueDate: c.dueDate ?? Date())
                card.minimumCNY = c.minimumCNY
                card.source = "screenshot"
                card.uid = "card:" + key
                context.insert(card)
                byKey[key] = card
                added += 1
            }
        }
        try? context.save()
        return (added, updated)
    }
}

private struct ReviewRow: View {
    @Binding var row: CreditCardImportView.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $row.include) {
                HStack(spacing: 6) {
                    Text(row.bank.isEmpty ? L("（没认出银行名，请填）") : row.bank + (row.last4.isEmpty ? "" : " " + row.last4))
                        .font(.headline)
                    Spacer()
                    if row.existing { Tag(text: "已有这张卡", color: .orange) }
                    if !row.complete { Tag(text: "需补全", color: .red) }
                }
            }
            HStack {
                Text("本期应还")
                DecimalTextField(value: $row.amount, prompt: "0")
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 120)
                Text("元").foregroundStyle(.secondary)
            }
            DatePicker("到期日", selection: $row.dueDate, displayedComponents: .date)
            if row.minimum >= 0 {
                Text(L("最低还款 %@", Fmt.cny(row.minimum))).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
