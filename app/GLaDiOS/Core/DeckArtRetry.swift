// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Do not blacklist a cover for the entire session because of a single
/// network error. Retry on demand, without a background clock.
struct DeckArtRetry {
    private var hold: [URL:TimeInterval] = [:]
    static let delay: TimeInterval = 20
    // A store frequently never published a vertical capsule. Do not ask for
    // it on every scroll past the same title when the server confirmed this.
    static let absentDelay: TimeInterval = 3_600

    /// A header is a useful immediate cached hit, but it must not hide a
    /// recovered preferred capsule. Called by load(), never by a timer.
    func tryPreferred(before current: URL, in ordered:[URL],
                      now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        for source in ordered {
            if source == current { break }
            if (hold[source] ?? 0) <= now { return true }
        }
        return false
    }

    mutating func candidates(_ sources: [URL], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [URL] {
        var result = [URL]()
        for url in sources where !result.contains(url) {
            if let until = hold[url] {
                if until > now { continue }
                hold.removeValue(forKey:url)
            }
            result.append(url)
        }
        return result
    }

    mutating func failed(_ urls: [URL], absent: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !urls.isEmpty else { return }
        if hold.count + urls.count > 512 { hold = hold.filter { $0.value > now } }
        let until = now + (absent ? Self.absentDelay : Self.delay)
        for url in urls where hold.count < 512 || hold[url] != nil {
            hold[url] = max(hold[url] ?? 0,until)
        }
    }
    mutating func reset() { hold.removeAll(keepingCapacity:false) }
}

/// Keep the decode size consistent with the actual presentation. A landscape
/// header in a portrait tile is fitted, so decoding it at crop-to-fill scale
/// wastes memory and can displace the real covers from the shared image cache.
enum DeckArtLayout {
    static func letterbox(_ image: CGSize, in shape: CGFloat?) -> Bool {
        guard let shape, shape > 0, image.width > 0, image.height > 0 else { return false }
        let ratio = image.width / image.height / shape
        // Same e^(±0.5) aspect tolerance as the engine's image view.
        return ratio < 0.6065306597126334 || ratio > 1.6487212707001282
    }
    /// Landscape Steam art usually reserves the left side for the title.
    /// Nudge the crop toward the subject only on narrow, portrait heroes.
    static func heroOffset(image: CGSize, frame: CGSize, shape: CGFloat?) -> CGFloat {
        guard (shape ?? 0) > 2.6, frame.height > frame.width, frame.width > 0, image.height > 0 else { return 0 }
        let excess = image.width / image.height * frame.height - frame.width
        return -min(max(0,excess)*0.105,frame.width*0.23)
    }
}
