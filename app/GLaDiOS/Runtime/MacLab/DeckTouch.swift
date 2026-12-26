// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

/// The regular GLaDiOS touch layer owns all hit shapes, haptics, multitouch
/// and gestures. Only its output changes for a Mac game.
@MainActor final class DeckTouch: NSObject, BCDTouchInput {
    weak var target: (UIView & DeckInputTarget)?
    weak var keyboard: DeckKeyboard?
    private var pad = TouchGamepadState()
    private var held: Set<DeckMacButton> = []
    private var latch: [DeckMacButton: Int] = [:]
    private var link: CADisplayLink?
    private var escapeRelease: Timer?
    private var vector = CGPoint.zero

    func padSurface(control: UUID, name: String, changed: @escaping (CGSize, Bool) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed))
    }

    func padSurface(control: UUID, name: String, latches: Bool,
                    changed: @escaping (CGSize, Bool) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed, latches: latches))
    }

    func floatingPadSurface(control: UUID, name: String, diameter: CGFloat, follow: Bool,
                            changed: @escaping (CGSize, Bool) -> Void, landed: @escaping (CGSize?) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed,
                                floatDiameter: diameter, floatFollow: follow, landed: landed))
    }

    func send(_ event: BCDTouchEvent) {
        switch event {
        case .toggleKeyboard: keyboard?.toggle()
        case let .wheel(amount): target?.scroll(CGPoint(x: 0, y: CGFloat(amount) / 120))
        case let .key(vk, down):
            if let binding = DeckMacButton.layout(vk) { press(binding, down) }
        case let .mouse(flags):
            for (index, bits) in [(BCDTouchEvent.leftDown, BCDTouchEvent.leftUp),
                                  (BCDTouchEvent.rightDown, BCDTouchEvent.rightUp),
                                  (BCDTouchEvent.middleDown, BCDTouchEvent.middleUp)].enumerated() {
                if flags & bits.0 != 0 { press(.mouse(UInt32(index)), true) }
                if flags & bits.1 != 0 { press(.mouse(UInt32(index)), false) }
            }
        }
    }

    func configure(_ items: [BCDTouchItem]) {
        releaseButtons()
        target?.setControllerActive(items.contains { $0.action.isPad })
        pad.configure(Set(items.map(\.id)))
    }

    func touch(owner: UUID, control: UUID, value: GamepadSample?) {
        guard target?.window?.isKeyWindow == true || value == nil else { return }
        pad.update(owner: owner, control: control, value: value)
        let sample = pad.sample
        var keys = Set(TouchPadAction.buttons.compactMap { (name, bit) in
            sample.buttons & bit == 0 ? nil : DeckMacButton.pad(name)
        })
        if sample.lt > 0 { keys.insert(.mouse(1)) }
        if sample.rt > 0 { keys.insert(.mouse(0)) }
        let direction = BCDTouchRules.direction(dx: Double(sample.lx), dy: -Double(sample.ly), diameter: 65_536)
        keys.formUnion(BCDTouchRules.held(direction, BCDKeyStick.wasd.keys).compactMap(DeckMacButton.layout))
        for old in held.subtracting(keys) { press(old, false) }
        for new in keys.subtracting(held) { press(new, true) }
        held = keys
        let x = CGFloat(sample.rx) / 32768, y = -CGFloat(sample.ry) / 32768
        // The shared touch surface already applies the configured radial
        // dead zone. A second 15% cutoff used to swallow small corrections.
        vector = CGPoint(x: x, y: y)
        if vector == .zero {
            link?.invalidate()
            link = nil
        } else if link == nil {
            let timer = CADisplayLink(target: self, selector: #selector(aim))
            timer.add(to: .main, forMode: .common)
            link = timer
        }
    }

    @objc private func aim(_ timer: CADisplayLink) {
        guard let target, target.window?.isKeyWindow == true else { releaseButtons(); return }
        let dt = max(0, min(0.05, timer.targetTimestamp - timer.timestamp))
        let step = target.bounds.width * dt * 0.8
        target.move(CGPoint(x: vector.x * step, y: vector.y * step))
    }

    // A toolbar Button fires only on release. A down/up pair in the same
    // run-loop turn disappears in games that poll key state once per frame.
    func tapEscape() {
        guard escapeRelease == nil, target?.window?.isKeyWindow == true,
              let key = DeckMacButton.layout(0x1B) else { return }
        press(key, true)
        let timer = Timer(timeInterval: 0.08, target: self, selector: #selector(endEscape(_:)),
                          userInfo: nil, repeats: false)
        escapeRelease = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func endEscape(_ timer: Timer) {
        guard timer === escapeRelease else { return }
        escapeRelease = nil
        if let key = DeckMacButton.layout(0x1B) { press(key, false) }
    }

    // A second finger or a second control can hold the same key. Deliver
    // just the first down and last up, including on cancellation.
    private func press(_ button: DeckMacButton, _ down: Bool) {
        let old = latch[button] ?? 0
        guard down ? target?.window?.isKeyWindow == true : old > 0 else { return }
        let count = old + (down ? 1 : -1)
        latch[button] = count > 0 ? count : nil
        if old == 0 || count == 0 { dispatch(button, down) }
    }

    private func dispatch(_ button: DeckMacButton, _ down: Bool) {
        switch button {
        case let .key(code, text): target?.touchKey(code, characters: text, pressed: down)
        case let .modifier(hid): target?.touchModifier(hid, pressed: down)
        case let .mouse(index): target?.touchButton(index, pressed: down)
        }
    }

    @objc func releaseButtons() {
        resetButtons(deliver: true)
    }

    // The guest can destroy its input system while a button is down.
    // Balance our own state without dispatching key-up into a closed window.
    func discardButtons() {
        resetButtons(deliver: false)
    }

    private func resetButtons(deliver: Bool) {
        escapeRelease?.invalidate()
        escapeRelease = nil
        link?.invalidate()
        link = nil
        vector = .zero
        let pending = latch.keys
        latch.removeAll()
        held.removeAll()
        pad.clear()
        if deliver {
            for key in pending { dispatch(key, false) }
        }
    }
}

@MainActor final class DeckKeyboard: UIView, UIKeyInput {
    weak var target: (UIView & DeckInputTarget)?
    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none

    func toggle() {
        if isFirstResponder {
            resignFirstResponder()
            target?.becomeFirstResponder()
        } else {
            becomeFirstResponder()
        }
    }
    func insertText(_ text: String) {
        guard window?.isKeyWindow == true else { return }
        target?.touchInsertText(text)
    }
    func deleteBackward() {
        guard window?.isKeyWindow == true else { return }
        target?.touchKey(51, characters: "\u{7f}", pressed: true)
        target?.touchKey(51, characters: "\u{7f}", pressed: false)
    }
}
