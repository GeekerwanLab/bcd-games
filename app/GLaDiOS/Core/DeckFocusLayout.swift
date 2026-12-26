// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Controller geometry in a single named coordinate space. The order reported
/// by SwiftUI preferences can change with compositing order as the ring moves.
enum DeckFocusLayout {
    static func visualOrder(_ frames: [String:CGRect], prefix: String) -> [String] {
        let candidates = frames.filter {
            $0.key.hasPrefix(prefix) && !$0.value.isEmpty && !$0.value.isInfinite &&
            $0.value.minX.isFinite && $0.value.minY.isFinite
        }
        // A stable sort with an explicit tie breaker. Quantize subpixel jitter
        // so moving the content of a ScrollView cannot reorder adjacent cells.
        guard let origin = candidates.values.map(\.minY).min() else { return [] }
        return candidates.sorted { a,b in
            let y1 = ((a.value.minY - origin) * 0.5).rounded()
            let y2 = ((b.value.minY - origin) * 0.5).rounded()
            if y1 != y2 { return y1 < y2 }
            if a.value.minX != b.value.minX { return a.value.minX < b.value.minX }
            return a.key < b.key
        }.map(\.key)
    }
    static func unique(_ keys:[String]) -> [String] {
        var ids = Set<String>(minimumCapacity:keys.count)
        return keys.filter { ids.insert($0).inserted }
    }

    /// How far to move a scroll view, with the complete focus ring inside the
    /// unobscured viewport. Keep a large, multiline row's beginning accessible.
    static func correction(min:CGFloat,max:CGFloat,near:CGFloat,far:CGFloat,margin:CGFloat) -> CGFloat {
        guard min.isFinite,max.isFinite,near.isFinite,far.isFinite,min<max,near<far else {return 0}
        let inset = Swift.min(margin,(far-near)*0.18)
        if min < near+inset || max-min > far-near-2*inset { return min-near-inset }
        if max > far-inset { return max-far+inset }
        return 0
    }
}
