// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Editing is modal. Only the editor uses a solid backing.
private struct DeckEditorSurface: View {
    var body: some View {
        let shell = RoundedRectangle(cornerRadius: 20, style: .continuous)
        shell.fill(LinearGradient(colors: [DeckInk.inset, DeckInk.base],
                                  startPoint: .top, endPoint: .bottom))
            .opacity(0.94)
            .overlay(shell.strokeBorder(Color.white.opacity(0.21), lineWidth: 1))
            .shadow(color: .black.opacity(0.32), radius: 7, y: 3)
            .allowsHitTesting(false)
    }
}

private struct DeckToolButton: View {
    let id: String
    let symbol: String
    let name: String
    var label = true
    var selected = false
    var primary = false
    var enabled = true
    var width: CGFloat = 84
    let perform: () -> Void

    var body: some View {
        Button {
            BCDTouchHaptic.tap()
            perform()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: label ? 16 : 18, weight: .semibold))
                    .frame(width: 22)
                if label {
                    Text(verbatim: name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(selected && !primary ? DeckInk.active : Color.white)
            .frame(width: width, height: DeckPlayLayout.button)
            .background(primary ? DeckInk.blue : selected ? DeckInk.active.opacity(0.18) : .clear,
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
        .accessibilityIdentifier("session." + id)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension DeckPlayLayout {
    static func controls(_ items: [BCDTouchItem], scale: Double, area: CGRect) -> [CGRect] {
        items.map { item in
            let d = BCDTouchGeometry.diameter(scale: item.scale, layoutScale: scale)
            let shape = BCDTouchGeometry.size(item.shape, diameter: d)
            // Default controls also take touches inside the enclosing button circle.
            let width = max(shape.width, CGFloat(d)), height = max(shape.height, CGFloat(d))
            return CGRect(x: area.minX + item.x * area.width - width / 2,
                          y: area.minY + item.y * area.height - height / 2,
                          width: width, height: height)
        }
    }
}

struct DeckPlayBar: View {
    let viewport: CGSize
    let insets: EdgeInsets
    let visible: Bool
    let showsLayouts: Bool
    var menuSendsEscape = false
    var obstacles: [CGRect] = []
    let report: (CGRect) -> Void
    let keyboard: () -> Void
    let toggleVisible: () -> Void
    let layouts: () -> Void
    let edit: () -> Void
    let menu: () -> Void
    var help: (() -> Void)? = nil

    @AppStorage("bcdMenuButtonX") private var nx = 0.5
    @AppStorage("bcdMenuButtonY") private var ny = 0.0
    @AppStorage("iDeck.playBar.folded") private var folded = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var drag = CGSize.zero

    private func placement(_ anchor: CGPoint, shift: CGSize = .zero) -> DeckPlayLayout {
        let safe = CGRect(x: insets.leading, y: insets.top,
                          width: max(0, viewport.width - insets.leading - insets.trailing),
                          height: max(0, viewport.height - insets.top - insets.bottom))
        return DeckPlayLayout(viewport: viewport, safe: safe, anchor: anchor,
                              shift: shift, collapsed: folded, layouts: showsLayouts, help: help != nil, avoiding: obstacles)
    }

    var body: some View {
        let base = placement(CGPoint(x: nx, y: ny))
        let view = drag == .zero ? base : placement(base.moved(by: .zero, in: viewport), shift: drag)
        HStack(spacing: 0) {
            ForEach(view.tools, id: \.rawValue) { tool in
                button(tool)
            }
        }
        .opacity(reduceTransparency || contrast == .increased || drag != .zero ? 1 : (folded ? 0.60 : 0.82))
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                state = value.translation
            }
            .onEnded { value in
                let placed = placement(base.moved(by: .zero, in: viewport), shift: value.translation)
                let end = placed.moved(by: .zero, in: viewport)
                nx = end.x
                ny = end.y
            })
        .position(x: view.frame.midX, y: view.frame.midY)
        .onChange(of: view.frame, initial: true) { _, frame in report(frame) }
        .onDisappear { report(.zero) }
    }

    /// The shadow hugs the symbol so bright and dark games can both show through.
    /// There is no plate, material, animation loop or fade timer over the game.
    private func button(_ tool: DeckPlayLayout.Tool) -> some View {
        let item: (symbol: String, title: String, action: () -> Void)
        switch tool {
        case .fold:
            item = (folded ? "chevron.left.2" : "chevron.right.2",
                    folded ? "展开悬浮栏" : "收起悬浮栏", { folded.toggle() })
        case .keyboard: item = ("keyboard", "键盘", keyboard)
        case .pad:
            item = (visible ? "gamecontroller.fill" : "gamecontroller",
                    visible ? "隐藏虚拟手柄" : "显示虚拟手柄", toggleVisible)
        case .layouts: item = ("square.grid.2x2", "选择布局", layouts)
        case .edit: item = ("slider.horizontal.3", "编辑虚拟手柄", edit)
        case .help: item = ("info.circle", "Mac 游戏运行帮助", { help?() })
        case .menu: item = ("line.3.horizontal", menuSendsEscape ? "发送 Esc 键" : "游戏菜单", menu)
        }
        return Button {
            BCDTouchHaptic.tap()
            item.action()
        } label: {
            Group {
                if tool == .menu && menuSendsEscape {
                    Text(verbatim: "Esc").font(.system(size: 14, weight: .semibold))
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: tool == .fold ? 13 : 16, weight: .semibold))
                }
            }
            .foregroundStyle(Color.white)
            .shadow(color: .black.opacity(0.98), radius: 1.3, y: 0.5)
            .frame(width: DeckPlayLayout.button, height: DeckPlayLayout.button)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityIdentifier("session.bar." + tool.rawValue)
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityHint(tool == .fold ? "也可以拖动悬浮栏，调整它在屏幕上的位置。" : "")
    }
}

/// Editing owns the entire overlay, including the area outside the toolbar.
/// Preserve the existing per-control inspector, preset picker and edit baseline.
struct DeckEditBar: View {
    let available: CGFloat
    let hasLayouts: Bool
    let showingLayouts: Bool
    let changed: Bool
    let add: () -> Void
    let layouts: () -> Void
    let revert: () -> Void
    let done: () -> Void

    var body: some View {
        let width = min(89, max(44, floor((available - 16) / (hasLayouts ? 4 : 3))))
        HStack(spacing: 0) {
            DeckToolButton(id: "edit.add", symbol: "plus", name: "添加", label: width >= 68,
                           width: width, perform: add)
            if hasLayouts {
                DeckToolButton(id: "edit.layouts", symbol: "square.grid.2x2", name: "布局",
                               label: width >= 68, selected: showingLayouts, width: width, perform: layouts)
            }
            DeckToolButton(id: "edit.revert", symbol: "arrow.uturn.backward", name: "还原",
                           label: width >= 68, enabled: changed, width: width, perform: revert)
                .accessibilityHint("放弃本轮编辑的改动")
            DeckToolButton(id: "edit.done", symbol: "checkmark", name: "完成", label: width >= 68,
                           primary: true, width: width, perform: done)
                .accessibilityLabel("完成编辑")
        }
        .padding(4)
        .background(DeckEditorSurface())
    }
}

#if !IDECK_MAC_LAB
struct DeckPadToggle: View {
    let visible: Bool
    let prefix: String?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                Label("虚拟手柄", systemImage: "gamecontroller.fill").font(.headline)
                Spacer()
                DeckGameSwitch(on: visible)
            }
            .foregroundStyle(.white).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .bcdTouchFocus(prefix, "visible", radius: 10, action: toggle)
        .accessibilityValue(visible ? "已显示" : "已隐藏")
        .accessibilityIdentifier("session.pad.visible")
    }
}
#endif
