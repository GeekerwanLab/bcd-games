// SPDX-License-Identifier: GPL-3.0-only
#if !BCD_PREVIEW
import SwiftUI
import NetworkExtension

enum DeckVPNError: Error, LocalizedError {
    case unavailable, busy, conflict, unreachable, stillConnected, interrupted, configuration, duplicate, foreground, cellular, shortcuts
    var errorDescription: String? {
        switch self {
        case .shortcuts: return "请检查\(DeckVPNPlan.shortcutPair())快捷指令，确认都指向本机环回配置。"
        case .unavailable: return "未找到 LocalDevVPN。请安装后重试，或在「设置 › JIT 与 VPN」选择其他连接方式。"
        case .busy: return "本地连接正在切换，请稍后再试。"
        case .conflict: return "检测到已有 VPN 连接。请先断开它，GLaDiOS 会保留原有配置。"
        case .unreachable: return "本机 JIT 通道未就绪。请检查 Wi-Fi 及本地网络权限，再点「开始游戏」。"
        case .stillConnected: return "尚未确认 VPN 已断开。请在「设置 › JIT 与 VPN」或系统设置中检查连接。"
        case .interrupted: return "本地连接已中断。请检查系统 VPN 设置后重试。"
        case .configuration: return "未能启用 GLaDiOS JIT。请允许添加 VPN 配置，并确认应用签名包含网络扩展权限。"
        case .duplicate: return "发现多个 GLaDiOS JIT 配置。请在系统 VPN 设置中保留一个，其他 VPN 无需改动。"
        case .foreground: return "请返回 GLaDiOS 后重新开始游戏。"
        case .cellular: return "请先连接 Wi-Fi 再启动 JIT。GLaDiOS 不会替你关闭蜂窝数据。"
        }
    }
}

/// The host's transaction spans transport setup, JIT attachment and pool
/// allocation. Only the launch worker can cross the detach/Steam barrier.
@MainActor final class DeckJITNetwork: ObservableObject {
    static let shared = DeckJITNetwork()
    private static let setting = "iDeck.JIT.automatic.v1"
    private static let pending = "iDeck.JIT.external.deadline"
    private static let diagnostics = Bundle.main.object(forInfoDictionaryKey: "IDeckJITDiagnostics") as? Bool == true
    private let tunnel = DeckTunnel()
    private let hasTunnel = DeckTunnel.available
    private static let wireGuardSetting = DeckVPNPlan.automaticKey
    @Published private var allowWireGuard = UserDefaults.standard.bool(forKey:wireGuardSetting)
    @Published private var allowDefault: Bool
    private var pinnedWireGuard: Bool?
    var embedded: Bool { hasTunnel && !usesWireGuard }
    var automatic: Bool { usesWireGuard ? allowWireGuard : allowDefault }
    @Published private(set) var configured = false
    @Published private(set) var connected = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var notice: String?
    @Published private(set) var conflict = false
    enum Phase: String {
        case idle = "", saving = "等待允许添加 VPN 配置", starting = "正在连接本机", attaching = "正在开启 JIT"
        case mapping = "正在准备游戏代码区", stopping = "正在断开 VPN"
    }
    private var lease = false
    private var manualAttachment = false
    private var booted = false
    static func bootIfNeeded() {
        // No framework loading, file logging or route discovery on ordinary cold starts.
        if diagnostics || UserDefaults.standard.double(forKey:pending) > Date().timeIntervalSince1970 {
            shared.boot()
        }
    }
    private var callback = false
    private var leftApp = false
    private var exchangeActive = false
    private var finishers: [(Bool) -> Void] = []
    private var generation = 0
    var busy: Bool { phase != .idle }
    private var shortcutFailed = false
    var available: Bool { embedded || usesWireGuard || LocalDevVPN.isInstalled }
    var usesWireGuard: Bool { pinnedWireGuard ?? WireGuardLoopback.shared.enabled }
    private var selectedRoute: DeckVPNPlan.Route {
        if usesWireGuard, let route = LoopbackProbe.route() {
            guard route.isVPN else { return route.interface == "?" ? .unknown : .direct }
            return route.address == "10.7.0.10" ? .local : .otherVPN
        }
        return Self.route
    }
    var managesBuiltIn: Bool {
        DeckVPNPlan.managesPlay(enabled:automatic, installed:available,
            builtIn:true, paired:JITPairingFileStore.isImported, wireGuard:usesWireGuard,
            inContainer:getenv("LC_HOME_PATH") != nil, shortcuts:allowWireGuard)
    }
    var managesPlay: Bool {
        JITCoordinator.shared.resolvedMethod == .builtIn && managesBuiltIn
    }
    private init() {
        let standard = UserDefaults.standard
        allowDefault = standard.object(forKey: Self.setting) as? Bool ??
            (Bundle.main.object(forInfoDictionaryKey: "IDeckAutoJITDefault") as? Bool == true)
    }

    static var route: DeckVPNPlan.Route {
        guard let raw = LoopbackProbe.route() else { return .unknown }
        return .classify(isVPN:raw.isVPN, address:raw.address, identified:raw.interface != "?")
    }
    static func assertUnoccupied() throws {
        guard route != .otherVPN, route != .local else { throw DeckVPNError.conflict }
    }
    static func probe() async -> Bool {
        await withCheckedContinuation { result in
            LoopbackProbe.check(timeout: 0.35) { probe in result.resume(returning: probe.reachable) }
        }
    }
    /// Bounded local diagnostics. Only transition names and numeric error
    /// codes, never pairing records, addresses, credentials or game names.
    static func record(_ event: String) {
        LogStore.shared.log("[ideck-jit] " + event)
        guard diagnostics else { return }
        guard let file = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("iDeckJIT.log") else { return }
        let line = "\(Int(Date().timeIntervalSince1970 * 1000)) \(event)\n"
        let old = (try? Data(contentsOf:file)) ?? Data()
        let data = old.count > 8192 ? Data(old.suffix(4096).drop(while: { $0 != 10 })) : old
        try? (data + Data(line.utf8)).write(to:file,options:.atomic)
    }

    func setAutomatic(_ value: Bool) {
        guard !busy else { return }
        if usesWireGuard { allowWireGuard = value }
        else { allowDefault = value }
        UserDefaults.standard.set(value,forKey:usesWireGuard ? Self.wireGuardSetting : Self.setting)
        notice = nil
        Self.record(value ? "automatic.on" : "automatic.off")
    }

    func boot() {
        guard !booted else { return }
        booted = true
        Self.record(embedded ? "boot.native" : "boot.standard")
        if embedded {
            // Most launches do no preferences I/O with the VPN manager.
            // A previous process can leave a live tunnel only within its lease.
            let deadline = UserDefaults.standard.double(forKey: Self.pending)
            guard deadline > Date().timeIntervalSince1970 else { return }
            // Only the fixed-lifetime, independently owned GLaDiOS profile
            // may be reclaimed here. Never start a tunnel on application open.
            Task {
                do {
                    try await tunnel.load()
                    guard !busy else { return }
                    configured = tunnel.manager != nil
                    update()
                    if tunnel.link.active && !StikJITHelper.ready && automatic {
                        Self.record("recover.native")
                        manual(false)
                    } else if !tunnel.link.active {
                        UserDefaults.standard.removeObject(forKey:Self.pending)
                    }
                } catch { Self.record("config.read.failed") }
            }
        } else {
            let deadline = UserDefaults.standard.double(forKey:Self.pending)
            guard deadline > Date().timeIntervalSince1970 else { return }
            update()
            if deadline > Date().timeIntervalSince1970, connected, automatic {
                Self.record("recover.external")
                manual(false)
            } else { UserDefaults.standard.removeObject(forKey:Self.pending) }
        }
    }

    private func update() {
        let route = selectedRoute
        if embedded {
            configured = tunnel.manager != nil
            connected = tunnel.link.active
        } else {
            connected = route == .local
            configured = available
        }
        conflict = route == .otherVPN || (embedded && route == .local && !connected)
        if !connected { manualAttachment = false }
    }
    func refresh() {
        guard !busy else { return }
        update()
        guard embedded else { return }
        let ticket = generation
        Task {
            do {
                try await tunnel.load()
                if ticket == generation && !busy { update() }
            } catch {
                if ticket == generation && !busy { report(error) }
            }
        }
    }
    func enteredBackground() {
        if exchangeActive { leftApp = true }
    }
    func active() {
        if exchangeActive, leftApp { callback = true }
    }
    func changed() {
        if !busy { update() }
    }
    func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == DeckVPNPlan.callback else { return false }
        // No unsolicited URL can start a tunnel, run a game or authorize JIT.
        if exchangeActive && usesWireGuard {
            if url.host == "done" { callback = true }
            if url.host == "failed" || url.host == "cancel" { shortcutFailed = true }
        } else if exchangeActive && DeckVPNPlan.isReturn(url) { callback = true }
        return true
    }

    private func external(_ action: DeckVPNPlan.Action) async throws {
        guard available else { throw DeckVPNError.unavailable }
        shortcutFailed = false
        let now = { ProcessInfo.processInfo.systemUptime }
        var exchange = DeckVPNPlan.Exchange(action, now:now())
        defer { callback = false; exchangeActive = false; leftApp = false }
        while true {
            let active = UIApplication.shared.applicationState == .active
            if shortcutFailed { throw DeckVPNError.shortcuts }
            let route = selectedRoute
            let reachable = (action == .connect && active && route == .local) ? await Self.probe() : false
            switch exchange.next(now:now(),active:active,returned:callback,route:route,reachable:reachable) {
            case .verified: return
            case .conflict: throw DeckVPNError.conflict
            case .timedOut: throw action == .connect ? DeckVPNError.unreachable : DeckVPNError.stillConnected
            case .open:
                guard UIApplication.shared.applicationState == .active else { throw DeckVPNError.foreground }
                callback = false
                leftApp = false
                exchangeActive = true
                Self.record("external." + action.rawValue)
                let url = usesWireGuard ? action.shortcutURL() : action.url
                guard await UIApplication.shared.open(url) else {
                    throw usesWireGuard ? DeckVPNError.shortcuts : DeckVPNError.unavailable
                }
            case .wait: break
            }
            try await Task.sleep(for:.milliseconds(125))
        }
    }

    private func enableLink() async throws {
        guard !JITNetworkShortcut.shared.cellularOnly else { throw DeckVPNError.cellular }
        if embedded {
            if lease { UserDefaults.standard.set(Date().timeIntervalSince1970 + DeckLoopback.lifetime + 20, forKey:Self.pending) }
            try await tunnel.connect()
        }
        else {
            guard selectedRoute != .otherVPN else { throw DeckVPNError.conflict }
            if usesWireGuard { _ = WireGuardLoopback.shared.ensure() }
            if lease { UserDefaults.standard.set(Date().timeIntervalSince1970 + 300, forKey:Self.pending) }
            try await external(.connect)
        }
        update()
        Self.record("loopback.verified")
    }

    private func disableLink() async throws {
        if embedded { try await tunnel.disconnect() }
        else {
            if selectedRoute == .local { try await external(.disconnect) }
        }
        UserDefaults.standard.removeObject(forKey:Self.pending)
        update()
        Self.record("link.down")
    }

    private func report(_ error: Error) {
        let ns = error as NSError
        let value = (error as? DeckVPNError)?.errorDescription ??
            (ns.domain == NEVPNErrorDomain ? DeckVPNError.configuration.errorDescription : DeckVPNError.interrupted.errorDescription)
        notice = value
        Self.record("error.\(ns.code)")
    }

    func install() {
        guard embedded && !busy else { return }
        phase = .saving
        generation += 1
        notice = nil
        Task {
            do { try await tunnel.prepare() }
            catch { report(error) }
            update()
            phase = .idle
        }
    }

    func manual(_ on: Bool, then ready: (() -> Void)? = nil) {
        guard !busy && !lease else { return }
        phase = on ? .starting : .stopping
        generation += 1
        notice = nil
        Task {
            do {
                if on { try await enableLink() }
                else { try await disableLink() }
            } catch {
                if on && embedded && tunnel.link.active { try? await tunnel.disconnect() }
                report(error)
            }
            update()
            phase = .idle
            if notice == nil && connected == on { ready?() }
        }
    }

    /// Connection ownership begins before contacting the device. For an
    /// explicit attach, the user can still launch, or disconnect from the UI.
    enum Purpose: String { case play, manual, check }
    func prepare(_ purpose: Purpose = .play, then ready: @escaping () -> Void, stopped: @escaping (String) -> Void) {
        guard !busy, !lease else { stopped(DeckVPNError.busy.localizedDescription); return }
        notice = nil
        generation += 1
        phase = .starting
        pinnedWireGuard = usesWireGuard
        lease = true
        Self.record(purpose.rawValue + ".begin")
        Task {
            do {
                try await enableLink()
                guard UIApplication.shared.applicationState == .active else { throw DeckVPNError.foreground }
                phase = .attaching
                ready()
            } catch {
                report(error)
                let message = notice ?? DeckVPNError.interrupted.localizedDescription
                finish(reason:"connect.failed") { _ in stopped(message) }
            }
        }
    }
    func attached(forPlay: Bool) {
        guard lease, phase == .attaching else { return }
        Self.record("jit.attached")
        if forPlay { phase = .mapping; return }
        // The debugger still needs the device link until the first pool is
        // mapped. Do not keep phase=busy here, as that would block Play.
        lease = false
        manualAttachment = true
        pinnedWireGuard = nil
        update()
        phase = .idle
        Self.record("manual.ready")
    }
    /// A manual JIT attach may have occurred before Play. Reuse a confirmed
    /// link and release it only at the same post-allocation boundary.
    func adoptIfNeeded() {
        guard !lease, !busy, (managesPlay || (manualAttachment && automatic)), selectedRoute == .local else { return }
        if embedded && !tunnel.link.active { return }
        generation += 1
        pinnedWireGuard = usesWireGuard
        lease = true
        phase = .mapping
        manualAttachment = false
        Self.record("jit.adopted")
    }

    func finish(reason: String, completion: @escaping (Bool) -> Void = { _ in }) {
        guard lease else { completion(true); return }
        finishers.append(completion)
        guard phase != .stopping else { return }
        phase = .stopping
        Self.record(reason)
        Task {
            var ok = true
            do { try await disableLink() }
            catch {
                report(error)
                ok = false
            }
            update()
            lease = false
            pinnedWireGuard = nil
            phase = .idle
            let pending = finishers
            finishers.removeAll()
            pending.forEach { $0(ok) }
        }
    }

    /// Prepared on the Wine startup worker while the UI remains responsive.
    /// Wait for disconnection before starting any Windows/Steam process.
    nonisolated static func afterDetach() -> Bool {
        precondition(!Thread.isMainThread)
        let box = LaunchResult()
        DispatchQueue.main.async {
            shared.finish(reason:"pool.detached") { ok in
                box.ok = ok
                box.done.signal()
            }
        }
        guard box.done.wait(timeout:.now()+20) == .success else { return false }
        return box.ok
    }
    private final class LaunchResult: @unchecked Sendable {
        let done = DispatchSemaphore(value:0)
        var ok = false // Written once, read only after the semaphore signals.
    }
}
#endif
