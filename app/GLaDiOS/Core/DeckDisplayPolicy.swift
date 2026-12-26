// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A new guest monitor, never a command to change a saved mode or a running
/// swapchain. Use physical pixels, not Display Zoom points or a split view.
enum DeckDisplayPolicy {
    struct Mode: Equatable, Sendable {
        let w: Int
        let h: Int
        var value: String { "\(w)x\(h)" }
    }

    // Picker token only. The library, Wine and graphics code always get WxH.
    static let followPanel = "ideck.panel"

    static let physicalMemory = ProcessInfo.processInfo.physicalMemory
    static let fallback = Mode(w: 1280, h: 720)

    static func landscape(_ panel: CGSize) -> Mode? {
        guard panel.width.isFinite, panel.height.isFinite else { return nil }
        let long = max(panel.width, panel.height), short = min(panel.width, panel.height)
        guard (640...16384).contains(long), (360...16384).contains(short),
              long <= 3 * short else { return nil }
        return Mode(w: Int(long), h: Int(short))
    }

    // A cost ceiling, not a capability claim. Physical memory is stable
    // across starts. Free memory, thermal state and battery level are not.
    static func ceiling(_ bytes: UInt64) -> Int {
        if bytes > 0 && bytes < 5 << 30 { return 720_000 }
        if bytes >= 11 << 30 { return 1_440_000 }
        return 1_152_000
    }

    static func recommended(_ panel: CGSize, memory: UInt64 = physicalMemory,
                            pixelLimit: Int = .max) -> Mode {
        guard let size = landscape(panel) else { return fallback }
        let w = size.w, h = size.h
        let aspect = Double(w) / Double(h)
        // A guest can have a lower per-process allowance than physical RAM
        // suggests. Leave room for at least 640x360 at the panel's aspect.
        let minHeight = max(360, (Int(ceil(640 / aspect)) + 1) & ~1)
        let minWidth = Int((Double(minHeight) * aspect / 2).rounded()) * 2
        let budget = min(ceiling(memory), max(pixelLimit, minWidth * minHeight))
        // One guest pixel per 2x2 physical pixels where possible. For
        // short phone displays prefer 720 lines (some games require it).
        let lines = min(Double(h), max(720, Double(h) / 2), (Double(budget) / aspect).squareRoot())
        if lines == Double(h) / 2, w.isMultiple(of: 4), h.isMultiple(of: 4) {
            return Mode(w: w / 2, h: h / 2)
        }
        // Keep both axes even. Quantize the width only after the short
        // side is settled so odd panels don't accumulate rounding error.
        var height = Int(lines) & ~1
        let limit = w & ~1
        while height >= 360 {
            let width = min(limit, Int((Double(height) * aspect / 2).rounded()) * 2)
            if width >= 640 && width * height <= budget { return Mode(w: width, h: height) }
            height -= 2
        }
        return fallback
    }

    /// Read the two dimensions as a pair. Reject extra or missing fields
    /// before bridging them to Int32, including in the Steam launch path.
    static func game(_ value: String?) -> Mode? {
        guard let value else { return nil }
        let parts = value.lowercased().split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let w = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let h = Int(parts[1].trimmingCharacters(in: .whitespaces)),
              (320...4096).contains(w), (240...4096).contains(h) else { return nil }
        return Mode(w: w, h: h)
    }

    /// Keep a hand-edited desktop option independent of per-title settings.
    static func desktop(_ value: String?, automatic: Mode) -> Mode {
        guard let mode = game(value), (640...3840).contains(mode.w),
              (360...2160).contains(mode.h) else { return automatic }
        return mode
    }

    /// Cost in decoded RGBA bytes. Avoid retaining a second screen of
    /// artwork on lower-memory devices. No effect on the visible texture.
    static func artBudget(_ panel: CGSize, memory: UInt64 = physicalMemory) -> Int {
        let size = landscape(panel) ?? Mode(w: 2532, h: 1170)
        let bytesPerPixel = memory > 0 && memory < 5 << 30 ? 4 : 6
        return min(size.w * size.h * bytesPerPixel, 40 << 20)
    }
}
