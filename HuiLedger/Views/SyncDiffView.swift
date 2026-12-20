import SwiftUI

/// 同步前的变化一览：逐条勾选要同步的，也可以把某条标成「两台设备都删掉」
struct SyncDiffView: View {
    @ObservedObject private var sync = SyncService.shared
    @Environment(\.dismiss) private var dismiss
    let result: SyncDiffResult

    @State private var selected: Set<String>
    @State private var deleting: Set<String> = []
    @State private var confirmDelete = false
    @State private var working = false
    @State private var autoNote: String?

    init(result: SyncDiffResult) {
        self.result = result
        _selected = State(initialValue: SyncDiff.defaultSelection(result.changes))
    }

    private var mineName: String { L("本机（%@）", sync.deviceName) }

    private struct Group: Identifiable {
        var side: SyncChange.Side
        var kind: String
        var items: [SyncChange]
        var id: String { side.rawValue + kind }
    }

    private var groups: [Group] {
        var out: [Group] = []
        for side in [SyncChange.Side.mine, .theirs] {
            let cs = result.changes.filter { $0.side == side }
            for k in SyncDiff.kindOrder + Set(cs.map(\.kind)).subtracting(SyncDiff.kindOrder).sorted() {
                let items = cs.filter { $0.kind == k }
                if !items.isEmpty { out.append(Group(side: side, kind: k, items: items)) }
            }
        }
        return out
    }

    private var syncCount: Int { result.changes.filter { selected.contains($0.id) && !deleting.contains($0.id) }.count }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let m = result.changes.filter { $0.side == .mine }.count
                    let t = result.changes.count - m
                    Text(L("和「%@」比较：同步后本机会变化 %lld 条，%@ 会变化 %lld 条。勾上的才会执行，没勾的两边都不动。", result.peerName, m, result.peerName, t))
                        .font(.callout)
                    HStack {
                        Button("全选") { selected = Set(result.changes.map(\.id)) }
                        Spacer()
                        Button("全不选") { selected = [] }
                    }
                    .buttonStyle(.borderless)
                    if let n = autoNote { Text(n).font(.caption).foregroundStyle(.orange) }
                } footer: {
                    Text("＋ 新增　✎ 修改　− 删除。标「上次没同步」的是上次没勾的，默认不勾。往左滑（Mac 上右键）可以选「两台都删除」，删除前会自动备份。")
                }
                ForEach(groups) { g in
                    Section {
                        ForEach(g.items) { c in row(c) }
                    } header: {
                        HStack {
                            Text((g.side == .mine ? mineName : result.peerName) + " · " + SyncDiff.kindName(g.kind))
                            Text(L("%lld 条", g.items.count)).foregroundStyle(.secondary)
                            Spacer()
                            let allOn = g.items.allSatisfy { selected.contains($0.id) }
                            Button(allOn ? "全不选" : "全选") {
                                for c in g.items { setSelected(c, !allOn) }
                            }
                            .font(.caption).buttonStyle(.borderless)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("同步前确认")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("先不同步") { sync.dismissDiff(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(deleting.isEmpty ? L("同步所选（%lld）", syncCount) : L("同步 %lld、删除 %lld", syncCount, deleting.count)) {
                        if deleting.isEmpty { run() } else { confirmDelete = true }
                    }
                    .disabled(working || (syncCount == 0 && deleting.isEmpty))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if working || sync.syncing {
                    HStack { ProgressView().controlSize(.small); Text(sync.status).font(.caption) }
                        .padding(8).frame(maxWidth: .infinity).background(.bar)
                }
            }
            .confirmationDialog(L("在两台设备上都删除这 %lld 条？", deleting.count), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除并同步", role: .destructive) { run() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除前会先在本机自动存一份完整备份（设置 → 从备份恢复 可以找回）。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 560)
        #endif
    }

    private func row(_ c: SyncChange) -> some View {
        let on = selected.contains(c.id)
        let del = deleting.contains(c.id)
        return Button { if !del { setSelected(c, !on) } } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: del ? "trash.circle.fill" : (on ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(del ? Color.red : (on ? Color.accentColor : Color.secondary))
                    .font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(symbol(c.action)).bold().foregroundStyle(color(c.action))
                        Text(c.title).strikethrough(del)
                        if SyncDiff.wasSkipped(c) { Tag(text: "上次没同步", color: .secondary) }
                    }
                    Text(c.detail).font(.caption).foregroundStyle(.secondary).strikethrough(del)
                    if del {
                        Text("将在两台设备上删除").font(.caption).foregroundStyle(.red)
                    } else if c.parentID != nil, on {
                        Text("会和所属借款一起同步").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            if c.deletable { deleteButton(c, del) }
        }
        .contextMenu {
            Button(on ? "不同步这条" : "同步这条") { setSelected(c, !on) }
            if c.deletable { deleteButton(c, del) }
        }
    }

    @ViewBuilder private func deleteButton(_ c: SyncChange, _ del: Bool) -> some View {
        if del {
            Button { deleting.remove(c.id) } label: { Label("取消删除", systemImage: "arrow.uturn.left") }
        } else {
            Button(role: .destructive) { deleting.insert(c.id) } label: { Label("两台都删除", systemImage: "trash") }
        }
    }

    /// 勾选时连带勾上所属借款；取消借款时连带取消它下面的记录
    private func setSelected(_ c: SyncChange, _ on: Bool) {
        if on {
            selected.insert(c.id)
            if let p = c.parentID, !selected.contains(p) {
                selected.insert(p)
                autoNote = L("已一起勾选所属借款（对方没有这笔借款）")
            }
        } else {
            selected.remove(c.id)
            let kids = result.changes.filter { $0.parentID == c.id && selected.contains($0.id) }
            if !kids.isEmpty {
                for k in kids { selected.remove(k.id) }
                autoNote = L("已一起取消这笔借款下面的 %lld 条记录", kids.count)
            }
        }
    }

    private func symbol(_ a: SyncChange.Action) -> String {
        switch a { case .add: "＋"; case .update: "✎"; case .delete: "−" }
    }
    private func color(_ a: SyncChange.Action) -> Color {
        switch a { case .add: .green; case .update: .orange; case .delete: .red }
    }

    private func run() {
        working = true
        Task {
            let ok = await sync.apply(result, selected: selected, deleting: deleting)
            working = false
            if ok { dismiss() }
        }
    }
}

/// 同步记录：最近 20 次执行过的
struct SyncHistoryView: View {
    @State private var entries = SyncDiff.history

    var body: some View {
        List {
            if entries.isEmpty {
                Text("还没有同步记录").foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                NavigationLink { SyncLogDetailView(entry: e) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(e.date.formatted(Date.FormatStyle(locale: L10n.locale).year().month().day().hour().minute()))
                        Text(e.byMe ? L("在本机确认 · 和「%@」", e.peer) : L("在「%@」上确认", e.peer))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(L("同步 %lld 条 · 跳过 %lld 条 · 删除 %lld 条", e.applied.count, e.skipped.count, e.deleted.count))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("同步记录")
    }
}

struct SyncLogDetailView: View {
    let entry: SyncLogEntry
    var body: some View {
        List {
            if !entry.applied.isEmpty {
                Section(L("同步了 %lld 条", entry.applied.count)) { ForEach(Array(entry.applied.enumerated()), id: \.offset) { Text($1).font(.callout) } }
            }
            if !entry.deleted.isEmpty {
                Section(L("两台都删除了 %lld 条", entry.deleted.count)) { ForEach(Array(entry.deleted.enumerated()), id: \.offset) { Text($1).font(.callout) } }
            }
            if !entry.skipped.isEmpty {
                Section(L("这次没同步 %lld 条", entry.skipped.count)) { ForEach(Array(entry.skipped.enumerated()), id: \.offset) { Text($1).font(.callout).foregroundStyle(.secondary) } }
            }
            if entry.applied.isEmpty && entry.deleted.isEmpty && entry.skipped.isEmpty {
                Text("没有变化").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(entry.date.formatted(Date.FormatStyle(locale: L10n.locale).month().day().hour().minute()))
    }
}

/// 对方确认了一次同步、本机照做后弹出的提示
struct SyncNoticeView: View {
    @Environment(\.dismiss) private var dismiss
    let entry: SyncLogEntry
    var body: some View {
        NavigationStack {
            SyncLogDetailView(entry: entry)
                .safeAreaInset(edge: .top) {
                    Text(L("已按「%@」上的选择完成同步，本机更新了 %lld 条。", entry.peer, entry.changed))
                        .font(.callout).padding().frame(maxWidth: .infinity, alignment: .leading).background(.bar)
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("知道了") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }
}

/// 负责弹出「同步前确认」和「对方已同步」提示。
/// 苹果不允许在已经有弹出窗口时、从下层界面再弹一个，所以主界面和每个弹出窗口都挂一个，
/// 只有最上层的那个真正弹出（设置页开着时就从设置页弹）。
struct SyncDiffHost: ViewModifier {
    @ObservedObject private var sync = SyncService.shared
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { sync.pushHost(id) }
            .onDisappear { sync.popHost(id) }
            .sheet(isPresented: Binding(
                get: { sync.showDiff && sync.diff != nil && sync.topHost == id },
                set: { if !$0, sync.showDiff { sync.dismissDiff() } })) {
                if let d = sync.diff { SyncDiffView(result: d) }
            }
            .sheet(item: Binding(
                get: { sync.topHost == id ? sync.notice : nil },
                set: { sync.notice = $0 })) { SyncNoticeView(entry: $0) }
    }
}
