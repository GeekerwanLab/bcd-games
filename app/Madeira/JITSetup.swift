// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Modified by BCD on 2026-12-14 for local connection recovery.

import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

enum JITMethod: String, CaseIterable, Identifiable {
    case automatic
    case stikDebug
    case builtIn

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "自动"
        case .stikDebug: return "StikDebug"
        case .builtIn: return "内置 JIT"
        }
    }
}

/// Where Built-in StikJIT's pairing file came from.
enum JITPairingSource: String {
    /// Made by Madeira on this device (iOS 27, OnDevicePairing).
    case onDevice
    /// Imported from a file made on a computer.
    case imported
}

/// This iPhone's remote pairing file for Built-in StikJIT. It is a credential
/// for the device itself, so it lives in the Keychain (this device only, while
/// unlocked), as the Steam sign-in token does, and never in Documents, where
/// the Files app and every Windows program in Madeira could read it. Its bytes
/// go only to the bundled helper, over XPC, for one request. A copy an earlier
/// build left at Documents/StikJIT/pairingFile.plist moves into the Keychain
/// and is deleted.
enum JITPairingFileStore {
    private static let service = "MadeiraJITPairing"
    private static let account = "rppairing"
    private static let sourceKey = "madeiraJITPairingSource"

    static var isImported: Bool { (try? data()) != nil }

    /// Files stored before on-device pairing existed were all imported.
    static var source: JITPairingSource? {
        guard isImported else { return nil }
        return UserDefaults.standard.string(forKey: sourceKey).flatMap(JITPairingSource.init(rawValue:)) ?? .imported
    }

    static func data() throws -> Data {
        moveLegacyFile()
        var result: AnyObject?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ] as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty else {
            throw NSError(domain: "MadeiraJIT", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "此设备没有已保存的配对文件。"])
        }
        return data
    }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try store(try Data(contentsOf: source), source: .imported)
    }

    /// Validates an RPPairing plist and makes it the pairing file.
    static func store(_ data: Data, source: JITPairingSource) throws {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let publicKey = dictionary["public_key"] as? Data, publicKey.count == 32,
              let privateKey = dictionary["private_key"] as? Data, privateKey.count == 32,
              let identifier = dictionary["identifier"] as? String, !identifier.isEmpty else {
            throw NSError(domain: "MadeiraJIT", code: 10,
                          userInfo: [NSLocalizedDescriptionKey:
                            "此文件不是 StikDebug 远程配对文件。请使用 iloader 创建后再导入。"])
        }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(item as CFDictionary)
        var add = item
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "MadeiraJIT", code: 12,
                          userInfo: [NSLocalizedDescriptionKey:
                            "GLaDiOS 无法将配对文件保存到钥匙串（错误 \(status)）。请确认设备已解锁后重试。"])
        }
        UserDefaults.standard.set(source.rawValue, forKey: sourceKey)
    }

    /// Documents/StikJIT/pairingFile.plist, where builds before the Keychain kept it.
    private static var legacyFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT", isDirectory: true)
    }

    private static func moveLegacyFile() {
        let manager = FileManager.default
        let file = legacyFolder.appendingPathComponent("pairingFile.plist")
        guard manager.fileExists(atPath: file.path), let data = try? Data(contentsOf: file) else { return }
        let kept = UserDefaults.standard.string(forKey: sourceKey).flatMap(JITPairingSource.init(rawValue:)) ?? .imported
        // Deleted only once the Keychain holds it (a locked device keeps it for later).
        if (try? store(data, source: kept)) != nil {
            try? manager.removeItem(at: file)
            if (try? manager.contentsOfDirectory(atPath: legacyFolder.path))?.isEmpty == true {
                try? manager.removeItem(at: legacyFolder)
            }
            LogStore.shared.log("[jit] pairing file moved from Documents into the Keychain")
        }
    }
}

@MainActor
final class JITCoordinator: ObservableObject {
    static let shared = JITCoordinator()

    enum CoordinatorError: LocalizedError {
        case setupRequired(String)
        case pairingMissing
        case scriptMissing

        var errorDescription: String? {
            switch self {
            case .setupRequired(let message): return message
            case .pairingMissing: return "此设备尚未配对。请先配对或导入配对文件。"
            case .scriptMissing: return "此版本的 GLaDiOS 缺少 JIT 脚本。请重新安装 GLaDiOS 以恢复。"
            }
        }
    }

    /// Why the built-in helper could not reach this device, read from its error.
    enum ConnectionProblem: Equatable {
        /// The helper could not reach this device over its local connection.
        case vpn
        /// The device closed the connection, usually because it no longer accepts this
        /// pairing (every new pairing replaces the last).
        case pairing

        init?(helperMessage: String) {
            let text = helperMessage.lowercased()
            let has = { (needles: [String]) in needles.contains(where: text.contains) }
            if has(["connectionreset", "connection reset", "device refused connection"]) {
                self = .pairing
            } else if has(["connectionrefused", "connection refused", "timedout", "timed out",
                           "networkunreachable", "network unreachable", "hostunreachable", "host unreachable", "no route"]) {
                self = .vpn
            } else {
                return nil
            }
        }

        var message: String {
            switch self {
            case .vpn:
                return "尚未连通本机 JIT 通道。请打开 Wi-Fi，前往「设置 › JIT 与 VPN」检查本地连接，然后重试。"
            case .pairing:
                return "此设备已断开连接。请先检查本地连接，如果设备仍拒绝配对，请重新配对。"
            }
        }
    }

    @Published var method: JITMethod {
        didSet { UserDefaults.standard.set(method.rawValue, forKey: "madeiraJITMethod") }
    }
    @Published private(set) var connectionProblem: ConnectionProblem?
    @Published var showSetup = false
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var txmPresent: Bool?
    @Published private(set) var pairingImported = JITPairingFileStore.isImported
    @Published private(set) var pairingSource = JITPairingFileStore.source

    private init() {
        method = UserDefaults.standard.string(forKey: "madeiraJITMethod")
            .flatMap(JITMethod.init(rawValue:)) ?? .automatic
    }

    /// Round 660 (M138, owner 2026-11-15): with StikDebug installed, Automatic still takes BCD's own helper when this device is paired with
    /// it and the helper runs here. In testers' logs 8 of 109 StikDebug pool requests were never answered (7.3 %, six of them on a fresh
    /// attach) and none of 248 built-in ones; both go through the same LocalDevVPN. env.MADEIRA_JIT_AUTO_BUILTIN = 0 restores the order
    /// before (StikDebug whenever it is installed).
    static var automaticPrefersBuiltIn: Bool { MadeiraConfig.flag("MADEIRA_JIT_AUTO_BUILTIN") }

    var resolvedMethod: JITMethod {
        guard method == .automatic else { return method }
        guard StikJITHelper.isAvailable else { return .builtIn }
        return automaticTakesBuiltIn ? .builtIn : .stikDebug
    }

    /// Automatic with StikDebug installed takes the built-in helper (round 660, M138).
    var automaticTakesBuiltIn: Bool {
        Self.automaticPrefersBuiltIn && pairingImported && MadeiraBuiltInJIT.isAvailable
    }

    /// The method that attached the debugger through BCD in this app run; nil when none did (StikDebug started BCD with JIT on, say).
    private(set) var attachedMethod: JITMethod?

    /// The method the pool requests of this start go to (their log fields and the caption rule): the one that attached through BCD, else
    /// the order before round 660, since an attach BCD did not make is StikDebug's whenever it is installed.
    var requestMethod: JITMethod {
        if let attachedMethod { return attachedMethod }
        if method != .automatic { return method }
        return StikJITHelper.isAvailable ? .stikDebug : .builtIn
    }

    var automaticDescription: String {
        if StikJITHelper.isAvailable {
            return automaticTakesBuiltIn
                ? "已找到 StikDebug。由于此设备已与 GLaDiOS 配对，将使用内置辅助进程启用 JIT。"
                : "已找到 StikDebug，将打开它以启用 JIT。"
        }
        return "未找到 StikDebug，将使用内置辅助进程启用 JIT。"
    }

    func refreshPairingStatus() {
        pairingImported = JITPairingFileStore.isImported
        pairingSource = JITPairingFileStore.source
    }

    func enable(forPlay: Bool = false, completion: @escaping (Result<Void, Error>) -> Void) {
        guard SigningStatus.current.debuggable else {
            completion(.failure(NSError(
                domain: "MadeiraJIT", code: 11,
                userInfo: [NSLocalizedDescriptionKey: SigningStatus.notDebuggableMessage])))
            return
        }
        if StikJITHelper.ready {
            completion(.success(()))
            return
        }
        error = nil
        status = nil
        connectionProblem = nil
        if DeckJITNetwork.shared.managesPlay {
            let transport = DeckJITNetwork.shared
            busy = true
            status = "正在连接本机 JIT 通道…"
            transport.prepare(forPlay ? .play : .manual, then: {
                self.busy = false
                self.enableResolved(loopbackAnswered: true) { result in
                    switch result {
                    case .success:
                        transport.attached(forPlay:forPlay)
                        completion(result)
                    case .failure:
                        transport.finish(reason: "jit.failed") { _ in completion(result) }
                    }
                }
            }, stopped: { message in
                self.busy = false
                self.status = nil
                self.error = message
                self.connectionProblem = .vpn
                completion(.failure(NSError(domain: "GLaDiOSVPN", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])))
            })
            return
        }
        ensureLoopback(then: { [weak self] restoreOnFailure, loopbackAnswered in
            self?.enableResolved(loopbackAnswered: loopbackAnswered) { result in
                // Nothing will hold the network open now: put back what the shortcut changed.
                if restoreOnFailure, case .failure = result {
                    JITNetworkShortcut.shared.restoreIfNeeded {}
                }
                completion(result)
            }
        }, stopped: { [weak self] message in
            // The shortcut itself failed: say so (no connect action, which would only run
            // it again), skip a JIT attempt that cannot reach the device, and put back
            // whatever it changed before it stopped.
            self?.status = nil
            self?.error = message
            JITNetworkShortcut.shared.restoreIfNeeded {}
            completion(.failure(NSError(domain: "MadeiraJIT", code: 14,
                                        userInfo: [NSLocalizedDescriptionKey: message])))
        })
    }

    /// LocalDevVPN's loopback first (milliseconds when it already works). When it does
    /// not answer and the Madeira JIT shortcut is on, the shortcut turns Cellular Data
    /// off without Wi-Fi and connects LocalDevVPN, and the loopback is checked again
    /// while the VPN settles. Either way JIT is then attempted, so a failure still gets
    /// the usual explanation. Pass whether the shortcut ran and this attempt's probe result.
    private func ensureLoopback(then proceed: @escaping (Bool, Bool) -> Void, stopped: @escaping (String) -> Void) {
        let vpnWasUp = LoopbackProbe.vpnInterfaceUp
        let ownWG = WireGuardLoopback.shared.ensure()
        let finishProbe: (LoopbackProbe.Result) -> Void = { [weak self] probe in
            LogStore.shared.log(String(format: "[jit-loopback] %@ in %.0f ms (vpn-interface=%d, wg-loopback=%d, %@)",
                                       probe.reachable ? "reachable" : "unreachable", probe.milliseconds,
                                       vpnWasUp ? 1 : 0, ownWG ? 1 : 0, probe.detail))
            guard let self else { return }
            guard !probe.reachable, JITNetworkShortcut.shared.canStart else { proceed(false, probe.reachable); return }
            status = "正在启动 JIT 快捷指令…"
            JITNetworkShortcut.shared.start { [weak self] outcome in
                if case .failed(let why) = outcome {
                    stopped("JIT 快捷指令未完成就停止了（\(why)）。请在“快捷指令”应用中检查步骤后重试。")
                    return
                }
                // LocalDevVPN's Connect returns before its tunnel routes (about 5 s
                // on the 18 Pro): go on the moment lockdownd answers.
                self?.status = "正在连接 LocalDevVPN…"
                let waitStart = CFAbsoluteTimeGetCurrent()
                LoopbackProbe.waitUntilReachable(within: 15) { probe in
                    LogStore.shared.log(String(format: "[jit-loopback] after the shortcut: %@ after %.1f s (vpn-interface=%d, %@)",
                                               probe.reachable ? "reachable" : "unreachable",
                                               CFAbsoluteTimeGetCurrent() - waitStart,
                                               LoopbackProbe.vpnInterfaceUp ? 1 : 0, probe.detail))
                    proceed(true, probe.reachable)
                }
            }
        }
        LoopbackProbe.check { probe in
            // A newly brought-up WireGuard utun interface can take several seconds before
            // lockdownd binds it and the first Noise handshake completes.
            if !probe.reachable, WireGuardLoopback.shared.enabled, LoopbackProbe.vpnInterfaceUp {
                LoopbackProbe.waitUntilReachable(within: 8.0) { settled in finishProbe(settled) }
            } else {
                finishProbe(probe)
            }
        }
    }

    /// JIT setup's connect action with the Madeira JIT shortcut on: the shortcut connects
    /// LocalDevVPN (turning Cellular Data off without Wi-Fi); then the loopback is checked.
    func connectWithShortcut() {
        guard JITNetworkShortcut.shared.canStart else {
            error = "此 JIT 快捷指令需要受支持的安装方式和 LocalDevVPN。请在「设置 › JIT 与 VPN」中检查本地连接。"
            return
        }
        busy = true
        error = nil
        status = "正在启动 JIT 快捷指令…"
        JITNetworkShortcut.shared.start { [weak self] outcome in
            if case .failed(let why) = outcome {
                self?.busy = false
                self?.status = nil
                self?.error = "无法运行 JIT 快捷指令（\(why)）。"
                return
            }
            LoopbackProbe.waitUntilReachable(within: 15) { [weak self] probe in
                self?.busy = false
                if probe.reachable {
                    self?.connectionProblem = nil
                    self?.status = "此设备已通过 LocalDevVPN 响应。"
                } else {
                    self?.status = nil
                    self?.error = ConnectionProblem.vpn.message
                }
            }
        }
    }

    private func enableResolved(loopbackAnswered: Bool, _ completion: @escaping (Result<Void, Error>) -> Void) {
        switch resolvedMethod {
        case .automatic:
            assertionFailure("Automatic must resolve to a concrete JIT method")
        case .stikDebug:
            enableStikDebug(completion: completion)
        case .builtIn:
            // Round 660 (M138): when Automatic took the helper over an installed StikDebug, a pairing this device no longer accepts (or
            // one that is gone) falls back to StikDebug in the same attempt, with its own pairing; a connection problem does not, since
            // StikDebug goes through the same LocalDevVPN.
            let stikDebugBehind = method == .automatic && StikJITHelper.isAvailable
            guard JITPairingFileStore.isImported else {
                if stikDebugBehind { fallBackToStikDebug("the pairing file is gone", completion: completion); return }
                let message = "内置 StikJIT 尚未配对。请配对此设备或导入配对文件。"
                error = message
                showSetup = true
                completion(.failure(CoordinatorError.setupRequired(message)))
                return
            }
            if !loopbackAnswered, !LoopbackProbe.vpnInterfaceUp, getenv("LC_HOME_PATH") == nil,
               !WireGuardLoopback.shared.enabled {
                connectionProblem = .vpn
                let message = ConnectionProblem.vpn.message
                status = nil
                error = message
                completion(.failure(NSError(domain:"GLaDiOSVPN",code:2,
                    userInfo:[NSLocalizedDescriptionKey:message])))
                return
            }
            enableBuiltIn(loopbackAnswered: loopbackAnswered) { [weak self] result in
                guard let self, stikDebugBehind, case .failure(let failure) = result, pairingRefused(failure) else {
                    completion(result)
                    return
                }
                fallBackToStikDebug(failure.localizedDescription, completion: completion)
            }
        }
    }

    private func enableStikDebug(completion: @escaping (Result<Void, Error>) -> Void) {
        guard StikJITHelper.isAvailable else {
            let message = "找不到 StikDebug。请安装 StikDebug，或将方式切换为“内置 StikJIT”。"
            error = message
            showSetup = true
            completion(.failure(CoordinatorError.setupRequired(message)))
            return
        }
        busy = true
        status = WireGuardLoopback.shared.enabled && MadeiraBuiltInJIT.isAvailable
            ? "正在为 StikDebug 启动 WireGuard 中继…"
            : "正在附加 StikDebug…"
        WireGuardLoopback.shared.startRelayForExternalDebugger { [weak self] in
            self?.status = "正在附加 StikDebug…"
            StikJITHelper.enableJIT { [weak self] result in
                Task { @MainActor in
                    WireGuardLoopback.shared.endRelayBackgroundTask()
                    if case .failure = result {
                        WireGuardLoopback.shared.stopRelay()
                    }
                    self?.busy = false
                    self?.status = (try? result.get()).map { _ in "StikDebug 已附加。" }
                    if case .failure(let failure) = result { self?.error = failure.localizedDescription }
                    if case .success = result { self?.attachedMethod = .stikDebug }
                    completion(result)
                }
            }
        }
    }

    /// The built-in helper's failure was this device refusing (or missing) BCD's pairing, not the connection.
    private func pairingRefused(_ failure: Error) -> Bool {
        if case CoordinatorError.pairingMissing = failure { return true }
        return connectionProblem == .pairing
    }

    private func fallBackToStikDebug(_ why: String, completion: @escaping (Result<Void, Error>) -> Void) {
        LogStore.shared.log("[jit] Automatic: the built-in helper could not use this device's pairing (\(why)); StikDebug attaches instead")
        error = nil
        connectionProblem = nil
        enableStikDebug(completion: completion)
    }

    func importPairingFile(_ source: URL) {
        do {
            try JITPairingFileStore.importFile(from: source)
            OnDevicePairing.shared.cancel()
            refreshPairingStatus()
            status = "配对文件已保存。"
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// OnDevicePairing finished: its file becomes the pairing file and Built-in StikJIT the method.
    func storeOnDevicePairing(_ data: Data) throws {
        try JITPairingFileStore.store(data, source: .onDevice)
        refreshPairingStatus()
        method = .builtIn
        status = "此设备已与 GLaDiOS 配对。"
        error = nil
    }

    /// One-shot "use built-in" must not alter the selected JIT provider.
    func explicitBuiltIn() {
        guard !busy, !StikJITHelper.ready else {return}
        let network=DeckJITNetwork.shared
        guard network.managesBuiltIn, SigningStatus.current.debuggable else {
            if !SigningStatus.current.debuggable { error=SigningStatus.notDebuggableMessage;return }
            enableBuiltIn()
            return
        }
        busy=true
        error=nil
        connectionProblem=nil
        status="正在连接本机 VPN…"
        network.prepare(.manual,then:{
            self.enableBuiltIn(loopbackAnswered:true) { result in
                self.busy=false
                switch result {
                case .success:network.attached(forPlay:false)
                case .failure:network.finish(reason:"manual.failed")
                }
            }
        }, stopped: self.connectionStopped)
    }

    private func connectionStopped(_ message:String) {
        busy=false
        status=nil
        error=message
        connectionProblem = .vpn
    }

    func prepareBuiltIn() {
        guard SigningStatus.current.debuggable else {
            error = SigningStatus.notDebuggableMessage
            return
        }
        guard MadeiraBuiltInJIT.isAvailable else {
            error = MadeiraBuiltInJIT.unavailableReason
            return
        }
        guard let pairing = try? JITPairingFileStore.data() else {
            error = CoordinatorError.pairingMissing.localizedDescription
            return
        }
        busy = true
        error = nil
        connectionProblem = nil
        let network=DeckJITNetwork.shared
        if network.managesBuiltIn, !network.connected, !StikJITHelper.ready, !LoopbackProbe.vpnInterfaceUp {
            status="正在为配置检查连接本机 VPN…"
            network.prepare(.check,then:{
                self.checkDevice(pairing:pairing,release:true)
            },stopped:self.connectionStopped)
            return
        }
        checkDevice(pairing:pairing,release:false)
    }

    private func checkDevice(pairing:Data,release:Bool) {
        status = "正在检查设备连接并准备开发者磁盘映像…"
        _ = WireGuardLoopback.shared.ensure()
        MadeiraBuiltInJIT.send(.prepare(pairingData: pairing)) { [weak self] result in
            if release { DeckJITNetwork.shared.finish(reason:"check.finished") }
            guard let self else { return }
            busy = false
            switch result {
            case .success(let response):
                txmPresent = response.txmPresent
                status = response.success ? "设备连接和开发者磁盘映像已就绪。" : nil
                error = response.success ? nil : helperFailure(response.message)
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    func enableBuiltIn(loopbackAnswered: Bool? = nil, completion: @escaping (Result<Void, Error>) -> Void = { _ in }) {
        guard MadeiraBuiltInJIT.isAvailable else {
            let failure = NSError(
                domain: "MadeiraJIT", code: 12,
                userInfo: [NSLocalizedDescriptionKey:
                    MadeiraBuiltInJIT.unavailableReason ?? "此设备无法使用内置 JIT。"])
            error = failure.localizedDescription
            completion(.failure(failure))
            return
        }
        guard let pairing = try? JITPairingFileStore.data() else {
            error = CoordinatorError.pairingMissing.localizedDescription
            completion(.failure(CoordinatorError.pairingMissing))
            return
        }
        guard let script = StikJITHelper.scriptData else {
            error = CoordinatorError.scriptMissing.localizedDescription
            completion(.failure(CoordinatorError.scriptMissing))
            return
        }

        busy = true
        error = nil
        connectionProblem = nil
        status = "正在启动 GLaDiOS 的 JIT 辅助进程…"
        var readinessTimer: Timer?
        var readinessFinished = false
        var enableRequest = MadeiraJITRequest.enable(targetPID: getpid(), pairingData: pairing,
                                                     scriptBase64: script.base64EncodedString())
        // Attaching the debugger suspends all main-app threads: hand off the WireGuard loopback
        // socket to the helper only when spawning a fresh helper (not when joining an active Enable).
        let handedOffWG = !MadeiraBuiltInJIT.willJoinEnable ? WireGuardLoopback.shared.handOff() : nil
        enableRequest.wgPeer = handedOffWG
        MadeiraBuiltInJIT.send(
            enableRequest,
            started: { [weak self] in
                self?.status = "JIT 辅助进程正在附加到 GLaDiOS…"
                readinessTimer = StikJITHelper.waitForDebugger { [weak self] result in
                    guard !readinessFinished else { return }
                    readinessFinished = true
                    self?.busy = false
                    switch result {
                    case .success:
                        self?.status = "内置辅助进程已附加。"
                        self?.error = nil
                        self?.attachedMethod = .builtIn
                    case .failure(let failure):
                        self?.error = failure.localizedDescription
                    }
                    completion(result)
                }
            },
            completion: { [weak self] result in
                if handedOffWG != nil {
                    WireGuardLoopback.shared.reclaimAfterHelper()
                }
                switch result {
                case .success(let response):
                    self?.txmPresent = response.txmPresent
                    LogStore.shared.log("[jit-built-in] \(response.message)",
                                        level: response.success ? .success : .error)
                    if !response.success && !readinessFinished, let self {
                        readinessFinished = true
                        readinessTimer?.invalidate()
                        busy = false
                        let message = helperFailure(response.message, loopbackAnswered: loopbackAnswered)
                        error = message
                        completion(.failure(NSError(
                            domain: "MadeiraJIT", code: 13,
                            userInfo: [NSLocalizedDescriptionKey: message])))
                    }
                case .failure(let failure):
                    if !readinessFinished {
                        readinessFinished = true
                        readinessTimer?.invalidate()
                        self?.busy = false
                        self?.error = failure.localizedDescription
                        completion(.failure(failure))
                    }
                }
            })
    }

    /// The helper's failure as shown: a connection problem gets its plain explanation
    /// (the helper's own message is already in the log).
    private func helperFailure(_ message: String, loopbackAnswered: Bool? = nil) -> String {
        connectionProblem = ConnectionProblem(helperMessage: message) ?? (loopbackAnswered == false ? .vpn : nil)
        return connectionProblem?.message ?? message
    }

    func resetDDI() {
        busy = true
        error = nil
        status = "正在清除缓存的开发者磁盘映像…"
        MadeiraBuiltInJIT.send(.resetDDI) { [weak self] result in
            self?.busy = false
            switch result {
            case .success(let response):
                self?.status = response.success ? "已清除开发者磁盘映像缓存。" : nil
                self?.error = response.success ? nil : response.message
            case .failure(let failure):
                self?.error = failure.localizedDescription
            }
        }
    }
}

/// Connect an existing LocalDevVPN installation or show Apple's redownload instructions.
enum LocalDevVPN {
    static let redownloadHelp = URL(string: "https://support.apple.com/en-us/102417")!
    /// `enable` connects the VPN; `scheme` has LocalDevVPN return to Madeira a second later.
    static let connect = URL(string: "localdevvpn://enable?scheme=bcd")!

    static var isInstalled: Bool { UIApplication.shared.canOpenURL(URL(string: "localdevvpn://")!) }
    static var actionTitle: String { isInstalled ? "连接 LocalDevVPN" : "重新下载帮助" }

    static func open() {
        let installed = isInstalled
        LogStore.shared.log("[jit] LocalDevVPN \(installed ? "connect" : "redownload-help")")
        UIApplication.shared.open(installed ? connect : redownloadHelp)
    }
}

/// The fix a JIT connection problem offers: pair again (rejected pairing) and LocalDevVPN.
/// With the Madeira JIT shortcut on, LocalDevVPN is connected by the shortcut, never by
/// its link: `retry` enables JIT again (which runs the shortcut when the loopback does not
/// answer); without it the shortcut runs on its own.
@MainActor func jitConnectionActions(_ problem: JITCoordinator.ConnectionProblem,
                                     retry: (() -> Void)? = nil,
                                     then dismiss: @escaping () -> Void = {}) -> some View {
    Group {
        if problem == .pairing {
            Button(OnDevicePairing.isSupported ? "重新配对" : "打开 JIT 设置") {
                dismiss()
                if OnDevicePairing.isSupported { OnDevicePairing.shared.start() }
                JITCoordinator.shared.showSetup = true
            }
        }
        if problem != .pairing && DeckJITNetwork.shared.embedded {
            let link = DeckJITNetwork.shared
            if !link.conflict && !link.busy && !link.connected {
                Button(link.configured ? "连接 VPN 并重试" : "允许 VPN 并重试") {
                    dismiss()
                    if link.managesPlay, let retry {retry()}
                    else {link.manual(true,then:retry)}
                }
            }
            Button("查看 JIT 设置") { dismiss(); JITCoordinator.shared.showSetup = true }
        } else if problem != .pairing && JITNetworkShortcut.shared.canStart {
            Button("运行 JIT 快捷指令") {
                dismiss()
                if let retry { retry() } else { JITCoordinator.shared.connectWithShortcut() }
            }
        } else if problem != .pairing && !LocalDevVPN.isInstalled {
            Button("查看 JIT 设置") { dismiss(); JITCoordinator.shared.showSetup = true }
        } else if problem != .pairing {
            Button(LocalDevVPN.actionTitle) { dismiss(); LocalDevVPN.open() }
        }
    }
}
