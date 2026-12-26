// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Positions are saved as fractions of the window, compatible with the previous
/// floating menu button. UIKit and SwiftUI use the very same resulting rectangle.
struct DeckPlayLayout {
    enum Tool: String { case fold, keyboard, pad, layouts, edit, help, menu }
    let tools: [Tool]
    let frame: CGRect
    static let button: CGFloat = 44

    init(viewport: CGSize, safe: CGRect, anchor: CGPoint, shift: CGSize = .zero,
         collapsed: Bool, layouts: Bool, help: Bool = false, avoiding: [CGRect] = []) {
        var keys: [Tool] = [.fold]
        if !collapsed {
            keys += [.keyboard, .pad]
            if layouts { keys.append(.layouts) }
            keys.append(.edit)
            if help { keys.append(.help) }
        }
        keys.append(.menu)
        tools = keys
        // Only the glyphs draw pixels. Do not expand invisible hit areas on iPad.
        let width = CGFloat(keys.count) * Self.button
        let height = Self.button
        func start(_ n: CGFloat, _ span: CGFloat, _ delta: CGFloat,
                   _ size: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            let middle = (n.isFinite ? min(1, max(0, n)) : 0.5) * span
            let gap = min(2, max(0, (upper - lower - size) / 2))
            return min(max(lower + gap, middle + delta - size / 2), max(lower + gap, upper - gap - size))
        }
        let requested = CGRect(x: start(anchor.x, viewport.width, shift.width, width, safe.minX, safe.maxX),
                               y: start(anchor.y, viewport.height, shift.height, height, safe.minY, safe.maxY),
                               width: width, height: height)
        frame = shift == .zero ? Self.park(requested, in: safe, avoiding: avoiding) : requested
    }

    /// Check the nearest free interval on each row where an obstacle starts
    /// or ends. Only invoked when the layout changes. The saved anchor is
    /// independent of the adjustment, and a drag always tracks the finger.
    private static func park(_ preferred: CGRect, in safe: CGRect, avoiding controls: [CGRect]) -> CGRect {
        let limits = safe.insetBy(dx: 2, dy: 2)
        guard limits.contains(preferred), controls.contains(where: {
            $0.insetBy(dx: -4, dy: -4).intersects(preferred)
        }) else { return preferred }
        let blocks = controls.filter { !$0.isEmpty && !$0.isInfinite }
            .map { $0.insetBy(dx: -4, dy: -4).integral }.sorted { $0.minX < $1.minX }
        var best = preferred
        var score = CGFloat.infinity
        func check(_ y: CGFloat) {
            guard y >= limits.minY, y + preferred.height <= limits.maxY else { return }
            var cursor = limits.minX
            func gap(to right: CGFloat) {
                guard right - cursor >= preferred.width else { return }
                let x = max(cursor, min(preferred.minX, right - preferred.width))
                let dx = x - preferred.minX, dy = y - preferred.minY
                let cost = dx * dx + 2 * dy * dy  // prefer staying along the top edge
                if cost < score {
                    score = cost
                    best.origin = CGPoint(x: x, y: y)
                }
            }
            for block in blocks where block.maxY > y && block.minY < y + preferred.height {
                gap(to: min(block.minX, limits.maxX))
                cursor = max(cursor, block.maxX)
                if cursor > limits.maxX - preferred.width { return }
            }
            gap(to: limits.maxX)
        }
        check(preferred.minY)
        for block in blocks {
            check(block.maxY)
            check(block.minY - preferred.height)
        }
        return best
    }

    /// Drag from the visible center, even if a stored anchor was clamped to an edge.
    func moved(by delta: CGSize, in viewport: CGSize) -> CGPoint {
        CGPoint(x: (frame.midX + delta.width) / max(1, viewport.width),
                y: (frame.midY + delta.height) / max(1, viewport.height))
    }
}

enum DeckMenuNavigation {
    enum Direction { case up, down, left, right }

    /// Work with *content* frames. The header stays fixed while the list scrolls.
    /// On wrapped rows vertical moves prefer the closest column in the next line.
    static func next(_ id: String, _ direction: Direction, frames: [String: CGRect]) -> String? {
        guard let here = frames[id], !here.isEmpty else { return nil }
        let horizontal = direction == .left || direction == .right
        let sign: CGFloat = direction == .up || direction == .left ? -1 : 1
        var best: (String, CGFloat, CGFloat)?
        for (key, rect) in frames where key != id && !rect.isEmpty && !rect.isInfinite {
            let dx = (rect.midX - here.midX) * sign
            let dy = (rect.midY - here.midY) * sign
            let sameLine = min(here.maxY, rect.maxY) - max(here.minY, rect.minY) > min(here.height, rect.height) / 2
            let advance = horizontal ? dx : dy
            guard advance > 1, sameLine == horizontal else { continue }
            let cross = horizontal ? abs(dy) : abs(dx)
            if let (old, distance, offset) = best {
                if advance > distance + 1 { continue }
                if abs(advance - distance) <= 1 && (cross > offset || (cross == offset && key > old)) { continue }
            }
            best = (key, advance, cross)
        }
        return best?.0
    }
}

/// An absent override follows Settings. Capture that default once per session,
/// never look up preferences while routing a touch to the game.
struct DeckPlayVisibility: Equatable {
    static let key = "iDeck.playBar.visible"
    static let hint = "隐藏后，在画面顶部双指按住半秒，或按手柄 Back + Start 打开游戏菜单。"
    static var global: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    let fallback: Bool
    var override: Bool?
    var visible: Bool { override ?? fallback }

    init(fallback: Bool = Self.global, override: Bool? = nil) {
        self.fallback = fallback
        self.override = override
    }

    mutating func setVisible(_ on: Bool) {
        override = on == fallback ? nil : on
    }

    static func acceptsTouch(y: CGFloat, safeTop: CGFloat) -> Bool {
        y >= 0 && y <= safeTop + 72
    }
}
