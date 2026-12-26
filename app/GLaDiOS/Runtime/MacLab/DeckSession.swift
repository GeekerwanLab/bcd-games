// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

#if IDECK_MAC_LAB
// Palette and haptic preferences read by the shared controls. This target
// has no Windows library model, game dock or global controller singleton.
enum BCDStyle {
    static let ground = DeckInk.base, text = Color.white, lavender = DeckInk.muted
    static let violet = DeckInk.blue, fuchsia = DeckInk.active, mint = DeckInk.green, alert = Color.red
}

enum BCDTouchFeel {
    static let tint: BCDTouchRGB? = nil
    static let haptics = true
}
#endif

@MainActor @objc(DeckMacSession) final class DeckMacSession: NSObject, DeckSessionBridge {
    static var controlGame: UInt32?
    static var serviceNote: (() -> String?)?
    static var usesPlayerMenu = false
    static var separatesTouchHover = false
    private(set) static var openedWindow = false
    static var firstWindow: (() -> Void)?
    static var issueHandler: ((Int32, Int32) -> Void)?

    static func runtimeIssue(_ kind: Int32, code: Int32) {
        issueHandler?(kind, code)
    }

    fileprivate static func presented() {
        guard !openedWindow else { return }
        openedWindow = true
        firstWindow?()
        firstWindow = nil
    }

    static func mode(panel: CGSize, pixelLimit: Int) -> CGSize {
        let mode = DeckDisplayPolicy.recommended(panel, pixelLimit: pixelLimit)
        return CGSize(width: mode.w, height: mode.h)
    }

    static func attach(to parent: UIViewController, input: UIView & DeckInputTarget) {
        let surface = DeckMacSurface(frame: parent.view.bounds)
        let model = surface.model
        model.touch.target = input
        surface.keyboard.target = input
        model.touch.keyboard = surface.keyboard
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let host = UIHostingController(rootView: DeckMacControls(model: model))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = surface.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addChild(host)
        surface.addSubview(host.view)
        surface.addSubview(surface.keyboard)
        parent.view.addSubview(surface)
        host.didMove(toParent: parent)
    }
}

/// Keep the toolbar and physical pointer usable while fingers are owned by
/// the pad. Hiding it or selecting the keyboard layout restores direct taps.
private final class DeckMacSurface: UIView {
    let model = DeckMacLayout(game: DeckMacSession.controlGame)
    let keyboard = DeckKeyboard()

    override func layoutSubviews() {
        super.layoutSubviews()
        model.resize(bounds.size, safeAreaInsets)
    }
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        model.touch.discardButtons()
        if let window {
            nc.addObserver(self, selector: #selector(closing),
                           name: Notification.Name("GLaDiOSMacWindowWillClose"), object: window)
            if !window.isHidden { DeckMacSession.presented() }
            nc.addObserver(self, selector: #selector(presented), name: UIWindow.didBecomeVisibleNotification, object: window)
            nc.addObserver(self, selector: #selector(interrupted), name: UIWindow.didResignKeyNotification, object: window)
            nc.addObserver(self, selector: #selector(interrupted), name: UIApplication.willResignActiveNotification, object: nil)
        }
    }
    @objc private func presented() { DeckMacSession.presented() }
    @objc private func closing() {
        model.touch.discardButtons()
    }
    @objc private func interrupted() {
        model.touch.releaseButtons()
        keyboard.resignFirstResponder()
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard bounds.contains(point) else { return false }
        if model.editing || model.tuning || model.bar.contains(point) { return true }
        guard model.visible else { return false }
        if model.items.contains(where: { $0.action.isPad }) {
            if let event, event.type == .hover || event.type == .scroll || event.type == .transform ||
                !event.buttonMask.isEmpty || event.allTouches?.contains(where: { $0.type == .indirectPointer }) == true {
                return false
            }
            return true
        }
        return model.items.contains { item in
            let delta = CGPoint(x: point.x - item.x * bounds.width, y: point.y - item.y * bounds.height)
            if let zone = item.ownZone {
                return DeckPadAreas.contains(point, center: CGPoint(x: item.x * bounds.width, y: item.y * bounds.height),
                                             zone: zone, size: bounds.size)
            }
            let diameter = BCDTouchGeometry.diameter(scale: item.scale, layoutScale: model.scale)
            return BCDTouchGeometry.inside(delta, item.shape, diameter: diameter)
        }
    }
}

enum DeckLayoutKind: String, CaseIterable {
    case xbox = "完整手柄"
    case pc = "键盘和鼠标"
    case arrows = "方向键 + Z / X / C"

    var storage: String {
        switch self {
        case .xbox: "controller"
        case .pc: "keyboard"
        case .arrows: "arrows"
        }
    }

    func controls(for screen: ControlPresetScreen) -> [TouchControl] {
        if self == .xbox { return ControlPresetLayout.xbox(for: screen) }
        let keys = ControlPresetLayout.keyboard(for: screen)
        guard self == .arrows else { return keys }
        // Keep the shared keyboard geometry and toolbar clearances. Use
        // named actions, independent of the order of the source controls.
        let change: [ControlAction: ControlAction] = [
            .joystickWASD: .joystickArrows,
            .key(0x20): .key(0x5A), .mouseRight: .key(0x58), .mouseLeft: .key(0x43),
            .key(0x46): .key(0x41), .key(0x52): .key(0x53), .key(0x45): .key(0x44),
            .key(0x51): .key(0x20)
        ]
        return keys.map { source in
            var control = source
            if let mapped = change[source.action] { control.action = mapped }
            return control
        }
    }
}

@MainActor final class DeckMacLayout: ObservableObject, BCDTouchArranging {
    let touch = DeckTouch()
    var bar = CGRect.zero
    @Published var area = CGSize.zero
    @Published var insets = EdgeInsets()
    @Published var scale = 1.0
    @Published var items = [BCDTouchItem]()
    @Published var selected: UUID?
    @Published var visible: Bool
    @Published var editing = false
    @Published var tuning = false
    private(set) var kind: DeckLayoutKind
    private var baseline = [BCDTouchItem]()
    private var start = CGPoint.zero
    var changed: Bool { items != baseline }
    private let preferences: UserDefaults
    private let prefix: String
    private var key: String { prefix + kind.storage }

    // Keep historical defaults as the starting point for every game.
    // Subsequent changes to one game's controls never rewrite that layout.
    init(game: UInt32?, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        prefix = game.map { "GLaDiOS.mac.pad.v1." + String($0) + "." } ?? "iDeck.pad."
        visible = preferences.object(forKey: prefix + "visible") as? Bool ??
            preferences.object(forKey: "iDeck.pad.visible") as? Bool ?? true
        let saved = preferences.string(forKey: prefix + "style")
        let legacy = preferences.string(forKey: "iDeck.pad.style")
        kind = DeckLayoutKind.allCases.first { $0.storage == saved } ??
            DeckLayoutKind(rawValue: saved ?? legacy ?? "") ?? .xbox
    }

    func resize(_ size: CGSize, _ safe: UIEdgeInsets) {
        let edges = EdgeInsets(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right)
        guard size.width > 0, size.height > 0, size != area || edges != insets else { return }
        area = size
        insets = edges
        scale = min(1, min(size.width / 720, size.height / 360))
        if !editing { load() }
    }

    private func load() {
        let screen = ControlPresetScreen(width: area.width, height: area.height, left: insets.leading,
                                         right: insets.trailing, top: insets.top, bottom: insets.bottom)
        let data = preferences.data(forKey: key) ?? preferences.data(forKey: "iDeck.pad." + kind.storage)
        let source = data.flatMap { try? JSONDecoder().decode([TouchControl].self, from: $0) }
            ?? kind.controls(for: screen)
        items = source.map(BCDTouchItem.init(stored:))
        touch.configure(visible ? items : [])
    }

    func setVisible(_ value: Bool) {
        visible = value
        preferences.set(value, forKey: prefix + "visible")
        touch.configure(value ? items : [])
    }
    func choose(_ layout: DeckLayoutKind) {
        kind = layout
        preferences.set(prefix == "iDeck.pad." ? kind.rawValue : kind.storage, forKey: prefix + "style")
        setVisible(true)
        load()
    }
    func edit() {
        touch.keyboard?.resignFirstResponder()
        setVisible(true)
        touch.releaseButtons()
        baseline = items
        selected = nil
        editing = true
    }
    func revert() { items = baseline; selected = nil }
    func finish() {
        if changed, let data = try? JSONEncoder().encode(items.map(\.stored)) {
            preferences.set(data, forKey: key)
        }
        editing = false
        selected = nil
        load()
    }
    func add(_ action: BCDTouchAction) {
        let p = BCDTouchGeometry.addPosition(count: items.count)
        let item = BCDTouchItem(id: UUID(), x: p.x, y: p.y, scale: 0.8, action: action, padLink: nil)
        items.append(item)
        select(item.id)
    }
    func removeSelected() {
        items.removeAll { $0.id == selected }
        selected = nil
    }
    func select(_ id: UUID?) { selected = id }
    func beginDrag(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        select(id)
        start = CGPoint(x: item.x, y: item.y)
    }
    func drag(_ id: UUID, delta: CGSize, screen: CGSize) {
        guard screen.width > 0, screen.height > 0 else { return }
        move(id, x: start.x + delta.width / screen.width, y: start.y + delta.height / screen.height)
    }
    func move(_ id: UUID, x: Double, y: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let d = BCDTouchGeometry.diameter(scale: items[index].scale, layoutScale: scale)
        let size = BCDTouchGeometry.size(items[index].shape, diameter: d)
        items[index].x = max((insets.leading + size.width / 2) / area.width,
                             min(x, 1 - (insets.trailing + size.width / 2) / area.width))
        items[index].y = max((insets.top + size.height / 2) / area.height,
                             min(y, 1 - (insets.bottom + size.height / 2) / area.height))
    }
}

private struct DeckMacControls: View {
    @ObservedObject var model: DeckMacLayout
    @State private var picking = false
    @State private var adding = false
    @State private var help = ""
    @State private var helping = false

    private func showHelp() {
        model.touch.releaseButtons()
        var paragraphs = [String]()
        if let note = DeckMacSession.serviceNote?() { paragraphs.append(note) }
        paragraphs.append("点悬浮栏的手柄图标可隐藏按键、直接触摸画面。点四格图标切换布局，点滑杆图标添加按键。")
        paragraphs.append("请先在游戏内保存再退出。若游戏无响应，可从应用切换器关闭 GLaDiOS，未保存的进度会丢失。")
        help = paragraphs.joined(separator: "\n\n")
        helping = true
    }

    var body: some View {
        let bounds = CGRect(origin: .zero, size: model.area)
        ZStack {
            if model.visible && !model.tuning {
                BCDTouchLayer(items: model.items, screen: model.area, layoutScale: model.scale,
                              opacity: model.editing ? 1 : 0.74, editing: model.editing,
                              selected: model.selected, input: model.touch, arranging: model)
            }
            if model.tuning {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 8) {
                    HStack {
                        Text("右摇杆").font(.headline)
                        Spacer()
                        Button("完成") { model.tuning = false }
                            .font(.headline).foregroundStyle(DeckInk.active).frame(minHeight: 44)
                    }
                    .padding(.horizontal, 14)
                    if let stick = model.items.first(where: { $0.action.padName == "RS" }) {
                        ScrollView {
                            DeckStickSettings(diameter: BCDTouchGeometry.diameter(scale: stick.scale, layoutScale: model.scale))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: 480, maxHeight: 710)
                .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 20))
                .foregroundStyle(.white)
                .padding(.vertical, max(10, max(model.insets.top, model.insets.bottom)))
            } else if model.editing {
                VStack {
                    DeckEditBar(available: model.area.width, hasLayouts: false, showingLayouts: false,
                                changed: model.changed, add: { adding = true }, layouts: {},
                                revert: model.revert, done: model.finish)
                    if model.selected != nil {
                        Button("移除选中按键", role: .destructive, action: model.removeSelected)
                            .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .padding(.top, model.insets.top + 4)
                if adding {
                    DeckMacKeys { action in
                        if let action { model.add(action) }
                        adding = false
                    }
                }
            } else {
                DeckPlayBar(viewport: model.area, insets: model.insets, visible: model.visible,
                            showsLayouts: true, menuSendsEscape: true, obstacles: model.visible ?
                                DeckPlayLayout.controls(model.items, scale: model.scale, area: bounds) : [],
                            report: { model.bar = $0 }, keyboard: { model.touch.keyboard?.toggle() },
                            toggleVisible: { model.setVisible(!model.visible) }, layouts: { picking = true },
                            edit: model.edit, menu: model.touch.tapEscape, help: showHelp)
                .alert("Mac 游戏运行帮助", isPresented: $helping) {
                    Button("知道了", role: .cancel) {}
                } message: { Text(verbatim: help) }
                .confirmationDialog("选择布局", isPresented: $picking) {
                    if model.items.contains(where: { $0.action.padName == "RS" }) {
                        Button("右摇杆设置") {
                            model.touch.releaseButtons()
                            model.tuning = true
                        }
                    }
                    ForEach(DeckLayoutKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { model.choose(kind) }
                    }
                } message: {
                    Text("按游戏保存。横版游戏可试「方向键 + Z / X / C」。完整手柄用左杆发送 WASD，右杆移动光标。隐藏手柄后可直接点按画面。")
                }
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Keep the editor over the same game window and away from the guest's
/// input responder, including while choosing keys on a phone in landscape.
private struct DeckMacKeys: View {
    let choose: (BCDTouchAction?) -> Void
    private static let keys: [Int32] = [
        0x1B, 0x0D, 0x09, 0x20, 0x08, 0x10, 0x11, 0x12, 0x25, 0x26, 0x28, 0x27
    ] + Array(0x41...0x5A) + Array(0x30...0x39)

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { choose(nil) }
            VStack(spacing: 10) {
                HStack {
                    Text("添加按键").font(.headline)
                    Spacer()
                    Button("取消") { choose(nil) }.frame(minHeight: 44)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                        ForEach(Self.keys, id: \.self) { code in
                            key(code == 0x08 ? "退格" : ControlAction.keyLabel(code), .key(code))
                        }
                        key("鼠标左键", .mouseLeft)
                        key("鼠标右键", .mouseRight)
                        key("鼠标中键", .mouseMiddle)
                        key("方向摇杆", .keyStick(.arrows))
                        key("WASD", .keyStick(.wasd))
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 554, maxHeight: 560)
            .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 20))
            .foregroundStyle(.white)
            .padding(16)
        }
    }

    private func key(_ name: String, _ action: BCDTouchAction) -> some View {
        Button { choose(action) } label: {
            Text(name).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}
