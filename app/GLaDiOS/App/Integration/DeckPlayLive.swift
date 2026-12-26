// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import SwiftUI
import UIKit

/// One command surface, two input owners. In the library the front-end
/// keyboard has its own key window and must release modifier keys on close.
struct DeckPlayLive: View {
    let viewport: CGSize
    let insets: EdgeInsets
    let report: (CGRect) -> Void
    let menu: () -> Void
    @ObservedObject private var model = TouchControlsModel.shared
    @ObservedObject private var fold = FoldTabletop.shared

    var body: some View {
        let live = BCDTouchLive.shared
        let area = fold.bottom ?? CGRect(origin: .zero, size: viewport)
        DeckPlayBar(viewport: viewport, insets: insets, visible: model.visible,
                    showsLayouts: TouchControlsOverlay.showsLayoutMenu(model),
                    obstacles: model.visible ? DeckPlayLayout.controls(live.items, scale: model.sizeScale, area: area) : [],
                    report: report, keyboard: {
            if LibraryModel.shared.current == nil { MetalBackedView.toggleKeyboard() }
            else if LibraryKeyboard.window != nil { LibraryKeyboard.hide() }
            else { LibraryKeyboard.show() }
        }, toggleVisible: {
            live.setVisible(!model.visible)
        }, layouts: {
            if LibraryModel.shared.current != nil { LibraryKeyboard.hide() }
            model.deckPicking = true
            live.beginPicking()
        }, edit: {
            if LibraryModel.shared.current != nil { LibraryKeyboard.hide() }
            if !model.visible { live.setVisible(true) }
            live.editControls()
        }, menu: menu)
    }
}

/// Attached to the existing game view. No invisible SwiftUI button or input
/// window is left behind when the player hides the bar.
@MainActor final class DeckMenuHold: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    static func install(on surface: UIView) {
        if let hold = surface.gestureRecognizers?.first(where: { $0 is DeckMenuHold }) {
            hold.cancelsTouchesInView = true
            return
        }
        let hold = DeckMenuHold(target: nil, action: nil)
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.5
        hold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        hold.delaysTouchesBegan = false
        hold.delaysTouchesEnded = false
        hold.delegate = hold
        hold.addTarget(hold, action: #selector(showMenu))
        surface.addGestureRecognizer(hold)
    }

    private var enabledForGame: Bool {
        let library = LibraryModel.shared
        return library.current != nil && !library.deckBar.visible && !library.menu &&
            !library.launching && !library.desktopHome && !TouchControlsModel.shared.editing
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard enabledForGame, let view else { return false }
        return DeckPlayVisibility.acceptsTouch(y: touch.location(in: view).y, safeTop: view.safeAreaInsets.top)
    }

    @objc private func showMenu() {
        guard state == .began, numberOfTouches == 2, enabledForGame else { return }
        BCDTouchHaptic.tap()
        LibraryModel.shared.showMenu()
    }
}
#endif
