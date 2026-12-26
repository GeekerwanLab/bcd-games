// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A single Mac content view within a UIKit surface. Window coordinates
/// start at the lower left even when the view itself is flipped.
struct DeckMacViewport {
    let size: CGSize
    let rect: CGRect
    let scale: CGFloat

    init?(size: CGSize, in area: CGRect) {
        guard [size.width, size.height, area.size.width, area.size.height].allSatisfy({ $0.isFinite && $0 > 0 }),
              area.midX.isFinite, area.midY.isFinite else { return nil }
        let ratio = min(area.width / size.width, area.height / size.height)
        guard ratio.isFinite, ratio > 0 else { return nil }
        let w = size.width * ratio, h = size.height * ratio
        self.size = size
        self.scale = ratio
        self.rect = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    func windowPoint(_ point: CGPoint, captured: Bool) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite, captured || rect.contains(point) else { return nil }
        return CGPoint(x: max(0, min(size.width, (point.x - rect.minX) / scale)),
                       y: max(0, min(size.height, (rect.maxY - point.y) / scale)))
    }

    static func convert(_ point: CGPoint, height: CGFloat, flipped: Bool) -> CGPoint {
        flipped ? CGPoint(x: point.x, y: height - point.y) : point
    }
}

struct DeckMacEvent: Equatable {
    enum Kind { case leftMouseDown, leftMouseDragged, leftMouseUp, mouseMoved, keyDown, keyUp }
    struct ModifierFlags: OptionSet {
        let rawValue: UInt
        static let capsLock = Self(rawValue: 1 << 16)
        static let shift = Self(rawValue: 1 << 17)
        static let control = Self(rawValue: 1 << 18)
        static let option = Self(rawValue: 1 << 19)
        static let command = Self(rawValue: 1 << 20)
        static let numericPad = Self(rawValue: 1 << 21)
    }
    let type: Kind
    var locationInWindow = CGPoint.zero
    var keyCode: UInt16 = 0
    var characters: String?
    var charactersIgnoringModifiers: String?
    var modifierFlags: ModifierFlags = []
    var isARepeat = false
    var clickCount = 0
}

/// Track presses per player. Closing a window or losing focus must release
/// every button, including a drag that crossed a letterbox edge.
struct DeckMacInput {
    private(set) var drag: CGPoint?
    private var held: [UInt16: DeckMacEvent] = [:]

    mutating func pointer(_ kind: DeckMacEvent.Kind, point: CGPoint, clicks: Int = 1) -> DeckMacEvent? {
        switch kind {
        case .leftMouseDown where drag == nil, .leftMouseDragged where drag != nil: drag = point
        case .leftMouseUp where drag != nil: drag = nil
        case .mouseMoved where drag == nil: break
        default: return nil
        }
        return DeckMacEvent(type: kind, locationInWindow: point, clickCount: kind == .mouseMoved ? 0 : clicks)
    }

    mutating func key(_ hid: Int, down: Bool, characters: String, unmodified: String,
                      flags: DeckMacEvent.ModifierFlags) -> DeckMacEvent? {
        guard let code = Self.virtualKey(hid) else { return nil }
        let previous = held[code]
        guard down || previous != nil else { return nil }
        let event = DeckMacEvent(type: down ? .keyDown : .keyUp, keyCode: code, characters: characters,
                                 charactersIgnoringModifiers: unmodified, modifierFlags: flags,
                                 isARepeat: down && previous != nil)
        held[code] = down ? event : nil
        return event
    }

    mutating func releaseAll() -> [DeckMacEvent] {
        var events = [DeckMacEvent]()
        if let drag { events.append(DeckMacEvent(type: .leftMouseUp, locationInWindow: drag, clickCount: 1)) }
        for event in held.values.sorted(by: { $0.keyCode < $1.keyCode }) {
            events.append(DeckMacEvent(type: .keyUp, keyCode: event.keyCode, characters: event.characters,
                                       charactersIgnoringModifiers: event.charactersIgnoringModifiers))
        }
        drag = nil
        held.removeAll()
        return events
    }

    // USB HID page 7 (UIKeyConstants.h) to macOS virtual key codes
    // (HIToolbox/Events.h). Characters are passed separately for the layout.
    private static let letters: [UInt16] = [
        0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6
    ]
    private static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29] // 1...9, 0

    static func virtualKey(_ hid: Int) -> UInt16? {
        switch hid {
        case 4...29: return letters[hid - 4]
        case 30...39: return digits[hid - 30]
        case 40: return 36   // Return
        case 41: return 53   // Escape
        case 42: return 51   // Delete
        case 43: return 48   // Tab
        case 44: return 49   // Space
        case 79: return 124  // Right
        case 80: return 123  // Left
        case 81: return 125  // Down
        case 82: return 126  // Up
        default: return nil
        }
    }
}

/// GLaDiOS layouts store Windows virtual key numbers. Translate only the
/// supported set to USB usage IDs before using the physical keyboard map.
enum DeckMacButton: Hashable {
    case key(UInt16, String)
    case modifier(UInt32)
    case mouse(UInt32)

    static func layout(_ vk: Int32) -> Self? {
        let hid: Int
        let text: String
        switch vk {
        case 0x41...0x5A:
            hid = Int(vk) - 0x41 + 4
            text = String(UnicodeScalar(UInt8(vk) + 32))
        case 0x30...0x39:
            hid = vk == 0x30 ? 39 : Int(vk) - 0x31 + 30
            text = String(UnicodeScalar(UInt8(vk)))
        case 0x08: (hid, text) = (42, "\u{7f}")
        case 0x09: (hid, text) = (43, "\t")
        case 0x0D: (hid, text) = (40, "\r")
        case 0x10: return .modifier(0xE1)
        case 0x11: return .modifier(0xE0)
        case 0x12: return .modifier(0xE2)
        case 0x1B: (hid, text) = (41, "\u{1b}")
        case 0x20: (hid, text) = (44, " ")
        case 0x25: (hid, text) = (80, "\u{f702}")
        case 0x26: (hid, text) = (82, "\u{f700}")
        case 0x27: (hid, text) = (79, "\u{f703}")
        case 0x28: (hid, text) = (81, "\u{f701}")
        default: return nil
        }
        guard let code = DeckMacInput.virtualKey(hid) else { return nil }
        return .key(code, text)
    }

    /// The desktop adapters consume keyboard and mouse events. Keep the
    /// player's usual pad surface without advertising a fictitious device.
    static func pad(_ name: String) -> Self? {
        switch name {
        case "A": return layout(0x0D)
        case "B", "Menu": return layout(0x1B)
        case "X": return layout(0x45)
        case "Y": return layout(0x20)
        case "View": return layout(0x09)
        case "D↑": return layout(0x26)
        case "D↓": return layout(0x28)
        case "D←": return layout(0x25)
        case "D→": return layout(0x27)
        case "LB": return layout(0x51)
        case "RB": return layout(0x52)
        case "L3": return layout(0x10)
        case "R3": return .mouse(2)
        case "LT": return .mouse(1)
        case "RT": return .mouse(0)
        default: return nil
        }
    }
}
