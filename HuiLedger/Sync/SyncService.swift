import Foundation
import Network
import CryptoKit
import SwiftData
#if os(iOS)
import UIKit
#endif

/// 局域网同步：同一 Wi-Fi 下的 Mac / iPhone 直接互传数据，不经过任何服务器。
///
/// - 发现：Bonjour（_huiledger._tcp）
/// - 安全：只有配对过的设备能连上。连接用 TLS-PSK 加密，密钥是配对时交换的 32 字节随机数。
/// - 配对：一台显示 6 位配对码（用它临时加密一个配对连接），另一台输入后，从前者那里拿到同步密钥。
/// - 同步（0.38 起）：不再自动合并。先向对方要一份数据，逐条对比出「变化一览」给用户看，
///   用户勾选后，把勾上的部分做成两份精简快照：一份发给对方执行，一份本机执行。
@MainActor
final class SyncService: ObservableObject {
    static let shared = SyncService()

    struct Peer: Identifiable, Equatable {
        let id: String          // 对方 deviceID
        let name: String
        let endpoint: NWEndpoint
    }

    @Published private(set) var peers: [Peer] = []
    @Published private(set) var status = ""
    @Published private(set) var syncing = false
    @Published private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: "syncLastDate") as? Date
    @Published private(set) var pairingCode: String?
    @Published private(set) var pairingMessage: String?
    @Published private(set) var isPaired = UserDefaults.standard.data(forKey: SyncService.keyKey) != nil

    private static let serviceType = "_huiledger._tcp"
    private static let pairType = "_huipair._tcp"
    private static let keyKey = "syncKey"

    private var container: ModelContainer?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var pairListener: NWListener?
    private var pairBrowser: NWBrowser?
    private var pending: Task<Void, Never>?
    private let queue = DispatchQueue.main

    let deviceID: String = {
        #if DEBUG
        if let id = UserDefaults.standard.string(forKey: "debugDeviceID") { return id }   // 仅测试用
        #endif
        if let id = UserDefaults.standard.string(forKey: "syncDeviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "syncDeviceID")
        return id
    }()

    let deviceName: String = {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }()

    private var syncKey: Data? {
        #if DEBUG
        // 仅测试用：-debugSyncKey <十六进制> 直接指定同步密钥
        if let hex = UserDefaults.standard.string(forKey: "debugSyncKey") { return Data(hex: hex) }
        #endif
        return UserDefaults.standard.data(forKey: Self.keyKey)
    }

    /// 仅调试版：把同步过程打印出来（-debugSyncLog YES）
    nonisolated static func log(_ s: String) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugSyncLog") {
            // 用 stderr：stdout 重定向到文件时是全缓冲，进程被 kill 时日志会丢
            FileHandle.standardError.write(Data(("SYNC " + s + "\n").utf8))
        }
        #endif
    }

    // MARK: 启动 / 停止

    func configure(container: ModelContainer) {
        self.container = container
        start()
        #if DEBUG
        // 仅测试用：-debugShowCode YES 启动即显示配对码；-debugPairWith 123456 启动即输入配对码
        if UserDefaults.standard.bool(forKey: "debugShowCode") { beginShowingCode() }
        // 仅测试用：-debugSyncTick 5 每 5 秒同步一次（-debugSyncManual YES 时不管 deviceID 大小都发起）
        if let t = Double(UserDefaults.standard.string(forKey: "debugSyncTick") ?? ""), t > 0 {
            let manual = UserDefaults.standard.bool(forKey: "debugSyncManual")
            Task { while true {
                try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000))
                _ = manual; await preview(popup: false)
            } }
        }
        if let c = UserDefaults.standard.string(forKey: "debugPairWith") { pair(code: c) }
        #endif
    }

    /// 开始广播自己 + 寻找同一 Wi-Fi 下的其他设备（只在配对后）
    func start() {
        stop()
        guard let key = syncKey else { status = L("还没有配对"); return }
        let params = Self.parameters(secret: key)
        do {
            let l = try NWListener(using: params)
            l.service = NWListener.Service(name: Self.serviceName(id: deviceID, name: deviceName), type: Self.serviceType)
            l.newConnectionHandler = { [weak self] c in
                MainActor.assumeIsolated { self?.accept(c) }
            }
            l.stateUpdateHandler = { [weak self] s in
                MainActor.assumeIsolated {
                    if case .failed(let e) = s { self?.status = L("同步服务出错：%@", e.localizedDescription) }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            status = L("同步服务出错：%@", error.localizedDescription)
            return
        }
        let b = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: Self.browseParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.updatePeers(results) }
        }
        b.start(queue: queue)
        browser = b
        if status.isEmpty || status == L("还没有配对") { status = L("正在寻找同一 Wi-Fi 下的设备…") }
    }

    func stop() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        peers = []
    }

    private func updatePeers(_ results: Set<NWBrowser.Result>) {
        var found: [Peer] = []
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint, let (id, n) = Self.parse(serviceName: name), id != shortID else { continue }
            found.append(Peer(id: id, name: n, endpoint: r.endpoint))
        }
        found.sort { $0.name < $1.name }
        let isNew = Set(found.map(\.id)) != Set(peers.map(\.id))
        peers = found
        Self.log("peers=" + found.map { "\($0.name)(\($0.id.prefix(6)))" }.joined(separator: ","))
        if found.isEmpty {
            if !syncing { status = L("正在寻找同一 Wi-Fi 下的设备…") }
        } else {
            // 不管是不是刚发现的都要同步：对方可能刚从后台回来，但它那边不会再触发一次
            scheduleSync(after: isNew ? 0.8 : 1.5, popup: isNew)
        }
    }

    // MARK: 同步（0.38 起：先看变化一览，用户确认后才执行）

    /// 两台设备之间传的消息。0.37 以前直接传快照、收到就合并；现在多一层「要做什么」
    struct SyncMessage: Codable {
        var v: Int = 2
        var mode: String                 // preview：请把你的数据给我看 / snapshot：这是我的数据 / apply：按我的选择执行 / done：执行完了
        var snapshot: SyncSnapshot? = nil
        var from: String? = nil
        var lines: [String]? = nil       // apply：对方这边会改的内容（给对方看）
        var deleted: [String]? = nil
        var changed: Int? = nil
        var error: String? = nil
    }

    /// 最新一次对比的结果（nil = 两边一致或还没比过）
    @Published private(set) var diff: SyncDiffResult?
    /// 弹出变化一览
    @Published var showDiff = false
    /// 对方确认了一次同步、本机照做了：弹个提示
    @Published var notice: SyncLogEntry?
    /// 能弹出「同步前确认」的界面，按出现顺序排；只有最后一个（最上层）负责弹
    @Published private(set) var hosts: [UUID] = []
    var topHost: UUID? { hosts.last }
    func pushHost(_ id: UUID) { hosts.removeAll { $0 == id }; hosts.append(id) }
    func popHost(_ id: UUID) { hosts.removeAll { $0 == id } }
    /// 用户上次「先不同步」时那批变化，一样的就不再自动弹
    private var dismissedIDs: Set<String> = []

    /// 稍后对比一次（短时间内多次调用只比一次）。只读，不改任何数据。
    /// popup：有差异时是否自动弹出一览（发现设备、回到前台时弹；本机改了数据之后只更新提示，不弹）
    func scheduleSync(after seconds: Double, popup: Bool = false) {
        guard isPaired else { return }
        pending?.cancel()
        let wantPopup = popup || pendingPopup
        pendingPopup = wantPopup
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pendingPopup = false
            await self.preview(popup: wantPopup)
        }
    }
    private var pendingPopup = false

    /// 设置页「检查差异」按钮
    func syncNow(manual: Bool = true, automatic: Bool = false) async {
        dismissedIDs = []
        await preview(popup: true)
    }

    /// 拿对方的数据来比一比（不改任何一边）
    func preview(popup: Bool) async {
        guard let key = syncKey, let ctx = container?.mainContext, !syncing else {
            Self.log("preview skipped paired=\(syncKey != nil) syncing=\(syncing)")
            return
        }
        guard let p = peers.first else {
            if popup { status = L("没有找到其他设备。请确认两台设备连着同一个 Wi-Fi，并且都打开了汇账本。") }
            return
        }
        syncing = true
        defer { syncing = false }
        status = L("正在和「%@」对比…", p.name)
        let conn = NWConnection(to: p.endpoint, using: Self.parameters(secret: key))
        defer { conn.cancel() }
        do {
            let theirs: SyncSnapshot = try await Self.withTimeout(20) { [weak self] in
                guard let self else { throw SyncError.closed }
                try await Self.ready(conn, queue: self.queue)
                try await Self.send(conn, try Self.encode(SyncMessage(mode: "preview", from: self.deviceName)))
                let reply = try Self.decodeMessage(try await Self.receive(conn))
                if let e = reply.error { throw SyncError.remote(e) }
                guard reply.mode == "snapshot", let s = reply.snapshot else { throw SyncError.badData }
                try? await Self.send(conn, Data([1]))   // 告诉对方收到了，它再断开
                return s
            }
            let mine = try SyncStore.snapshot(ctx, deviceID: deviceID, deviceName: deviceName)
            let changes = SyncDiff.compute(mine: mine, theirs: theirs)
            Self.log("preview \(p.name) changes=\(changes.count)")
            for c in changes { Self.log("  " + SyncDiff.line(c, mineName: deviceName, theirName: p.name)) }
            autoRetry = 0
            if changes.isEmpty {
                diff = nil
                showDiff = false
                status = L("和「%@」的数据一致", p.name)
                markSynced()
            } else {
                diff = SyncDiffResult(peerID: p.id, peerName: p.name, changes: changes, mine: mine, theirs: theirs)
                status = L("和「%@」有 %lld 处不同，确认后才会同步", p.name, changes.count)
                if popup, Set(changes.map(\.id)) != dismissedIDs { showDiff = true }
                #if DEBUG
                // 仅测试用：-debugAutoApply YES 按默认勾选直接执行；-debugSkipKind Loan 不勾这一类；
                // -debugDeleteMatch 某段文字：标题含这段的标成「两台都删除」
                if UserDefaults.standard.bool(forKey: "debugAutoApply"), let d = diff {
                    let skipKind = UserDefaults.standard.string(forKey: "debugSkipKind") ?? "-"
                    let delMatch = UserDefaults.standard.string(forKey: "debugDeleteMatch")
                    var sel = SyncDiff.defaultSelection(d.changes)
                    for c in d.changes where c.kind == skipKind { sel.remove(c.id) }
                    let del = Set(d.changes.filter { c in delMatch.map { c.title.contains($0) } ?? false }.map(\.id))
                    for c in d.changes { Self.log("  default \(sel.contains(c.id) ? "[x]" : "[ ]") skipped=\(SyncDiff.wasSkipped(c)) \(c.id)") }
                    Task { @MainActor in _ = await self.apply(d, selected: sel, deleting: del) }   // 等这次对比结束（syncing 复位）再执行
                }
                #endif
            }
        } catch {
            // 后台自动对比失败（两台同时连、刚回前台网络没好）就悄悄重试，不吓人；手动点的才显示
            if popup { status = L("同步失败：%@", Self.message(for: error)) }
            Self.log("preview fail \(p.name): \(error)")
            if autoRetry < 3 {
                autoRetry += 1
                scheduleSync(after: 4, popup: popup)
            }
        }
    }

    private var autoRetry = 0

    /// 用户关掉一览、选了「先不同步」
    func dismissDiff() {
        dismissedIDs = Set(diff?.changes.map(\.id) ?? [])
        showDiff = false
    }

    /// 按勾选执行：先让对方执行它那一半，成功后本机执行自己这一半
    @discardableResult
    func apply(_ r: SyncDiffResult, selected: Set<String>, deleting: Set<String>) async -> Bool {
        guard let key = syncKey, let ctx = container?.mainContext, !syncing else { return false }
        guard let p = peers.first(where: { $0.id == r.peerID }) ?? peers.first else {
            status = L("没有找到其他设备。请确认两台设备连着同一个 Wi-Fi，并且都打开了汇账本。")
            return false
        }
        let plan = SyncDiff.plan(r, selected: selected, deleting: deleting)
        let theirLines = plan.appliedTheirs.map { SyncDiff.line($0, mineName: "", theirName: "").trimmingCharacters(in: .whitespaces) }
        let delLines = plan.deleted.map { "− " + $0.title + "（" + $0.detail + "）" }
        if !plan.deleted.isEmpty { Self.backupBeforeDelete(ctx) }
        syncing = true
        defer { syncing = false }
        status = L("正在和「%@」同步…", p.name)
        let conn = NWConnection(to: p.endpoint, using: Self.parameters(secret: key))
        defer { conn.cancel() }
        do {
            let theirChanged: Int = try await Self.withTimeout(30) { [weak self] in
                guard let self else { throw SyncError.closed }
                try await Self.ready(conn, queue: self.queue)
                let msg = SyncMessage(mode: "apply", snapshot: plan.forTheirs, from: self.deviceName,
                                      lines: theirLines, deleted: delLines)
                try await Self.send(conn, try Self.encode(msg))
                let reply = try Self.decodeMessage(try await Self.receive(conn))
                if let e = reply.error { throw SyncError.remote(e) }
                guard reply.mode == "done" else { throw SyncError.badData }
                try? await Self.send(conn, Data([1]))
                return reply.changed ?? 0
            }
            let mineChanged = try SyncStore.merge(plan.forMine, into: ctx)
            SyncDiff.remember(skipped: plan.skipped, handled: plan.appliedMine + plan.appliedTheirs + plan.deleted)
            let mineName = L("本机")
            SyncDiff.addHistory(SyncLogEntry(
                date: Date(), peer: p.name, byMe: true,
                applied: (plan.appliedMine + plan.appliedTheirs).map { SyncDiff.line($0, mineName: mineName, theirName: p.name) },
                skipped: plan.skipped.map { SyncDiff.line($0, mineName: mineName, theirName: p.name) },
                deleted: delLines, changed: mineChanged + theirChanged))
            markSynced()
            status = L("已和「%@」同步：本机更新 %lld 条，对方更新 %lld 条", p.name, mineChanged, theirChanged)
            Self.log("apply ok \(p.name) mine=\(mineChanged) theirs=\(theirChanged)")
            showDiff = false
            diff = nil
            scheduleSync(after: 1)   // 再比一次，剩下的（没勾的）继续显示
            return true
        } catch {
            status = L("同步失败：%@", Self.message(for: error))
            Self.log("apply fail \(p.name): \(error)")
            return false
        }
    }

    private func markSynced() {
        lastSync = Date()
        UserDefaults.standard.set(lastSync, forKey: "syncLastDate")
    }

    /// 删除前先存一份完整备份（和「导出完整备份」同一种格式），删错了可以「从备份恢复」
    static func backupBeforeDelete(_ ctx: ModelContext) {
        guard let data = try? Backup.export(ctx),
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("SyncBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmmss"
        try? data.write(to: dir.appendingPathComponent("before-sync-delete_\(f.string(from: Date())).json"))
    }

    /// 对方连过来：要么只是要看我的数据（preview），要么按它那边用户的选择执行（apply）
    private func accept(_ conn: NWConnection) {
        guard let ctx = container?.mainContext else { conn.cancel(); return }
        Task {
            defer { conn.cancel() }
            var applying = false
            do {
                try await Self.ready(conn, queue: queue)
                let raw = try await Self.withTimeout(45) { try await Self.receive(conn) }
                guard let msg = try? Self.decodeMessage(raw) else {
                    // 0.37 以前的版本：直接发快照过来、指望我自动合并。现在不自动合并，提示对方更新
                    status = L("另一台设备上的汇账本版本太旧，两台都更新到 0.38 以上才能同步")
                    Self.log("accept: old protocol, ignored")
                    return
                }
                switch msg.mode {
                case "preview":
                    let mine = try SyncStore.snapshot(ctx, deviceID: deviceID, deviceName: deviceName)
                    try await Self.send(conn, try Self.encode(SyncMessage(mode: "snapshot", snapshot: mine, from: deviceName)))
                    _ = try? await Self.receiveRaw(conn, count: 1)
                case "apply":
                    applying = true
                    guard let s = msg.snapshot else { throw SyncError.badData }
                    if !(msg.deleted ?? []).isEmpty { Self.backupBeforeDelete(ctx) }
                    let n = try SyncStore.merge(s, into: ctx)
                    try await Self.send(conn, try Self.encode(SyncMessage(mode: "done", from: deviceName, changed: n)))
                    _ = try? await Self.receiveRaw(conn, count: 1)
                    let who = msg.from ?? s.deviceName
                    let entry = SyncLogEntry(date: Date(), peer: who, byMe: false, applied: msg.lines ?? [],
                                             skipped: [], deleted: msg.deleted ?? [], changed: n)
                    SyncDiff.addHistory(entry)
                    markSynced()
                    notice = entry
                    status = L("已按「%@」上的选择完成同步，本机更新了 %lld 条", who, n)
                    Self.log("accept apply ok \(who) changed=\(n)")
                    diff = nil
                    showDiff = false
                    scheduleSync(after: 1.5)
                default:
                    throw SyncError.badData
                }
            } catch {
                // 只是对方来看数据（preview）时断开的，不影响任何数据，不显示
                if applying { status = L("同步失败：%@", Self.message(for: error)) }
                Self.log("accept fail: \(error)")
            }
        }
    }

    /// 超时/被取消都说成「连接超时」，比英文的 CancellationError 好懂
    private static func message(for error: Error) -> String {
        if error is CancellationError { return SyncError.timeout.localizedDescription }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: 配对

    /// 这台设备显示配对码，等另一台输入
    func beginShowingCode() {
        cancelPairing()
        if syncKey == nil {
            UserDefaults.standard.set(Self.randomBytes(32), forKey: Self.keyKey)
        }
        var code = String(format: "%06d", Int.random(in: 0...999_999))
        #if DEBUG
        if let c = UserDefaults.standard.string(forKey: "debugPairCode") { code = c }   // 仅测试用
        #endif
        pairingCode = code
        pairingMessage = L("在另一台设备上输入这个配对码")
        do {
            let l = try NWListener(using: Self.parameters(secret: Data(code.utf8)))
            l.service = NWListener.Service(name: Self.serviceName(id: deviceID, name: deviceName), type: Self.pairType)
            l.newConnectionHandler = { [weak self] c in
                MainActor.assumeIsolated { self?.handOutKey(c) }
            }
            l.start(queue: queue)
            pairListener = l
        } catch {
            pairingMessage = L("配对失败：%@", error.localizedDescription)
        }
    }

    private func handOutKey(_ conn: NWConnection) {
        guard let key = syncKey else { conn.cancel(); return }
        Task {
            do {
                try await Self.ready(conn, queue: queue)
                try await Self.send(conn, key)
                _ = try? await Self.receiveRaw(conn, count: 1)
                conn.cancel()
                pairingDone()
            } catch {
                conn.cancel()
                pairingMessage = L("配对失败：%@", error.localizedDescription)
            }
        }
    }

    /// 输入另一台设备显示的配对码
    func pair(code: String) {
        cancelPairing()
        let code = code.filter(\.isNumber)
        guard code.count == 6 else { pairingMessage = L("配对码是 6 位数字"); return }
        pairingMessage = L("正在寻找显示配对码的设备…")
        let params = Self.parameters(secret: Data(code.utf8))
        let b = NWBrowser(for: .bonjour(type: Self.pairType, domain: nil), using: Self.browseParameters())
        var tried = Set<String>()
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for r in results {
                    guard case let .service(name, _, _, _) = r.endpoint, !tried.contains(name) else { continue }
                    tried.insert(name)
                    self.fetchKey(from: r.endpoint, params: params)
                }
            }
        }
        b.start(queue: queue)
        pairBrowser = b
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if pairBrowser === b, !isPairedJustNow {
                cancelPairing()
                pairingMessage = L("配对失败：请确认两台设备连着同一个 Wi-Fi、另一台正在显示配对码，并且配对码输入正确。")
            }
        }
    }

    private var isPairedJustNow = false

    private func fetchKey(from endpoint: NWEndpoint, params: NWParameters) {
        let conn = NWConnection(to: endpoint, using: params)
        Task {
            do {
                try await Self.ready(conn, queue: queue)
                let key = try await Self.receive(conn)
                guard key.count == 32 else { throw SyncError.badData }
                try await Self.send(conn, Data([1]))
                conn.cancel()
                UserDefaults.standard.set(key, forKey: Self.keyKey)
                pairingDone()
            } catch {
                conn.cancel()   // 配对码不对时 TLS 握手会失败，继续等其他设备
            }
        }
    }

    private func pairingDone() {
        isPairedJustNow = true
        cancelPairing()
        isPaired = true
        pairingMessage = L("配对成功")
        start()
        scheduleSync(after: 2, popup: true)
    }

    func cancelPairing() {
        pairListener?.cancel(); pairListener = nil
        pairBrowser?.cancel(); pairBrowser = nil
        pairingCode = nil
    }

    /// 取消配对：删掉同步密钥，以后不再和其他设备同步（本机数据不动）
    func unpair() {
        cancelPairing()
        stop()
        UserDefaults.standard.removeObject(forKey: Self.keyKey)
        isPaired = false
        isPairedJustNow = false
        pairingMessage = nil
        status = L("还没有配对")
    }

    // MARK: 网络工具

    enum SyncError: LocalizedError {
        case closed, badData, timeout, remote(String)
        var errorDescription: String? {
            switch self {
            case .remote(let m): m
            case .closed: L("连接断开了")
            case .badData: L("收到的数据有误")
            case .timeout: L("连接超时。请确认两台设备在同一个 Wi-Fi，另一台已打开汇账本")
            }
        }
    }

    /// 给一个等待加个上限：Network 框架的连接可能一直停在「正在连接」，没有超时就会把同步卡死
    private static func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SyncError.timeout
            }
            let r = try await group.next()!
            group.cancelAll()
            return r
        }
    }

    /// TLS-PSK：只有持有同一个密钥的设备才能完成握手
    private static func parameters(secret: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let identity = Data("HuiLedgerSync".utf8)
        let psk = Data(HMAC<SHA256>.authenticationCode(for: identity, using: SymmetricKey(data: secret)))
        let pskData = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let idData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, pskData as __DispatchData, idData as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,
                                                    tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }

    private static func browseParameters() -> NWParameters {
        let p = NWParameters()
        p.includePeerToPeer = true
        return p
    }

    /// Bonjour 服务名：「deviceID 前 12 位|设备名」
    private static func serviceName(id: String, name: String) -> String {
        String((id.prefix(12) + "|" + name).prefix(60))
    }

    private static func parse(serviceName: String) -> (String, String)? {
        let parts = serviceName.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// 自己的 deviceID 也只比前 12 位，和服务名里的对得上
    private var shortID: String { String(deviceID.prefix(12)) }

    private static func randomBytes(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }

    nonisolated private static func encode(_ m: SyncMessage) throws -> Data {
        let json = try JSONEncoder().encode(m)
        return try (json as NSData).compressed(using: .lzfse) as Data
    }

    /// 旧版本发来的是裸快照（没有 v / mode），解不出来就抛错
    nonisolated private static func decodeMessage(_ d: Data) throws -> SyncMessage {
        let json = try (d as NSData).decompressed(using: .lzfse) as Data
        let m = try JSONDecoder().decode(SyncMessage.self, from: json)
        guard m.v >= 2 else { throw SyncError.badData }
        return m
    }

    /// 等到连接可用。`.waiting` 是暂时的（比如正在等同一 Wi-Fi），要等它自己恢复，不能当成失败；
    /// 但也不能无限等，超过 10 秒就算超时。
    private static func ready(_ conn: NWConnection, queue: DispatchQueue, timeout: Double = 6) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var done = false
            let finish: (Result<Void, Error>) -> Void = { r in
                guard !done else { return }
                done = true
                switch r {
                case .success: cont.resume()
                case .failure(let e): conn.cancel(); cont.resume(throwing: e)
                }
            }
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready: finish(.success(()))
                case .failed(let e): finish(.failure(e))
                case .waiting(let e): log("连接等待中：\(e.localizedDescription)")
                case .cancelled: finish(.failure(SyncError.closed))
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(SyncError.timeout)) }
        }
    }

    /// 发送：4 字节长度 + 内容
    private static func send(_ conn: NWConnection, _ data: Data) async throws {
        var len = UInt32(data.count).bigEndian
        let packet = Data(bytes: &len, count: 4) + data
        try await withTimeout(20) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: packet, completion: .contentProcessed { e in
                    if let e { cont.resume(throwing: e) } else { cont.resume() }
                })
            }
        }
    }

    private static func receive(_ conn: NWConnection) async throws -> Data {
        let head = try await receiveRaw(conn, count: 4)
        let n = head.reduce(0) { ($0 << 8) | Int($1) }
        guard n > 0, n < 200_000_000 else { throw SyncError.badData }
        return try await receiveRaw(conn, count: n)
    }

    private static func receiveRaw(_ conn: NWConnection, count: Int) async throws -> Data {
        try await withTimeout(30) {
            var buf = Data()
            while buf.count < count {
                let chunk: Data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: count - buf.count) { data, _, isComplete, error in
                        if let error { cont.resume(throwing: error) }
                        else if let data, !data.isEmpty { cont.resume(returning: data) }
                        else if isComplete { cont.resume(throwing: SyncError.closed) }
                        else { cont.resume(returning: Data()) }
                    }
                }
                buf.append(chunk)
            }
            return buf
        }
    }
}

#if DEBUG
extension Data {
    /// 仅测试用：把十六进制字符串变成密钥
    init(hex: String) {
        var d = Data(); var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            d.append(UInt8(hex[i..<j], radix: 16) ?? 0)
            i = j
        }
        self = d
    }
}
#endif
