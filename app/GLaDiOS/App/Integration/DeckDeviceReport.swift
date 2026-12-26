// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import UIKit

/// Opt-in readback for a launch check or a tap in Settings. Normal
/// launches do no disk I/O, Metal probing or library enumeration here.
@MainActor enum DeckDeviceReport {
    /// A third-party signer can remove a PlugIn while leaving the host installable.
    /// Check the installed bundle, without running any extension or disclosing its ID.
    private static func hasExtension(_ name: String, point: String) -> Bool {
        guard let host = Bundle.main.bundleIdentifier,
              let directory = Bundle.main.builtInPlugInsURL,
              let plugin = Bundle(url: directory.appendingPathComponent(name + ".appex")),
              plugin.bundleIdentifier?.hasPrefix(host + ".") == true,
              let metadata = plugin.infoDictionary?["NSExtension"] as? [String: Any],
              metadata["NSExtensionPointIdentifier"] as? String == point,
              let file = plugin.executableURL, file.lastPathComponent == name else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    static func writeIfRequested() {
        guard let raw = getenv("IDECK_DEPLOY_CHECK"),
              let nonce = String(validatingUTF8: raw), nonce.utf8.count == 32,
              nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return }
        _ = save(snapshot(nonce), as: "iDeck-deploy.json")
    }

    static func checkInstallation() -> [String: Any] {
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        var report = snapshot(id)
        report["manual"] = true
        let written = save(report, as: "iDeck-selfcheck.json")
        report["written"] = written
        return report
    }

    private static func snapshot(_ nonce: String) -> [String: Any] {
        let pixels = ResolutionChoices.screen.pixels
        let panel = DeckDisplayPolicy.landscape(pixels)
        let desktop = DeckDisplayPolicy.desktop(MadeiraConfig.get("desktop-size"),
                                                 automatic: DeckDisplayPolicy.recommended(pixels))
        let caps = BCDLocalFXLive.capability
        let entitlements = EntitlementStatus.check()
        let memory = DeckMemoryAccess.current()
        var report: [String: Any] = [
            "schema": 1, "check": nonce,
            "build": Bundle.main.object(forInfoDictionaryKey: "IDeckBuild") as? String ?? "",
            "panel": panel?.value ?? "",
            "newGameDefault": ResolutionChoices.defaultValue,
            "desktopBase": desktop.value,
            "refreshHz": UIScreen.main.maximumFramesPerSecond,
            "memoryMiB": Int(DeckDisplayPolicy.physicalMemory >> 20),
            "temporalFX": caps.temporal, "spatialFX": caps.spatial,
            "frameGenerationFX": DeckFrameLive.supported,
            "memoryLimit": memory.granted,
            "extendedVA": entitlements.extendedVA,
            "debugMemory": entitlements.increasedDebugMemory,
            "jitHelper": hasExtension("MadeiraJITHelper", point: "com.apple.ar.viewer"),
            "memoryHost": hasExtension("MadeiraMemoryHost", point: "com.apple.ar.viewer"),
            "packetTunnel": hasExtension("IDeckJITTunnel", point: "com.apple.networkextension.packet-tunnel"),
            "transport": Bundle.main.object(forInfoDictionaryKey: "IDeckManagedJIT") as? Bool == true
                ? "embedded" : "companion"
        ]
        report["processLimitMiB"] = memory.limitMiB
        report["profileMemoryLimit"] = memory.profileAllows
        return report
    }

    private static func save(_ data: [String: Any], as name: String) -> Bool {
        guard let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        do {
            let bytes = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
            try bytes.write(to: directory.appendingPathComponent(name), options: .atomic)
            return true
        } catch { return false }
    }
}
#endif
