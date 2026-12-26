// SPDX-License-Identifier: GPL-3.0-only
// Adapted from TouchGamepad.swift. Portions copyright 2026 The Porthole authors
// (Porthole 99ec315, GPL-3.0-or-later), modified by BCD and GLaDiOS.
// See THIRD-PARTY-NOTICES.md.
import SwiftUI
import UIKit

#if !IDECK_PREVIEW
@MainActor protocol DeckPadSink: AnyObject {
    func touch(owner: UUID, control: UUID, value: GamepadSample?)
}
#if !IDECK_MAC_LAB
extension GamepadInput: DeckPadSink {}
#endif
extension DeckTouch: DeckPadSink {}

/// The app's two consumers have separate queues and share only the conversion
/// from view points to the virtual controller. Positive gamepad Y is up.
struct TouchPadSurface: View {
    #if IDECK_MAC_LAB
    let sink: DeckPadSink
    #else
    var sink: DeckPadSink = GamepadInput.shared
    #endif
    let control: UUID
    let action: String
    let changed: (CGSize, Bool) -> Void
    var floatDiameter: CGFloat?
    var floatFollow = false
    var landed: ((CGSize?) -> Void)?
    var latches = false
    @ObservedObject private var preferences = DeckStickPreferences.shared

    var body: some View {
        DeckPadSurface(control: control, action: action, sinkID: ObjectIdentifier(sink),
                       diameter: floatDiameter, follow: floatFollow, latches: latches,
                       tuning: preferences.value, compensate: !(sink is DeckTouch),
                       changed: changed, landed: landed) { [weak sink, control, action] owner, point in
            sink?.touch(owner: owner, control: control, value: point.map {
                TouchPadAction.sample(action, x: $0.x, y: -$0.y)
            })
        }
    }
}
#endif

/// The test area in the menu uses this same responder with a local-only sink.
struct DeckPadSurface: UIViewRepresentable {
    let control: UUID
    let action: String
    var sinkID: ObjectIdentifier?
    var diameter: CGFloat?
    var follow = false
    var latches = false
    let tuning: DeckStickTuning
    let compensate: Bool
    let changed: (CGSize, Bool) -> Void
    var landed: ((CGSize?) -> Void)?
    let send: (UUID, CGPoint?) -> Void

    func makeUIView(context: Context) -> DeckPadView { DeckPadView(frame: .zero) }
    func updateUIView(_ view: DeckPadView, context: Context) { view.configure(self) }
    static func dismantleUIView(_ view: DeckPadView, coordinator: ()) { view.releaseAll() }
}

final class DeckPadView: UIView {
    private var config: DeckPadSurface?
    private var owners: [ObjectIdentifier: UUID] = [:]
    private var latched: UUID?
    private var motion: DeckStickMotion?
    private var expiry: Timer?
    private var previousSize = CGSize.zero
    private var lastRing: CGSize?
    private var trialPan: UIPanGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        NotificationCenter.default.addObserver(self, selector: #selector(releaseAll),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ new: DeckPadSurface) {
        if let old = config, old.control != new.control || old.action != new.action ||
            old.sinkID != new.sinkID || old.latches != new.latches || old.diameter != new.diameter ||
            old.follow != new.follow || old.tuning != new.tuning {
            releaseAll()
        }
        config = new
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size { releaseAll(); previousSize = bounds.size }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { releaseAll(); return }
        if config?.sinkID == nil {
            // A trial stroke should drag the knob vertically, not the list.
            // Only this child's touches participate in the failure relation.
            let pan = trialPan ?? UIPanGestureRecognizer()
            if trialPan == nil {
                pan.cancelsTouchesInView = false
                pan.delaysTouchesBegan = false
                pan.delaysTouchesEnded = false
                addGestureRecognizer(pan)
                trialPan = pan
            }
            var parent = superview
            while let view = parent {
                if let list = view as? UIScrollView { list.panGestureRecognizer.require(toFail: pan) }
                parent = view.superview
            }
            return
        }
        // SwiftUI's enclosing edit gestures must not delay a live control.
        var ancestor = superview
        while let view = ancestor, !(view is UIWindow) {
            for gesture in view.gestureRecognizers ?? [] {
                gesture.delaysTouchesBegan = false
                gesture.delaysTouchesEnded = false
                gesture.cancelsTouchesInView = false
            }
            ancestor = view.superview
        }
    }

    @objc func releaseAll() {
        guard !owners.isEmpty || latched != nil || motion != nil else { return }
        for owner in owners.values { config?.send(owner, nil) }
        if let latched { config?.send(latched, nil) }
        owners.removeAll(keepingCapacity: true)
        latched = nil
        rest()
    }

    private func rest() {
        expiry?.invalidate()
        expiry = nil
        motion = nil
        lastRing = nil
        config?.changed(.zero, latched != nil)
        config?.landed?(nil)
    }

    /// Clamp the drawing only. Constraining the input origin to the safe
    /// area makes an edge landing send a full stick push before any motion.
    private func ring(_ point: CGPoint) {
        guard let d = config?.diameter, let landed = config?.landed else { return }
        let field = window.map { convert($0.bounds.inset(by: $0.safeAreaInsets), from: $0) }
        let center = BCDFloatingStick.centre(touch: point, diameter: d, field: field)
        let offset = CGSize(width: center.x - bounds.midX, height: center.y - bounds.midY)
        if offset != lastRing { lastRing = offset; landed(offset) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard UIApplication.shared.applicationState == .active, let config else { releaseAll(); return }
        let stick = config.action == "LS" || config.action == "RS"
        let wasIdle = owners.isEmpty
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            let id = ObjectIdentifier(t)
            guard owners[id] == nil else { continue }
            if let held = latched {
                latched = nil
                config.send(held, nil)
                config.changed(.zero, false)
                continue
            }
            // No handoff to a second finger on the same stick, including
            // after the first finger lifts. Other controls stay independent.
            if stick && !owners.isEmpty { continue }
            let owner = UUID()
            owners[id] = owner
            if stick {
                let point = t.location(in: self)
                motion = DeckStickMotion(start: point, time: t.timestamp, diameter: config.diameter ?? bounds.width,
                                         right: config.action == "RS", tuning: config.tuning,
                                         compensate: config.compensate)
                ring(point)
            }
            config.send(owner, .zero)
            config.changed(.zero, true)
        }
        if wasIdle && !stick && !owners.isEmpty { BCDTouchHaptic.tap() }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard UIApplication.shared.applicationState == .active else { releaseAll(); return }
        guard let config, var next = motion, let t = touches.first(where: { owners[ObjectIdentifier($0)] != nil }),
              let owner = owners[ObjectIdentifier(t)] else { return }
        let point = t.location(in: self)
        let last = next.output
        next.move(to: point, time: t.timestamp, follow: config.follow)
        motion = next
        if next.swiping || config.follow { ring(next.swiping ? point : next.origin) }
        if next.output != last { publish(owner, next.output) }
        armStop()
    }

    private func publish(_ owner: UUID, _ output: CGPoint) {
        config?.send(owner, output)
        config?.changed(CGSize(width: output.x, height: output.y), true)
    }

    /// Only one pending wakeup per swipe. No frame timer while resting and
    /// no delayed sample from a cancelled gesture or a previous layout.
    private func armStop() {
        guard expiry == nil, let limit = motion?.deadline else { return }
        let timer = Timer(timeInterval: max(0, limit - ProcessInfo.processInfo.systemUptime),
                          target: self, selector: #selector(checkStop), userInfo: nil, repeats: false)
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func checkStop() {
        expiry = nil
        guard let owner = owners.values.first else { return }
        if motion?.expire(at: ProcessInfo.processInfo.systemUptime) == true { publish(owner, .zero) }
        else { armStop() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        for t in touches {
            guard let owner = owners.removeValue(forKey: ObjectIdentifier(t)) else { continue }
            if !cancelled, config?.latches == true, owners.isEmpty, motion == nil {
                latched = owner
            } else {
                config?.send(owner, nil)
            }
            if owners.isEmpty { rest() }
        }
    }
}

/// Gestures use the same geometry in the transparent window and the visible
/// layer. A computed swipe area never changes the saved button positions.
enum DeckPadAreas {
    static func swipeZone(x: Double, y: Double, in size: CGSize) -> BCDTouchZone {
        // Leave the top strip for the two-finger menu shortcut. Include a
        // repositioned stick even when its home is outside the default half.
        let top = min(0.35, 108 / max(1, size.height), max(0, y - 0.1))
        let left = x >= 0.5 ? min(0.5, x - 0.1) : 0
        let right = x >= 0.5 ? 1 : max(0.5, x + 0.1)
        return BCDTouchZone(w: right - left, h: 1 - top, ox: (right + left) / 2 - x,
                            oy: (1 + top) / 2 - y, follow: true)
    }

    static func contains(_ point: CGPoint, center: CGPoint, zone: BCDTouchZone, size: CGSize) -> Bool {
        BCDFloatingStick.customZone(center: center, w: zone.w, h: zone.h,
                                    ox: zone.ox, oy: zone.oy, screen: size).contains(point)
    }

    static func presented(_ source: [BCDTouchItem], size: CGSize, swipe: Bool) -> [BCDTouchItem] {
        guard swipe, let index = source.firstIndex(where: { $0.action.padName == "RS" }) else { return source }
        var result = source
        var stick = result.remove(at: index)
        if stick.ownZone == nil { stick.zone = swipeZone(x: stick.x, y: stick.y, in: size) }
        // Render behind the other sticks and every ordinary control.
        result.insert(stick, at: 0)
        return result
    }
}
