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
/// - 同步：发起方先发自己的全部数据（压缩后的 JSON），对方合并后回传自己的全部数据，发起方再合并。
///   两台设备都开着时，deviceID 小的一方负责发起，避免同时互连。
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

    private var syncKey: Data? { UserDefaults.standard.data(forKey: Self.keyKey) }

    // MARK: 启动 / 停止

    func configure(container: ModelContainer) {
        self.container = container
        start()
        #if DEBUG
        // 仅测试用：-debugShowCode YES 启动即显示配对码；-debugPairWith 123456 启动即输入配对码
        if UserDefaults.standard.bool(forKey: "debugShowCode") { beginShowingCode() }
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
        if found.isEmpty {
            if !syncing { status = L("正在寻找同一 Wi-Fi 下的设备…") }
        } else if isNew {
            scheduleSync(after: 1)
        }
    }

    // MARK: 同步

    /// 稍后同步一次（短时间内多次调用只同步一次）
    func scheduleSync(after seconds: Double) {
        guard isPaired else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.syncNow(manual: false)
        }
    }

    /// 和所有找到的设备同步。自动触发时只由 deviceID 较小的一方发起；手动点按钮时总是发起。
    func syncNow(manual: Bool = true) async {
        guard let key = syncKey, let ctx = container?.mainContext, !syncing else { return }
        let targets = manual ? peers : peers.filter { shortID < $0.id }
        guard !targets.isEmpty else {
            if manual { status = peers.isEmpty ? L("没有找到其他设备。请确认两台设备连着同一个 Wi-Fi，并且都打开了汇账本。") : status }
            return
        }
        syncing = true
        defer { syncing = false }
        for p in targets {
            status = L("正在和「%@」同步…", p.name)
            do {
                let conn = NWConnection(to: p.endpoint, using: Self.parameters(secret: key))
                try await Self.ready(conn, queue: queue)
                defer { conn.cancel() }
                let mine = try SyncStore.snapshot(ctx, deviceID: deviceID, deviceName: deviceName)
                try await Self.send(conn, try Self.encode(mine))
                let theirs = try Self.decode(try await Self.receive(conn))
                try? await Self.send(conn, Data([1]))   // 告诉对方收到了
                let n = try SyncStore.merge(theirs, into: ctx)
                finished(with: p.name, changed: n)
            } catch {
                status = L("和「%@」同步失败：%@", p.name, error.localizedDescription)
            }
        }
    }

    /// 对方发起的同步：收下对方数据 → 合并 → 回传自己的数据
    private func accept(_ conn: NWConnection) {
        guard let ctx = container?.mainContext else { conn.cancel(); return }
        Task {
            defer { conn.cancel() }
            do {
                try await Self.ready(conn, queue: queue)
                let theirs = try Self.decode(try await Self.receive(conn))
                let n = try SyncStore.merge(theirs, into: ctx)
                let mine = try SyncStore.snapshot(ctx, deviceID: deviceID, deviceName: deviceName)
                try await Self.send(conn, try Self.encode(mine))
                // 等对方收完再断开
                _ = try? await Self.receiveRaw(conn, count: 1)
                finished(with: theirs.deviceName, changed: n)
            } catch {
                status = L("同步失败：%@", error.localizedDescription)
            }
        }
    }

    private func finished(with name: String, changed: Int) {
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(now, forKey: "syncLastDate")
        status = changed > 0 ? L("已和「%@」同步，更新了 %lld 条", name, changed) : L("已和「%@」同步，数据一致", name)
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
        scheduleSync(after: 2)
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
        case closed, badData
        var errorDescription: String? {
            switch self {
            case .closed: L("连接断开了")
            case .badData: L("收到的数据有误")
            }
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

    private static func encode(_ s: SyncSnapshot) throws -> Data {
        let json = try JSONEncoder().encode(s)
        return try (json as NSData).compressed(using: .lzfse) as Data
    }

    private static func decode(_ d: Data) throws -> SyncSnapshot {
        let json = try (d as NSData).decompressed(using: .lzfse) as Data
        return try JSONDecoder().decode(SyncSnapshot.self, from: json)
    }

    private static func ready(_ conn: NWConnection, queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var done = false
            conn.stateUpdateHandler = { s in
                guard !done else { return }
                switch s {
                case .ready: done = true; cont.resume()
                case .failed(let e), .waiting(let e): done = true; conn.cancel(); cont.resume(throwing: e)
                case .cancelled: done = true; cont.resume(throwing: SyncError.closed)
                default: break
                }
            }
            conn.start(queue: queue)
        }
    }

    /// 发送：4 字节长度 + 内容
    private static func send(_ conn: NWConnection, _ data: Data) async throws {
        var len = UInt32(data.count).bigEndian
        let packet = Data(bytes: &len, count: 4) + data
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: packet, completion: .contentProcessed { e in
                if let e { cont.resume(throwing: e) } else { cont.resume() }
            })
        }
    }

    private static func receive(_ conn: NWConnection) async throws -> Data {
        let head = try await receiveRaw(conn, count: 4)
        let n = head.reduce(0) { ($0 << 8) | Int($1) }
        guard n > 0, n < 200_000_000 else { throw SyncError.badData }
        return try await receiveRaw(conn, count: n)
    }

    private static func receiveRaw(_ conn: NWConnection, count: Int) async throws -> Data {
        var buf = Data()
        while buf.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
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
