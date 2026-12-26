// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// GameController notifications, the device list and extended profiles need not
/// become visible on the same turn. Only a topology change needs to reach the
/// input queue. There is no polling of buttons here.
struct DeckPadRoster<Device: AnyObject, Profile: AnyObject> {
    typealias Attachment = (device: Device, profile: Profile?)
    private var previous: [Attachment] = []
    private var pending: [(device: Device, connected: Bool, until: TimeInterval)] = []

    /// A stale list must not undo a notification on the very next scan. Keep
    /// only disagreements, until the list catches up, an opposite event arrives,
    /// or the final settling scan can repair a missed event. Compare identity,
    /// not model names (two players may have identical controllers).
    mutating func reconcile(_ devices: [Device], joining: Device? = nil, leaving: Device? = nil,
                            now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                            profile: (Device) -> Profile?) -> [Attachment]? {
        func listed(_ device: Device) -> Bool { devices.contains { $0 === device } }
        pending.removeAll { event in
            event.device === joining || event.device === leaving || now >= event.until ||
                listed(event.device) == event.connected
        }
        if let leaving, listed(leaving) {
            pending.append((leaving, false, now + 1))
        }
        if let joining, joining !== leaving, !listed(joining) {
            pending.append((joining, true, now + 1))
        }
        var current: [Attachment] = []
        for device in devices {
            if pending.contains(where: { !$0.connected && $0.device === device }) ||
                current.contains(where: { $0.device === device }) { continue }
            current.append((device, profile(device)))
        }
        for event in pending where event.connected {
            current.append((event.device, profile(event.device)))
        }
        guard !current.elementsEqual(previous, by: {
            $0.device === $1.device && $0.profile === $1.profile
        }) else { return nil }
        previous = current
        return current
    }
}
