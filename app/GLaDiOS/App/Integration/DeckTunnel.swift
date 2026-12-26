// SPDX-License-Identifier: GPL-3.0-only
#if !BCD_PREVIEW
import NetworkExtension
import UIKit

/// One optional enterprise VPN configuration, owned by this signed host.
/// Do not try to adopt, disable, delete, or rewrite a different app's profile.
@MainActor final class DeckTunnel {
    typealias Link = DeckVPNPlan.Link
    private(set) var manager: NETunnelProviderManager?
    static let title = "GLaDiOS JIT"
    static var providerID: String { (Bundle.main.bundleIdentifier ?? "") + ".IDeckJIT" }
    static var available: Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "IDeckManagedJIT") as? Bool == true,
              let plugins = Bundle.main.builtInPlugInsURL,
              let bundle = Bundle(url: plugins.appendingPathComponent("IDeckJITTunnel.appex")) else { return false }
        return bundle.bundleIdentifier == providerID
    }
    var link: Link {
        switch manager?.connection.status {
        case .connected: return .connected
        case .connecting, .reasserting: return .connecting
        case .disconnecting: return .disconnecting
        case .disconnected: return .disconnected
        default: return .unavailable
        }
    }
    private static func ours(_ manager: NETunnelProviderManager) -> Bool {
        let proto = manager.protocolConfiguration as? NETunnelProviderProtocol
        return proto?.providerBundleIdentifier == providerID
    }
    func load() async throws {
        let installed = try await NETunnelProviderManager.loadAllFromPreferences()
        let ours = installed.filter(Self.ours)
        guard ours.count < 2 else { throw DeckVPNError.duplicate }
        manager = ours.first
    }

    /// Called only from an explicit setup, connect or Play action. Merely
    /// displaying Settings or opening the app must never prompt to add a VPN.
    func prepare() async throws {
        try await load()
        if link.active { return }
        guard link != .disconnecting else { throw DeckVPNError.busy }
        try DeckJITNetwork.assertUnoccupied()
        if let manager, manager.isEnabled, !manager.isOnDemandEnabled,
           manager.onDemandRules?.isEmpty != false,
           let proto = manager.protocolConfiguration as? NETunnelProviderProtocol,
           proto.serverAddress == DeckLoopback.peer, !proto.includeAllNetworks { return }
        let config = manager ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.providerID
        proto.serverAddress = DeckLoopback.peer
        proto.includeAllNetworks = false
        proto.disconnectOnSleep = true
        config.localizedDescription = Self.title
        config.protocolConfiguration = proto
        config.onDemandRules = nil
        config.isOnDemandEnabled = false
        config.isEnabled = true
        DeckJITNetwork.record("config.save")
        do {
            try await config.saveToPreferences()
        } catch {
            if (error as NSError).domain == NEVPNErrorDomain,
               (error as NSError).code == NEVPNError.configurationStale.rawValue {
                // Saving a stale object can race a Settings change. Never
                // create a second configuration or present a second prompt.
                try await load()
                if manager?.isEnabled == true && manager?.isOnDemandEnabled == false { return }
            }
            throw error
        }
        try await config.loadFromPreferences()
        guard Self.ours(config), config.isEnabled, !config.isOnDemandEnabled else { throw DeckVPNError.configuration }
        manager = config
        DeckJITNetwork.record("config.ready")
    }

    func connect() async throws {
        try await prepare()
        guard let manager, Self.ours(manager) else { throw DeckVPNError.configuration }
        var requested = false
        var seenStarting = false
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(13)
        while clock.now < deadline {
            let route = DeckJITNetwork.route
            let current = link
            let reachable = (current == .connected && route == .local) ? await DeckJITNetwork.probe() : false
            switch DeckVPNPlan.nativeStep(link: current, route: route, requested: requested && seenStarting, reachable: reachable) {
            case .start:
                if !requested {
                    try DeckJITNetwork.assertUnoccupied()
                    try manager.connection.startVPNTunnel()
                    requested = true
                    DeckJITNetwork.record("native.start")
                }
            case .ready:
                guard link == .connected else { throw DeckVPNError.interrupted }
                return
            case .conflict: throw DeckVPNError.conflict
            case .ended: throw DeckVPNError.interrupted
            case .wait: break
            }
            if current.active { seenStarting = true }
            try await Task.sleep(for: .milliseconds(125))
        }
        throw DeckVPNError.unreachable
    }

    func disconnect() async throws {
        if manager == nil { try await load() }
        guard let manager, Self.ours(manager) else { return }
        guard link.active || link == .disconnecting else { return }
        if link.active {
            manager.connection.stopVPNTunnel()
            DeckJITNetwork.record("native.stop")
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(7)
        var clear = 0
        while clock.now < deadline {
            let down = link == .disconnected || link == .unavailable
            if down, DeckJITNetwork.route != .local {
                clear += 1
                if clear >= 3 { return }
            } else { clear = 0 }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DeckVPNError.stillConnected
    }
}
#endif
