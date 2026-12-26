// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS) && !IDECK_PREVIEW
import UIKit
import QuartzCore

/// Source-level AppKit subset for an authorized, statically linked game.
/// Use aliases local to the port. No global substitutions or runtime hooks.
enum DeckAppKit {
    @MainActor final class Application {
        static let shared = Application()
        fileprivate weak var active: Window?
        var keyWindow: Window? { active?.isKeyWindow == true ? active : nil }
        var mainWindow: Window? { active }
        var isActive: Bool { active?.surface.window?.windowScene?.activationState == .foregroundActive }
        private init() {}
    }

    /// Expose only the virtual desktop used by this player. Physical
    /// display rate and backing pixels still follow the current scene.
    @MainActor final class Screen {
        static var main: Screen? { Application.shared.mainWindow?.screen }
        private weak var host: Window?
        fileprivate init(host: Window) { self.host = host }
        var frame: CGRect { host?.contentLayoutRect ?? .zero }
        var visibleFrame: CGRect { frame }
        var backingScaleFactor: CGFloat { host?.backingScaleFactor ?? 1 }
        var maximumFramesPerSecond: Int {
            host?.surface.window?.windowScene?.screen.maximumFramesPerSecond ?? 60
        }
    }

    @MainActor struct GraphicsContext {
        let cgContext: CGContext
        static var current: Self? { UIGraphicsGetCurrentContext().map { Self(cgContext: $0) } }
    }

    /// One fixed-size logical content view. UIKit owns the actual window,
    /// its safe area, focus and presentation.
    @MainActor class View: NSObject {
        let frame: CGRect
        var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
        fileprivate(set) weak var window: Window?
        var isFlipped: Bool { false }
        var acceptsFirstResponder: Bool { false }
        var wantsLayer = false { didSet { window?.surface.updateLayer() } }
        var layer: CALayer? { didSet { window?.surface.updateLayer() } }
        var needsDisplay = true {
            didSet { if needsDisplay { window?.surface.setNeedsDisplay() } }
        }

        init(frame: CGRect) { self.frame = CGRect(origin: .zero, size: frame.size) }

        func convert(_ point: CGPoint, from view: View?) -> CGPoint {
            let p = DeckMacViewport.convert(point, height: view?.bounds.height ?? 0, flipped: view?.isFlipped ?? false)
            return DeckMacViewport.convert(p, height: bounds.height, flipped: isFlipped)
        }

        func convertToBacking(_ rect: CGRect) -> CGRect {
            let scale = window?.backingScaleFactor ?? 1
            return rect.applying(CGAffineTransform(scaleX: scale, y: scale))
        }

        func convertFromBacking(_ rect: CGRect) -> CGRect {
            let scale = window?.backingScaleFactor ?? 1
            return rect.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        }

        func setNeedsDisplay(_ rect: CGRect) { if rect.intersects(bounds) { needsDisplay = true } }
        func viewDidMoveToWindow() {}
        func draw(_ dirtyRect: CGRect) {}
        func mouseDown(with event: DeckMacEvent) {}
        func mouseDragged(with event: DeckMacEvent) {}
        func mouseUp(with event: DeckMacEvent) {}
        func mouseMoved(with event: DeckMacEvent) {}
        func keyDown(with event: DeckMacEvent) {}
        func keyUp(with event: DeckMacEvent) {}
    }

    @MainActor final class Window: UIViewController {
        let contentView: View
        let surface: Surface
        private lazy var display = Screen(host: self)
        var screen: Screen? { surface.window == nil ? nil : display }
        var contentLayoutRect: CGRect { contentView.bounds }
        var isKeyWindow: Bool {
            surface.window?.isKeyWindow == true && !surface.isHidden &&
                surface.window?.windowScene?.activationState == .foregroundActive
        }
        var backingScaleFactor: CGFloat {
            surface.displayScale * (surface.viewport?.scale ?? 1)
        }

        init(contentView: View) {
            self.contentView = contentView
            self.surface = Surface(content: contentView)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func loadView() { view = surface }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            Application.shared.active = self
            contentView.window = self
            surface.updateLayer()
            contentView.viewDidMoveToWindow()
            if contentView.acceptsFirstResponder { surface.becomeFirstResponder() }
            contentView.needsDisplay = true
            NotificationCenter.default.addObserver(self, selector: #selector(deactivate),
                name: UIScene.willDeactivateNotification, object: surface.window?.windowScene)
        }

        @objc private func deactivate() { surface.releaseInput() }

        override func viewWillDisappear(_ animated: Bool) {
            NotificationCenter.default.removeObserver(self, name: UIScene.willDeactivateNotification, object: nil)
            surface.releaseInput()
            super.viewWillDisappear(animated)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if Application.shared.active === self { Application.shared.active = nil }
            contentView.window = nil
            surface.updateLayer()
            contentView.viewDidMoveToWindow()
        }
    }

    @MainActor final class Surface: UIView {
        private let content: View
        private var input = DeckMacInput()
        private weak var hostedLayer: CALayer?
        var displayScale: CGFloat { max(1, traitCollection.displayScale) }
        var viewport: DeckMacViewport? {
            DeckMacViewport(size: content.bounds.size, in: bounds.inset(by: safeAreaInsets))
        }
        override var canBecomeFirstResponder: Bool { content.acceptsFirstResponder }

        init(content: View) {
            self.content = content
            super.init(frame: .zero)
            backgroundColor = .black
            contentMode = .redraw
            isMultipleTouchEnabled = false
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
            registerForTraitChanges([UITraitDisplayScale.self]) { (view: Surface, _: UITraitCollection) in
                view.setNeedsLayout()
                view.setNeedsDisplay()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
            setNeedsDisplay()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateLayer()
        }

        /// Attach the game's own Metal layer, retaining its device, pixel
        /// format and color space. Keep input and presentation in one rect.
        fileprivate func updateLayer() {
            let next = content.wantsLayer && content.window?.surface === self ? content.layer : nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if next !== hostedLayer {
                if hostedLayer?.superlayer === layer { hostedLayer?.removeFromSuperlayer() }
                hostedLayer = nil
                if let next, next.superlayer == nil, next !== layer {
                    layer.addSublayer(next)
                    hostedLayer = next
                }
            }
            guard let hostedLayer, let viewport else { return }
            let frame = viewport.rect
            if hostedLayer.frame != frame { hostedLayer.frame = frame }
            if hostedLayer.contentsScale != displayScale { hostedLayer.contentsScale = displayScale }
            if let metal = hostedLayer as? CAMetalLayer {
                let pixels = CGSize(width: max(1, (frame.width * displayScale).rounded()),
                                    height: max(1, (frame.height * displayScale).rounded()))
                if metal.drawableSize != pixels { metal.drawableSize = pixels }
            }
        }

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext(), let viewport else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: viewport.rect)
            let flipped = content.isFlipped
            context.translateBy(x: viewport.rect.minX, y: flipped ? viewport.rect.minY : viewport.rect.maxY)
            context.scaleBy(x: viewport.scale, y: flipped ? viewport.scale : -viewport.scale)
            content.needsDisplay = false
            content.draw(content.bounds)
        }

        private func send(_ event: DeckMacEvent) {
            switch event.type {
            case .leftMouseDown: content.mouseDown(with: event)
            case .leftMouseDragged: content.mouseDragged(with: event)
            case .leftMouseUp: content.mouseUp(with: event)
            case .mouseMoved: content.mouseMoved(with: event)
            case .keyDown: content.keyDown(with: event)
            case .keyUp: content.keyUp(with: event)
            }
        }

        func releaseInput() { for event in input.releaseAll() { send(event) } }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { releaseInput() }
            return resigned
        }

        func pointer(_ kind: DeckMacEvent.Kind, at point: CGPoint, clicks: Int = 1) {
            guard let p = viewport?.windowPoint(point, captured: input.drag != nil) else {
                if kind == .leftMouseUp { endDrag() }
                return
            }
            if let event = input.pointer(kind, point: p, clicks: clicks) { send(event) }
        }

        private func endDrag() {
            if let point = input.drag, let event = input.pointer(.leftMouseUp, point: point) { send(event) }
        }

        @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
            if gesture.state == .began || gesture.state == .changed {
                pointer(.mouseMoved, at: gesture.location(in: self))
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            pointer(.leftMouseDown, at: t.location(in: self), clicks: t.tapCount)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            pointer(.leftMouseDragged, at: t.location(in: self), clicks: t.tapCount)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return endDrag() }
            pointer(.leftMouseUp, at: t.location(in: self), clicks: t.tapCount)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { endDrag() }

        @discardableResult func key(_ hid: Int, down: Bool, characters: String, unmodified: String,
                                    flags: UIKeyModifierFlags) -> Bool {
            // UIKit and AppKit use the same six public modifier bits.
            guard let event = input.key(hid, down: down, characters: characters, unmodified: unmodified,
                                        flags: .init(rawValue: UInt(flags.rawValue & 0x3f0000))) else { return false }
            send(event)
            return true
        }

        private func unhandled(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
            presses.filter { press in
                guard let k = press.key else { return true }
                return !key(k.keyCode.rawValue, down: down, characters: k.characters,
                            unmodified: k.charactersIgnoringModifiers, flags: k.modifierFlags)
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = unhandled(presses, down: true)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
        }
        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = unhandled(presses, down: false)
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }
        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = unhandled(presses, down: false)
            if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        }
    }
}
#endif
