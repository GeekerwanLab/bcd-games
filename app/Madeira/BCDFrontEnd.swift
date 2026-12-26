// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// BCD modifications: Edition navigation styling, 2026-12-03.
// BCD modifications: storefront catalog and controller tab navigation, 2026-12-04.
// Portions copyright 2026 creeper4004: colour profiles and Settings > Appearance, from thebcd69/bcd-games pull request #27; GPL-3.0-only, modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// BCD's interface: the shell around Home, Library and Downloads (docs/BCD-UI-ARCHITECTURE.md).
struct BCDFrontEnd: View {
    let store: BCDStore
    var tab: BCDTab = .home
    var focus: BCDFocus? = nil
    var body: some View {
        if BCDDuoFeatures.active {
            BCDDuoFrontEnd(store: store, tab: tab, focus: focus)
        } else {
            DeckRoot(store: store, initial: tab, suppliedFocus: focus)
        }
    }
}

enum BCDTab: String, CaseIterable, Identifiable {
    case home, library, store, downloads
    static var classic: [Self] { allCases.filter { $0 != .store } }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Home"
        case .library: return "Library"
        case .store: return "Store"
        case .downloads: return "Downloads"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .library: return "square.grid.2x2.fill"
        case .store: return "bag.fill"
        case .downloads: return "arrow.down.circle.fill"
        }
    }
}

// Native Duo navigation; the original interface above remains the fallback.
private enum BCDDuoTab: String, CaseIterable, Identifiable {
    case home, library, store, downloads, settings
    static var visible: [Self] { BCDInterfaceDesign.isEdition ? allCases : allCases.filter { $0 != .store } }
    var id: String { rawValue }
    var title: String { self == .settings ? "Settings" : BCDTab(rawValue: rawValue)!.title }
    var symbol: String { self == .settings ? "gearshape.fill" : BCDTab(rawValue: rawValue)!.symbol }
}
/// Only the bar moves. The content keeps its place in the SwiftUI tree, including
/// the native Duo navigation stacks, and keeps its own reading and gesture directions.
/// Issue #97 (iPhone Duo outer display portrait): when a vertical rail shares an edge with a wide
/// vertical system status/dock strip (`sideInset >= 64` while `height > width`), dock the rail inside
/// that strip below the system clock/status controls (with overflow scrolling if constrained) instead
/// of placing a second column beside it. Every other device and orientation has `sideInset < 64` or
/// `width >= height` and keeps its exact layout.
private struct BCDArcadeStripMetrics: Equatable {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
}

private struct BCDArcadeNavigation<Content: View>: View {
    var shown = true
    let selected: BCDDuoTab
    let downloads: Int
    let select: (BCDDuoTab) -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.layoutDirection) private var direction
    @Environment(\.bcdLayout) private var layout
    @State private var metrics = BCDArcadeStripMetrics()

    private var position: BCDInterfaceDesign.RailPosition { BCDInterfaceDesign.shared.railPosition }
    private var onRight: Bool { position != .left }
    private var leading: Bool { onRight == (direction == .rightToLeft) }
    private var horizontal: Bool { position.isHorizontal }
    private var beforeContent: Bool { horizontal ? position == .top : leading }
    private var backgroundEdges: Edge.Set {
        if horizontal { return [position == .top ? .top : .bottom, .leading, .trailing] }
        return [.top, .bottom, leading ? .leading : .trailing]
    }

    private var sideInset: CGFloat { leading ? metrics.leading : metrics.trailing }
    private var dockInSystemStrip: Bool {
        shown && !horizontal && metrics.height > metrics.width && sideInset >= 64
    }

    var body: some View {
        let arrangement = horizontal ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let sideEdge: Edge.Set = leading ? .leading : .trailing
        arrangement {
            if shown && !dockInSystemStrip && beforeContent { rail }
            content()
            if shown && !dockInSystemStrip && !beforeContent { rail }
        }
        .onGeometryChange(for: BCDArcadeStripMetrics.self) { proxy in
            BCDArcadeStripMetrics(
                width: proxy.size.width,
                height: proxy.size.height,
                leading: proxy.safeAreaInsets.leading,
                trailing: proxy.safeAreaInsets.trailing,
                top: proxy.safeAreaInsets.top,
                bottom: proxy.safeAreaInsets.bottom
            )
        } action: { metrics = $0 }
        .overlay(alignment: leading ? .topLeading : .topTrailing) {
            if dockInSystemStrip {
                ZStack(alignment: leading ? .topLeading : .topTrailing) {
                    Color.clear.allowsHitTesting(false)
                    duoDockedRail(stripWidth: sideInset, topInset: metrics.top, bottomInset: metrics.bottom)
                }
                .ignoresSafeArea(edges: [sideEdge, .top, .bottom])
            }
        }
    }

    private func duoDockedRail(stripWidth: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        // Reserve room for the Duo vertical system status controls (clock + battery/signal ring) at the top
        // of the strip, and fall back to vertical scrolling if system controls or Live Activities reduce the
        // remaining height below the natural pill height.
        let statusBottom = Self.duoVerticalStatusBottom(stripWidth: stripWidth, leading: leading)
        let systemClearance = max(172, topInset + 156, statusBottom)
        let pillWidth = min(max(stripWidth - 22, 52), 58)
        let buttons = VStack(spacing: 2) {
            ForEach(BCDDuoTab.allCases) { item in button(item) }
        }
        .padding(.vertical, 8)
        .frame(width: pillWidth)
        return VStack(spacing: 0) {
            Color.clear.frame(height: systemClearance).allowsHitTesting(false)
            ViewThatFits(in: .vertical) {
                buttons
                ScrollView(.vertical, showsIndicators: false) {
                    buttons
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: pillWidth)
            .bcdArcadeGlass(in: RoundedRectangle(cornerRadius: 24).inset(by: 2), tint: BCDEdition.rail, interactive: false) {
                RoundedRectangle(cornerRadius: 24).fill(BCDEdition.rail)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, max(bottomInset, 22))
        .frame(width: stripWidth, alignment: .center)
        .accessibilityElement(children: .contain)
    }

    private static func duoVerticalStatusBottom(stripWidth: CGFloat, leading: Bool) -> CGFloat {
        #if os(iOS)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let status = scene.statusBarManager?.statusBarFrame,
              !status.isEmpty,
              status.width <= stripWidth + 24 else { return 0 }
        let onEdge = leading ? status.minX <= stripWidth + 8 : status.maxX >= (scene.coordinateSpace.bounds.width - stripWidth - 8)
        return onEdge ? status.maxY + 14 : 0
        #else
        return 0
        #endif
    }

    private var rail: some View {
        let arrangement = horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 0))
        let thickness: CGFloat = horizontal || layout == .phonePortrait ? 52 : 64
        return arrangement {
            ForEach(BCDDuoTab.allCases) { item in button(item) }
        }
        .frame(width: horizontal ? nil : thickness, height: horizontal ? thickness : nil)
        .frame(maxWidth: horizontal ? .infinity : nil, maxHeight: horizontal ? nil : .infinity, alignment: .center)
        .bcdArcadeGlass(in: RoundedRectangle(cornerRadius: 24).inset(by: 2), tint: BCDEdition.rail, interactive: false) {
            BCDEdition.rail.ignoresSafeArea(edges: backgroundEdges)
        }
        .accessibilityElement(children: .contain)
    }

    private var selectionEdge: Alignment {
        horizontal ? (position == .top ? .bottom : .top) : (leading ? .trailing : .leading)
    }

    private func button(_ item: BCDDuoTab) -> some View {
        let active = item == selected
        return Button { withAnimation(.easeOut(duration: 0.18)) { select(item) } } label: {
            Image(systemName: item.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? BCDEdition.rail : BCDEdition.onRail)
                .frame(width: 44, height: 44)
                .background {
                    if active { RoundedRectangle(cornerRadius: 9).fill(BCDEdition.onRail) }
                    else if let backing = BCDThemeStore.shared.railIconBacking {
                        RoundedRectangle(cornerRadius: 10).fill(backing.color).frame(width: 32, height: 32)
                    }
                }
                .overlay(alignment: selectionEdge) {
                    if active {
                        RoundedRectangle(cornerRadius: 1).fill(BCDEdition.orange)
                            .frame(width: horizontal ? 23 : 3, height: horizontal ? 3 : 23)
                            .offset(x: horizontal ? 0 : (onRight ? -4 : 4),
                                    y: horizontal ? (position == .top ? -4 : 4) : 0)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: horizontal || leading ? .topTrailing : .topLeading) {
                    if item == .downloads && downloads > 0 {
                        Text("\(downloads)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                            .foregroundStyle(Color.black).padding(.horizontal, 4).frame(minWidth: 17, minHeight: 17)
                            .background(BCDEdition.orange, in: Capsule()).offset(y: -3).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("arcade.bar." + item.rawValue)
        .accessibilityValue(item == .downloads && downloads > 0 ? "\(downloads)" : "")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct BCDDuoFrontEnd: View {
    @ObservedObject var store: BCDStore
    @StateObject private var focus: BCDFocus
    @State private var tab: BCDDuoTab
    /// The section Settings opens at (the update chip's Updates); nil is its list.
    @State private var settingsSection: BCDSettingsSection?
    @State private var settingsRequest = 0
    /// Y on the library tab: each press opens or closes its search.
    @State private var librarySearch = 0
    @State private var storeSearch = 0
    /// The menus over the shell (BCDMenu.swift): a game's, on a long press or X, and the library's sort.
    /// A plain reference: the screens only call it; the overlay (BCDMenuHost) is what observes it.
    @State private var cardMenu = BCDMenuModel()
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    init(store: BCDStore, tab: BCDTab = .home, focus: BCDFocus? = nil) {
        self.store = store
        let initialTab: BCDTab = tab == .store && !BCDInterfaceDesign.isEdition ? .library : tab
        _tab = State(initialValue: BCDDuoTab(rawValue: initialTab.rawValue)!)
        _focus = StateObject(wrappedValue: focus ?? BCDFocus())
    }

    private var layout: BCDLayout { BCDLayout.of(horizontal: horizontal, vertical: vertical) }

    /// The hint bar under the screen: a controller was the last input and the screen has buttons.
    /// (Never on an upright iPhone, which has the tab bar there.) The screens read it as `\.bcdHintBar`.
    private var hintBarShown: Bool { focus.controllerActive && !focus.hints.isEmpty }
    private var hideTabsForController: Bool { focus.controllerActive && (!focus.layerOpen || tab == .settings) }

    private var usesArcadeBar: Bool { BCDInterfaceDesign.isEdition && BCDInterfaceDesign.shared.railPosition != .system }
    private var controllerTabsAtBottom: Bool { usesArcadeBar && BCDInterfaceDesign.shared.railPosition == .bottom }

    var body: some View {
        Group {
            if store.inGame {
                Color.black.ignoresSafeArea()
            } else {
                shell
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("BCDDesktopDidQuit"))) { _ in
            select(.home)
        }
        .onChange(of: store.restartMessage) { _, message in
            guard let message else { return }
            store.restartMessage = nil
            cardMenu.confirm(BCDGameQuestion(title: "Close GLaDiOS to restart?", message: message,
                confirm: "Close GLaDiOS", destructive: false, defaultCancel: true)) { store.closeForRestart?() }
        }
        // A touch only needs to hand control back after gamepad input. An active ancestor
        // recognizer can otherwise consume the first tap on UIKit's expanded sidebar.
        .simultaneousGesture(TapGesture().onEnded { focus.touched() }, isEnabled: focus.controllerActive && !store.inGame)
        .onChange(of: store.inGame) { _, playing in
            focus.enabled = !playing
            // The game gets the memory the pictures held; they decode again afterwards.
            if playing { BCDArt.shared.purge() }
        }
    }

    private var shell: some View {
        VStack(spacing: 0) {
            if hideTabsForController && !controllerTabsAtBottom { controllerTabs }
            // Reserve actual layout space: TabView's UIKit containers do not
            // consistently propagate an ancestor's safe-area inset to pages.
            BCDArcadeNavigation(shown: usesArcadeBar && !hideTabsForController, selected: tab,
                                downloads: store.downloads.count, select: select) {
                nativeTabs.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if hideTabsForController && controllerTabsAtBottom { controllerTabs }
        }
            .background((BCDInterfaceDesign.isEdition ? BCDEdition.paper : BCDStyle.ground).ignoresSafeArea())
            .coordinateSpace(name: BCDFocus.space)
            .modifier(BCDMenuHost(model: cardMenu))
            .environment(\.bcdLayout, layout)
            .environment(\.bcdHintBar, hintBarShown)
            .environmentObject(focus)
            .environmentObject(store)
            .environment(\.bcdMenu, cardMenu)
            .foregroundStyle(BCDStyle.text)
            // The native sidebar draws white selected titles. Use the action fill there;
            // the pages keep the lighter link color on dark paper.
            .tint(BCDInterfaceDesign.isEdition && BCDEdition.colorScheme == .dark ? BCDStyle.violet : BCDStyle.lavender)
            .preferredColorScheme(BCDEdition.colorScheme)
            .onAppear { focus.scope(to: tab.rawValue + "."); cardMenu.store = store; installButtons() }
            .onChange(of: BCDInterfaceDesign.isEdition) { _, edition in
                if !edition && tab == .store { select(.library) }
            }
            .onChange(of: tab) { _, _ in DispatchQueue.main.async { installButtons() } }
            .onChange(of: focus.focused) { _, _ in installButtons() }
    }

    /// System tabs own their glass and placement: a sidebar on the inner display,
    /// vertical bars where Duo requires them, and standard tabs on other phones.
    /// build 1006 (ZMM36T): when BCD's own Arcade rail (or controller tabs) replaces the
    /// system navigation, switch TabView to .tabBarOnly so UIKit does not render a second
    /// system sidebar or stray sidebar-toggle chrome alongside BCDArcadeNavigation.
    @ViewBuilder private var nativeTabs: some View {
        let tabs = TabView(selection: Binding(get: { tab }, set: select)) {
            ForEach(BCDDuoTab.visible) { item in
                Tab(item.title, systemImage: item.symbol, value: item) {
                    page(item)
                        .tint(BCDStyle.lavender)
                        .toolbarVisibility(usesArcadeBar || hideTabsForController ? .hidden : .visible, for: .tabBar)
                }
                .badge(item == .downloads ? store.downloads.count : 0)
            }
        }
        if usesArcadeBar || hideTabsForController {
            tabs.tabViewStyle(.tabBarOnly)
        } else {
            tabs
                .tabViewStyle(.sidebarAdaptable)
                .defaultAdaptableTabBarPlacement(.sidebar)
                .tabViewSidebarHeader {
                    if !BCDInterfaceDesign.isEdition {
                        Label { Text(verbatim: "GLaDiOS") } icon: { DeckMark().frame(width: 30, height: 30) }
                            .font(.title2.bold()).padding(.vertical, 12)
                    }
                }
                .tabViewSidebarFooter {
                    jitStatus.padding(.vertical, 10)
                }
        }
    }

    @ViewBuilder private func page(_ item: BCDDuoTab) -> some View {
        if item == .settings {
            BCDDuoSettingsRoot(store: store, close: { select(.home) }, section: settingsSection, requestID: settingsRequest,
                               active: tab == .settings, cycleTabs: cycle)
        } else {
        NavigationStack {
            GeometryReader { proxy in
                // A sidebar can leave a compact content column in a regular window.
                // Adapt that content without changing the system tab bar traits.
                let pageLayout = BCDLayout.of(horizontal: proxy.size.width < 700 ? .compact : horizontal,
                                              vertical: vertical)
                VStack(spacing: 0) {
                    if BCDInterfaceDesign.isEdition {
                        // The outer display's native toolbar compresses custom items
                        // to an ellipsis when Library also offers search and actions.
                        BCDArcadeFlow(trailing: true, gap: 8) {
                            arcadeStatus
                        }
                        .padding(.horizontal, pageLayout.gutter).padding(.vertical, 4)
                    }
                    content(for: item)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    if hintBarShown { hintBar }
                }
                .environment(\.bcdLayout, pageLayout)
                .background {
                    if BCDInterfaceDesign.isEdition && (item == .home || item == .library || item == .store) { BCDArcadePageBackdrop() }
                    else { BCDBackdrop() }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                if !BCDInterfaceDesign.isEdition {
                    ToolbarItem(placement: .topBarLeading) { jitStatus }
                }
                // 2026-11-20 (the iPhone Duo simulator): in the system's glass the chip's white words sat on a pale lavender
                // capsule and could hardly be read; without the shared glass the chip is the one Home's own bar shows.
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) {
                        BCDUpdateChip { settingsSection = .updates; settingsRequest += 1; select(.settings) }
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        BCDUpdateChip { settingsSection = .updates; settingsRequest += 1; select(.settings) }
                    }
                }
            }
        }
        }
    }

    @ViewBuilder private func content(for item: BCDDuoTab) -> some View {
        switch item {
        case .home: BCDHomeView(desktopAsUtility: true, openLibrary: { select(.library) }, openDownloads: { select(.downloads) })
        case .library: BCDDuoLibraryView(searchRequest: librarySearch)
        case .store: BCDStoreCatalogView(searchRequest: storeSearch)
        case .downloads: BCDDownloadsView(nativeControllerNavigation: true)
        case .settings: EmptyView()
        }
    }

    private func installButtons() {
        // A page or menu over the shell has its own buttons; Settings sets its own too.
        guard !focus.layerOpen, tab != .settings else { return }
        var list: [(BCDHint, () -> Void)] = [
            (BCDHint(button: .leftShoulder, title: "Previous"), { cycle(-1) }),
            (BCDHint(button: .rightShoulder, title: "Next"), { cycle(1) }),
            (BCDHint(button: .a, title: tab == .downloads ? "Pause or resume" : "Open"), {}),
        ]
        // The library's search: Y opens it (and closes it again).
        if tab == .library { list.append((BCDHint(button: .y, title: "Search"), { librarySearch += 1 })) }
        if tab == .store { list.append((BCDHint(button: .y, title: "Search"), { storeSearch += 1 })) }
        // A game's menu: X while the ring is on its card (Home's recent games and Continue playing, the Library's grid).
        if tab != .downloads, let game = BCDMenuModel.gameID(focused: focus.focused, store: store) {
            list.append((BCDHint(button: .x, title: "Menu"), { cardMenu.showCard(game) }))
        }
        list.append((BCDHint(button: .menu, title: "Settings"), { openSettings() }))
        focus.setHandlers(list)
    }

    private func select(_ next: BCDDuoTab) {
        guard next != tab else { return }
        BCDDuoPageOwner.end()
        focus.scope(to: next.rawValue + ".")
        tab = next
    }

    private func openSettings() { select(.settings) }

    private func cycle(_ step: Int) {
        let all = BCDDuoTab.visible
        let index = ((all.firstIndex(of: tab) ?? 0) + step + all.count) % all.count
        withAnimation(.easeOut(duration: 0.18)) { select(all[index]) }
    }

    // MARK: Native navigation controls

    @ViewBuilder private var arcadeStatus: some View {
        jitStatus.labelStyle(.titleAndIcon).fixedSize()
        if let limit = store.system.memoryLimitBytes {
            BCDStatusChip(text: "Memory \(BCDFormat.bytes(limit))",
                          color: store.system.increasedMemoryLimit ? BCDStyle.mint : BCDStyle.amber)
                .fixedSize()
                .accessibilityIdentifier("bcd.status.memory")
        }
    }

    @ViewBuilder private var jitStatus: some View {
        let ready = store.system.jit == .on
        let title = ready ? "JIT on" : store.system.jit == .waiting ? "JIT…" : "JIT off"
        let label = Group {
            if BCDInterfaceDesign.isEdition {
                BCDStatusChip(text: title, color: ready ? BCDStyle.mint : BCDStyle.amber)
            } else {
                Label(title, systemImage: ready ? "bolt.fill" : "bolt.slash")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ready ? BCDStyle.mint : BCDStyle.textSoft)
            }
        }
        // Build 655 (owner, 2026-11-11): "JIT off" runs Enable JIT here too, as on the classic Home.
        if store.system.jit == .off {
            Button { store.actions?.enableJIT() } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("JIT is off. Turn JIT on")
                .accessibilityIdentifier("bcd.duo.jit-chip")
        } else {
            label.accessibilityLabel(ready ? "JIT is enabled" : "JIT is not enabled")
        }
    }

    /// The system bar yields space to gamepad browsing, but destinations remain visible.
    private var controllerTabs: some View {
        let canCycle = focus.hints.contains { $0.button == .leftShoulder }
            && focus.hints.contains { $0.button == .rightShoulder }
        return HStack(spacing: 8) {
            Text("LB").font(.caption2.bold()).padding(6).background(BCDStyle.surfaceRaised, in: Capsule())
            ForEach(BCDDuoTab.visible) { item in
                Button { select(item) } label: {
                    Label(item.title, systemImage: item.symbol)
                        .font(.caption.weight(tab == item ? .bold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(BCDInterfaceDesign.isEdition && tab == item ? BCDStyle.onAccent : BCDStyle.text)
                        .background(tab == item ? BCDStyle.violet : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canCycle)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Text("RB").font(.caption2.bold()).padding(6).background(BCDStyle.surfaceRaised, in: Capsule())
        }
        .foregroundStyle(BCDStyle.text)
        .opacity(canCycle ? 1 : 0.55)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(BCDStyle.ground)
        .overlay(alignment: controllerTabsAtBottom ? .top : .bottom) { Rectangle().fill(BCDStyle.stroke).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main tabs. Use the left and right shoulder buttons to switch.")
    }

    private var hintBar: some View {
        HStack(spacing: 22) {
            Spacer()
            ForEach(focus.hints.filter { $0.button != .leftShoulder && $0.button != .rightShoulder }) { BCDHintView(hint: $0) }
        }
        .opacity(focus.layerOpen ? 0 : 1)
        .padding(.horizontal, layout.gutter).frame(height: 40)
        .background(BCDStyle.ground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(BCDStyle.stroke).frame(height: 1) }
    }
}
