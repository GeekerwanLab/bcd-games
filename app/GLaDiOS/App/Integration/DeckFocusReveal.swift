// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

/// ScrollViewReader materializes lazy targets. This lightweight marker lives
/// only under a controller ring. It corrects remaining clipping after layout,
/// including the nested native scroll views used by Form and List.
struct DeckFocusReveal: UIViewRepresentable {
    let key: String
    let animate: Bool
    func makeUIView(context:Context) -> Marker { Marker() }
    func updateUIView(_ marker:Marker,context:Context) {
        marker.animate=animate
        if marker.key != key { marker.key=key;marker.check() }
    }
    static func dismantleUIView(_ marker:Marker,coordinator:()) { marker.cancel() }

    final class Marker:UIView {
        var key = ""
        var animate = true
        private var pass:Task<Void,Never>?
        private var measured=CGSize.zero
        override init(frame:CGRect) {
            super.init(frame:frame)
            isAccessibilityElement=false
            isUserInteractionEnabled=false
            backgroundColor = .clear
        }
        required init?(coder:NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { cancel() } else { check() }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != measured { measured=bounds.size;check() }
        }
        func cancel() { pass?.cancel();pass=nil }
        func check() {
            cancel()
            guard window != nil, !key.isEmpty else {return}
            pass=Task { @MainActor [weak self] in
                // Let SwiftUI finish this transaction before inspecting bounds.
                await Task.yield()
                guard !Task.isCancelled else {return}
                self?.reveal()
                try? await Task.sleep(for:.milliseconds(310))
                guard !Task.isCancelled else {return}
                self?.reveal()
            }
        }

        private func reveal() {
            guard window != nil, !bounds.isEmpty, !isHidden else { return }
            var parent = superview
            while let node=parent {
                parent = node.superview
                guard let scroll=node as? UIScrollView, scroll.isScrollEnabled else {continue}
                if scroll.isDragging || scroll.isDecelerating || scroll.isTracking {return}
                let r=convert(bounds,to:scroll)
                let visible=scroll.bounds
                let pad=scroll.adjustedContentInset
                let detail=key.hasPrefix("game.") && !key.hasPrefix("game.panel.")
                let top:CGFloat=detail ? 58 : 0
                var next=scroll.contentOffset
                let end=scroll.contentSize.height-visible.height+pad.bottom
                if end > -pad.top+1 {
                    let dy=DeckFocusLayout.correction(min:r.minY,max:r.maxY,
                        near:visible.minY+pad.top+top,far:visible.maxY-pad.bottom,margin:11)
                    next.y=min(end,max(-pad.top,next.y+dy))
                }
                if abs(next.y-scroll.contentOffset.y)>1 {
                    scroll.setContentOffset(next,animated:animate && !UIAccessibility.isReduceMotionEnabled)
                }
            }
        }
    }
}


/// Only present while a controller is driving the UI. Watching the window
/// lets us hand control back to touch without a second tap recognizer on
/// every Label inside a List. Always reject the touch, so UIKit alone decides
/// whether it is a row tap, a switch drag or a scroll.
struct DeckTouchHandoff: UIViewRepresentable {
    let focus:BCDFocus
    func makeUIView(context:Context)->Listener { Listener() }
    func updateUIView(_ view:Listener,context:Context) {view.focus=focus}
    static func dismantleUIView(_ view:Listener,coordinator:()) {view.detach()}

    final class Listener:UIView,UIGestureRecognizerDelegate {
        weak var focus:BCDFocus?
        private let listener=UITapGestureRecognizer()
        override init(frame:CGRect) {
            super.init(frame:frame)
            isUserInteractionEnabled=false
            isAccessibilityElement=false
            listener.cancelsTouchesInView=false
            listener.delaysTouchesBegan=false
            listener.delaysTouchesEnded=false
            listener.delegate=self
        }
        required init?(coder:NSCoder) {nil}
        func detach() {listener.view?.removeGestureRecognizer(listener)}
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(listener)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch)->Bool {
            if let focus, focus.controllerActive {
                DispatchQueue.main.async { [weak focus] in focus?.touched() }
            }
            return false
        }
    }
}
