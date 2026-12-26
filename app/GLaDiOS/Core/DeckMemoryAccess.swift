// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreFoundation

/// The running main executable is authoritative. An embedded profile is a
/// diagnostic hint only. It can allow rights the signer never requested.
struct DeckMemoryAccess: Equatable {
    static let entitlement = "com.apple.developer.kernel.increased-memory-limit"
    enum Status: Equatable {
        case granted, missingSignature, missingProfileGrant, unknownProfile
    }

    let granted: Bool
    let profileAllows: Bool?
    let limitMiB: Int?

    init(granted: Bool, profileAllows: Bool?, limitBytes: Int64?, physicalBytes: Int64) {
        self.granted = granted
        self.profileAllows = profileAllows
        if let bytes = limitBytes, bytes >= 1 << 20, bytes <= physicalBytes {
            limitMiB = Int(bytes >> 20)
        } else {
            limitMiB = nil
        }
    }

    var status: Status {
        if granted { return .granted }
        switch profileAllows {
        case true: return .missingSignature
        case false: return .missingProfileGrant
        case nil: return .unknownProfile
        }
    }

    /// Use the same best-effort XML view as device diagnostics. Never treat
    /// an unreadable or unfamiliar profile format as a denial by Apple.
    static func profileGrant(_ profile: [String: Any]?) -> Bool? {
        guard let rights = profile?["Entitlements"] as? [String: Any] else { return nil }
        guard let value = rights[entitlement] else { return false }
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Different GLaDiOS releases share the upstream CFBundleVersion. A grant
    /// clears the dismissal so a later re-sign losing it can be noticed.
    static let shownKey = "ideck.memoryGuide.shownBuild"

    static func pendingBuild(granted: Bool, info: [String: Any], defaults: UserDefaults) -> String? {
        if granted {
            defaults.removeObject(forKey: shownKey)
            return nil
        }
        let build = ["IDeckBuild", "CFBundleVersion"].compactMap { info[$0] as? String }
            .first { !$0.isEmpty } ?? "unknown"
        return defaults.string(forKey: shownKey) == build ? nil : build
    }
}
