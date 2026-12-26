// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(UIKit)
import UIKit
#endif

// The guest's virtual monitor and how it is laid out on the device's screen.
//
// A game renders for the virtual monitor win32u reports (build/win32u-unix/
// sysparams_ios.c): it starts at the session default from MADEIRA_SCREEN_W/H,
// and a game's ChangeDisplaySettings programs a new mode, which win32u
// publishes through winios_display_mode_changed() (IOSDisplayShim.m;
// MADEIRA_VIRTUAL_MODE_SET=0 keeps the session default). MetalBackedView reads the current size back (winios_screen_size) and places
// the presented layer with GameSurfaceLayout, so the layer's frame and the
// touch mapping always agree. A library entry chooses the monitor size
// (Resolution) and how it is scaled (Aspect & scaling); the developer
// interface keeps Fit.

/// How the guest surface is mapped into the view's bounds.
enum DisplayMode: String, CaseIterable {
    case fit, fill, stretch, aspect

    /// Older settings stored "fitHeight" (Fill height); it behaved as Fit in
    /// landscape and is gone from the picker, so it decodes to Fit.
    init?(rawValue: String) {
        switch rawValue {
        case "fit", "fitHeight": self = .fit
        case "fill": self = .fill
        case "stretch": self = .stretch
        case "aspect": self = .aspect
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .fit:       return "Fit"
        case .fill:      return "Fill"
        case .stretch:   return "Stretch"
        case .aspect:    return "Aspect"
        }
    }
    var symbol: String {
        switch self {
        case .fit:       return "aspectratio"
        case .fill:      return "arrow.up.left.and.arrow.down.right"
        case .stretch:   return "rectangle.expand.vertical"
        case .aspect:    return "rectangle.ratio.16.to.9"
        }
    }
}

/// Geometry shared by the presented layer's frame and the touch mapping: if
/// the two did their own aspect math, Fill and Stretch would skew input the
/// moment they disagreed by a rounding hair.
enum GameSurfaceLayout {
    /// The rect, in `bounds`'s coordinate space, that the guest surface
    /// occupies for `mode`.
    ///
    /// - Fit: the guest's shape, as large as fits, centred (letterbox).
    /// - Fill: the guest's shape, covering `bounds`; one axis overflows and
    ///   is cropped.
    /// - Stretch: exactly `bounds`.
    /// - Aspect: like Fit, but on the shape of what is actually presented
    ///   (`aspect`, the swapchain drawable, i.e. the game's back buffer). A
    ///   game whose back buffer is 4:3 on a 16:9 monitor is stretched by the
    ///   layer in every other mode; here it is scaled uniformly. Falls back to
    ///   the guest shape until a drawable size is known (`aspect == .zero`).
    static func rect(guest: CGSize, aspect: CGSize = .zero, bounds: CGRect, mode: DisplayMode) -> CGRect {
        guard guest.width > 0, guest.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        if mode == .stretch { return bounds }
        let useDrawable = mode == .aspect && aspect.width > 0 && aspect.height > 0
        let shape = useDrawable ? aspect : guest
        let sx = bounds.width / shape.width, sy = bounds.height / shape.height
        let scale = mode == .fill ? max(sx, sy) : min(sx, sy)
        let w = shape.width * scale, h = shape.height * scale
        return CGRect(x: bounds.minX + (bounds.width - w) / 2,
                      y: bounds.minY + (bounds.height - h) / 2,
                      width: w, height: h)
    }

    /// A point in `bounds`'s coordinate space (a touch) in guest pixels for
    /// `mode`, clamped to the guest surface; a touch in Fill's cropped margin
    /// clamps to the nearest edge.
    static func map(point: CGPoint, guest: CGSize, aspect: CGSize = .zero, bounds: CGRect, mode: DisplayMode) -> CGPoint {
        let r = rect(guest: guest, aspect: aspect, bounds: bounds, mode: mode)
        guard r.width > 0, r.height > 0 else { return .zero }
        let x = (point.x - r.minX) * guest.width / r.width
        let y = (point.y - r.minY) * guest.height / r.height
        return CGPoint(x: min(max(x, 0), guest.width - 1),
                       y: min(max(y, 0), guest.height - 1))
    }
}

/// The session default of the guest's virtual monitor.
enum GuestDisplay {
    /// The caller supplies physical pixels for the automatic mode.
    /// A title-specific mode (including a transient FX plan) takes precedence.
    @discardableResult
    static func configureSessionDefault(view: CGSize, knob: String?) -> (w: Int, h: Int, source: String) {
        let requested = DeckDisplayPolicy.game(knob)
        let mode = requested ?? DeckDisplayPolicy.recommended(view)
        let source = requested == nil ? "panel" : "knob"
        setenv("MADEIRA_SCREEN_W", String(mode.w), 1)
        setenv("MADEIRA_SCREEN_H", String(mode.h), 1)
        setenv("MADEIRA_SCREEN_SRC", source, 1)
        winios_display_mode_changed(Int32(mode.w), Int32(mode.h))
        return (mode.w, mode.h, source)
    }
}

/// Use the physical panel for the default, and keep every explicit PC mode.
enum ResolutionChoices {
    struct Choice: Hashable {
        let w: Int, h: Int
        let label: String
        var value: String { "\(w)x\(h)" }
    }

    struct Group {
        let title: String
        let choices: [Choice]
    }

    /// The screen in landscape: `points` give its shape, `pixels` its native size.
    struct Screen {
        var points: CGSize
        var pixels: CGSize
    }

    /// Read once. MadeiraApp.init touches it first, on the main thread;
    /// library entries (whose default comes from it) are also made off it.
    static var screen: Screen = {
        #if canImport(UIKit)
        if let inner = BCDFoldable.innerScreen { return Screen(points: inner.points, pixels: inner.pixels) }   // madeira-bcd foldable (experimental): the foldable iPhone with its switch on takes the inner display's shape (UIScreen.main is ambiguous there); nil, and nothing changes, everywhere else
        let b = UIScreen.main.bounds, n = UIScreen.main.nativeBounds
        return Screen(points: CGSize(width: max(b.width, b.height), height: min(b.width, b.height)),
                      pixels: CGSize(width: max(n.width, n.height), height: min(n.width, n.height)))
        #else
        // Hosts without UIKit (the host tests): an 11-inch iPad.
        return Screen(points: CGSize(width: 1180, height: 820), pixels: CGSize(width: 2360, height: 1640))
        #endif
    }()

    // The default has its own device policy. Other choices remain available.
    static let lightBudget = 944 * 656
    static let widescreen = [(960, 540), (1280, 720), (1600, 900), (1920, 1080), (2560, 1440)]
    static let classic = [(640, 480), (800, 600), (1024, 768), (1280, 960)]

    static func aspect(_ s: Screen) -> Double {
        if let panel = DeckDisplayPolicy.landscape(s.pixels) {
            return Double(panel.w) / Double(panel.h)
        }
        let a = max(s.points.width, s.points.height), b = min(s.points.width, s.points.height)
        return b > 0 && a.isFinite && a <= b * 3 ? Double(a / b) : 16.0 / 9
    }

    /// The screen's shape at about `pixels`, both sides multiples of 8.
    static func shape(_ s: Screen, pixels: Int) -> (w: Int, h: Int) {
        let a = aspect(s)
        let h = Int(((Double(pixels) / a).squareRoot() / 8).rounded()) * 8
        return (Int((Double(h) * a / 8).rounded()) * 8, h)
    }

    /// Whether a w x h monitor has this screen's shape: within 1.5%, where
    /// Fit fills both axes (GameSurfaceLayout.rect).
    static func fills(_ w: Int, _ h: Int, screen s: Screen = screen) -> Bool {
        h > 0 && abs(Double(w) / Double(h) / aspect(s) - 1) < 0.015
    }

    static func defaultSize(for s: Screen = screen) -> (w: Int, h: Int) {
        let mode = DeckDisplayPolicy.recommended(s.pixels)
        return (mode.w, mode.h)
    }
    static var defaultValue: String { let d = defaultSize(); return "\(d.w)x\(d.h)" }

    /// madeira-bcd: the screen's shape at `lines` lines, the width a multiple of 8.
    static func lines(_ s: Screen, _ lines: Int) -> (w: Int, h: Int) {
        (Int((Double(lines) * aspect(s) / 8).rounded()) * 8, lines)
    }

    /// Extra mode for games requiring at least 720 lines on constrained screens.
    static func screen720(for s: Screen = screen) -> (w: Int, h: Int)? {
        guard let panel = DeckDisplayPolicy.landscape(s.pixels), panel.h > 720 else { return nil }
        return defaultSize(for: s).h < 720 ? lines(s, 720) : nil
    }
    static var screen720Value: String? { screen720().map { "\($0.w)x\($0.h)" } }

    static func groups(for s: Screen = screen) -> [Group] {
        let native = DeckDisplayPolicy.landscape(s.pixels) ?? DeckDisplayPolicy.fallback
        var own: [Choice] = []
        func add(_ size: (w: Int, h: Int), _ label: String) {
            guard size.w <= 3840, size.h <= 2160, !own.contains(where: { $0.w == size.w && $0.h == size.h }) else { return }
            own.append(Choice(w: size.w, h: size.h, label: "\(size.w)×\(size.h) · \(label)"))
        }
        let recommended = defaultSize(for: s)
        let light = shape(s, pixels: lightBudget)
        if light.w < recommended.w && light.h < recommended.h { add(light, "light") }
        add(recommended, "default")
        if let lines = screen720(for: s) { add(lines, "720 lines") }
        let high = shape(s, pixels: 1920 * 1080)
        if high.w < native.w && high.h < native.h { add(high, "≈1080p") }
        add((native.w, native.h), "native")
        var out = [Group(title: "This screen's shape", choices: own)]
        for (name, sizes) in [("16:9 widescreen", widescreen), ("4:3 classic", classic)] {
            let (w0, h0) = sizes[0]
            let r = Double(w0) / Double(h0) / aspect(s)
            let note = fills(w0, h0, screen: s) ? "fills this screen" : (r > 1 ? "bars above and below" : "bars at the sides")
            // A size already offered in this screen's shape (1280x720 on a 16:9 phone) is listed once.
            let rest = sizes.filter { size in !own.contains(where: { $0.w == size.0 && $0.h == size.1 }) }
            if !rest.isEmpty {
                out.append(Group(title: "\(name) · \(note)", choices: rest.map { Choice(w: $0.0, h: $0.1, label: "\($0.0)×\($0.1)") }))
            }
        }
        return out
    }

    /// The screen's shape at 480 lines, which MetalFX 1.5× brings to 720 (the
    /// library offers it while a game uses MetalFX 1.5×); nil when `groups`
    /// already have that size (640x480 on a 4:3 iPad).
    static func metalFX(for s: Screen = screen, in groups: [Group]) -> Choice? {
        let w = Int((480 * aspect(s) / 8).rounded()) * 8
        guard (640...4096).contains(w), !groups.contains(where: { $0.choices.contains { $0.w == w && $0.h == 480 } }) else { return nil }
        return Choice(w: w, h: 480, label: "\(w)×480 · for MetalFX 1.5×")
    }

    /// A stored "WxH" that none of `groups` offers (a size chosen on another
    /// device, or typed into bcd.cfg), so a picker never shows a blank
    /// choice; nil when it is offered or does not parse.
    static func extra(_ value: String, in groups: [Group], note: String) -> Choice? {
        let p = value.lowercased().split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 2, !groups.contains(where: { $0.choices.contains { $0.w == p[0] && $0.h == p[1] } }) else { return nil }
        return Choice(w: p[0], h: p[1], label: "\(p[0])×\(p[1]) · \(note)")
    }
}
