import SwiftUI

/// 设置 → 局域网同步
struct SyncView: View {
    @ObservedObject private var sync = SyncService.shared
    @State private var code = ""
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            Section {
                LabeledContent("这台设备", value: sync.deviceName)
                if sync.isPaired {
                    if !sync.status.isEmpty {
                        Text(sync.status).foregroundStyle(.secondary)
                    }
                    if let d = sync.lastSync {
                        LabeledContent("上次同步", value: d.formatted(Date.FormatStyle(locale: L10n.locale).month().day().hour().minute()))
                    }
                    if let d = sync.diff {
                        Button { sync.showDiff = true } label: {
                            Label(L("和「%@」有 %lld 处不同，点这里查看并选择", d.peerName, d.changes.count), systemImage: "list.bullet.rectangle")
                        }
                    }
                    Button {
                        Task { await sync.syncNow() }
                    } label: {
                        HStack {
                            Label("检查差异", systemImage: "arrow.triangle.2.circlepath")
                            if sync.syncing { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(sync.syncing)
                    NavigationLink { SyncHistoryView() } label: { Label("同步记录", systemImage: "clock.arrow.circlepath") }
                }
            } footer: {
                Text("两台设备连着同一个 Wi-Fi、都打开汇账本时，会先对比两边的数据，列出「同步后各会新增、修改、删除哪些」，你勾选确认后才同步，不会自动改数据。两台都要是 0.38 以上的版本。数据直接在设备之间加密传输，不经过任何云端服务器。")
            }

            if sync.isPaired {
                Section("找到的设备") {
                    if sync.peers.isEmpty {
                        Text("暂时没有找到。请在另一台设备上打开汇账本。").foregroundStyle(.secondary)
                    }
                    ForEach(sync.peers) { p in
                        Label(p.name, systemImage: "laptopcomputer.and.iphone")
                    }
                }
            }

            Section {
                if let c = sync.pairingCode {
                    VStack(spacing: 8) {
                        Text(verbatim: c.prefix(3) + " " + c.suffix(3))
                            .font(.system(size: 40, weight: .semibold, design: .monospaced))
                        Text("在另一台设备的「局域网同步」里输入上面的数字，点「配对」")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    Button("取消", role: .cancel) { sync.cancelPairing() }
                } else {
                    Button { sync.beginShowingCode() } label: { Label("显示配对码", systemImage: "number") }
                    HStack {
                        TextField("输入另一台设备显示的配对码", text: $code)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button("配对") { sync.pair(code: code) }
                            .disabled(code.filter(\.isNumber).count != 6)
                    }
                }
                if let m = sync.pairingMessage { Text(m).font(.callout).foregroundStyle(.secondary) }
            } header: {
                Text(sync.isPaired ? "添加其他设备" : "配对")
            } footer: {
                Text("第一次使用时需要配对：在一台设备上显示配对码，另一台输入即可。只有配对过的设备才能互相同步。")
            }

            if sync.isPaired {
                Section {
                    Button("取消配对", role: .destructive) { confirmUnpair = true }
                } footer: {
                    Text("取消后这台设备不再和其他设备同步，本机的数据不会删除。")
                }
            }
        }
        .sheetForm(minHeight: 520)
        .navigationTitle("局域网同步")
        .onAppear { sync.scheduleSync(after: 0.2) }   // 一打开这一页就对比一次（只读，不弹窗）
        .onDisappear { sync.cancelPairing() }
        .confirmationDialog("取消配对？", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("取消配对", role: .destructive) { sync.unpair() }
            Button("取消", role: .cancel) {}
        }
    }
}
