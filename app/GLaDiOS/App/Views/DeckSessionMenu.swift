// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Portions copyright 2026 creeper4004: colour profiles and Settings > Appearance, from thebcd69/bcd-games pull request #27; GPL-3.0-only, modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.
// Based on BCDInGameMenu.swift. Modified for GLaDiOS on 2026-12-22 and 2026-12-23.
import SwiftUI
import UIKit

/// Both the library and desktop supply their actual session model. The menu
/// never pauses, ends or mutates a game just because a panel was presented.
struct BCDInGameMenu: View {
    enum Presentation { case overlay, sheet }

    @ObservedObject var model: BCDSessionMenuModel
    let insets: EdgeInsets
    let presentation: Presentation
    @StateObject private var focus: BCDFocus
    @State private var tab: BCDSessionTab
    @State private var pages: [String]
    @State private var anchors: [String] = []
    @State private var asking: BCDMenuRow?
    @State private var share: Export?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var selection

    init(model: BCDSessionMenuModel, insets: EdgeInsets, presentation: Presentation = .overlay,
         focus: BCDFocus? = nil) {
        self.model = model
        self.insets = insets
        self.presentation = presentation
        _focus = StateObject(wrappedValue: focus ?? BCDFocus(watchControllers: false))
        _tab = State(initialValue: model.initialTab)
        _pages = State(initialValue: model.initialPage.map { [$0] } ?? [])
    }

    private var source: BCDSessionMenuSource { model.source }
    private var topLevel: Bool { pages.isEmpty && asking == nil }
    private var tabsShown: Bool { topLevel && source.tabs.count > 1 }
    private var trail: [String] { [tab.id] + pages + [asking?.id ?? ""] }
    private var sections: [BCDMenuSection] {
        if let id = pages.last { return source.page(id)?.sections ?? [] }
        return source.sections(tab)
    }
    private var rows: [BCDMenuRow] { sections.flatMap(\.rows) }
    private var motion: Animation? { reduce ? nil : .easeOut(duration: 0.18) }
    private static let danger = Color(red: 1, green: 0.53, blue: 0.52)
    private static let tabs: [BCDSessionTab: (String, String)] = [
        .game: ("游戏", "gamecontroller.fill"), .display: ("显示", "display"),
        .controls: ("操控", "dpad.fill"), .tools: ("工具", "wrench.and.screwdriver.fill")
    ]

    var body: some View {
        GeometryReader { geo in
            let sheet = presentation == .sheet
            let bottom = !sheet && geo.size.width < 660 && geo.size.height > geo.size.width
            let short = geo.size.height < 525
            let left = sheet || bottom ? 0 : insets.leading
            let width = sheet || bottom ? geo.size.width :
                min(geo.size.width - insets.trailing, left + min(492, max(375, geo.size.width * 0.405)))
            let height = bottom ? max(0, geo.size.height - max(insets.top + 12, geo.size.height * 0.1)) : geo.size.height
            ZStack(alignment: bottom ? .bottom : .leading) {
                if !sheet {
                    LinearGradient(colors: [.black.opacity(0.53), .black.opacity(0.24)],
                                   startPoint: bottom ? .bottom : .leading, endPoint: bottom ? .top : .trailing)
                        .contentShape(Rectangle())
                        .onTapGesture { if asking == nil { source.close() } else { back() } }
                        .accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    header(compact: short, narrow: width - left < 395)
                    if tabsShown { tabs(narrow: width - left < 410) }
                    Rectangle().fill(DeckInk.line).frame(height: 1)
                    content
                    if focus.controllerActive { hints(compact: short) }
                }
                .padding(.leading, left)
                .padding(.top, bottom || sheet ? 0 : insets.top)
                .padding(.bottom, sheet ? 0 : insets.bottom)
                .frame(width: max(0, width), height: height)
                .background(LinearGradient(colors: [DeckInk.top, DeckInk.base],
                                           startPoint: .top, endPoint: .bottom))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: bottom ? 24 : 0, topTrailingRadius: bottom ? 24 : 0))
                .overlay(alignment: .trailing) {
                    if !sheet && !bottom { Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1) }
                }
                .shadow(color: .black.opacity(0.26), radius: 18, x: 5)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .coordinateSpace(name: BCDFocus.space)
        .accessibilityAddTraits(.isModal)
        .environmentObject(focus)
        .foregroundStyle(.white)
        .tint(DeckInk.active)
        .preferredColorScheme(.dark)
        .background { if focus.controllerActive { DeckTouchHandoff(focus: focus) } }
        .onAppear {
            if let id = model.initialQuestion, let row = rows.first(where: { $0.id == id && $0.confirm != nil }) {
                asking = row
            }
            if model.openedWithPad { focus.press(.options) }
            install()
            restore()
            source.pageShown(pages.last)
        }
        .onChange(of: pages) { _, path in source.pageShown(path.last) }
        .onChange(of: focus.focused) { _, key in
            if key != focus.deckAdjusting { focus.deckAdjusting = nil }
        }
        .onReceive(model.commands, perform: command)
        .onDisappear {
            focus.steer = nil
            focus.setHandlers([])
            source.pageShown(nil)
        }
        .accessibilityAction(.escape) { back() }
        .sheet(item: $share) { ExportSheet(files: $0.files) }
    }

    private func header(compact: Bool, narrow: Bool) -> some View {
        HStack(spacing: compact || narrow ? 10 : 14) {
            if topLevel {
                DeckMark().frame(width: compact ? 35 : 44, height: compact ? 35 : 44)
                    .accessibilityHidden(true)
            } else if asking == nil {
                headerButton("chevron.left", "返回", "menu.back", back)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !compact {
                    HStack(spacing: 7) {
                        if topLevel {
                            Circle().fill(DeckInk.green).frame(width: 7, height: 7)
                            Text(status)
                        } else { Text(verbatim: source.title) }
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(DeckInk.muted).lineLimit(1)
                }
                Text(title)
                    .font(.system(size: compact ? 19 : narrow ? 21 : 24, weight: .bold))
                    .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 2)
            if asking == nil {
                headerButton("xmark", "返回游戏", "menu.close") { source.close() }
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.vertical, compact ? 4 : 17)
    }

    private var status: String {
        source.subtitle.replacingOccurrences(of: "Playing", with: "游戏中")
            .replacingOccurrences(of: "Starting", with: "正在启动")
            .replacingOccurrences(of: " min", with: " 分钟")
            .replacingOccurrences(of: " h", with: " 小时")
    }

    private var title: String {
        if asking != nil { return "确认操作" }
        if let id = pages.last { return source.page(id)?.title ?? source.title }
        return source.title
    }

    private func headerButton(_ symbol: String, _ label: String, _ key: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(DeckPress())
        .bcdFocusable(key, cornerRadius: 22, action: action)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier(key)
    }

    private func tabs(narrow: Bool) -> some View {
        HStack(spacing: 2) {
            if focus.controllerActive && !narrow { shoulder("LB") }
            ForEach(source.tabs) { item in
                let selected = item == tab
                let label = Self.tabs[item] ?? (item.title, "circle")
                let key = "menu.tab." + item.id
                Button { select(item) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: label.1).font(.system(size: 15, weight: .medium))
                        Text(verbatim: label.0).font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(selected ? .white : DeckInk.muted)
                    .lineLimit(1).minimumScaleFactor(0.84)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background { if selected { DeckInk.active.opacity(0.1) } }
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule().fill(DeckInk.active).frame(height: 3)
                                .matchedGeometryEffect(id: "session.tab", in: selection)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .bcdFocusable(key, cornerRadius: 7) { select(item) }
                .accessibilityLabel(Text(verbatim:label.0))
                .accessibilityIdentifier(key)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if focus.controllerActive && !narrow { shoulder("RB") }
        }
        .animation(motion, value: tab)
        .padding(.horizontal, narrow ? 10 : 16)
    }

    private func shoulder(_ name: String) -> some View {
        Text(verbatim: name).font(.system(size: 11, weight: .bold))
            .foregroundStyle(DeckInk.muted).frame(width: 29, height: 19)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(DeckInk.dim, lineWidth: 1))
            .padding(.horizontal, 3).accessibilityHidden(true)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                if let row = asking, let question = row.confirm {
                    confirm(row, question)
                } else if let id = pages.last {
                    if let page = source.page(id) {
                        ForEach(page.sections) { section($0) }
                        if page.kind == .log {
                            BCDLogLines(lines: source.logLines(), size: 10)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                                .id(model.revision)
                        }
                    } else {
                        Text("该项目已关闭，请返回上一页。").foregroundStyle(DeckInk.muted)
                    }
                } else {
                    if tab == .game || tab == .display { DeckMediaLive() }
                    ForEach(source.sections(tab)) { section($0) }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .id(trail)
    }

    private func section(_ value: BCDMenuSection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let heading = value.title, !heading.isEmpty {
                HStack(spacing: 10) {
                    Text(heading).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DeckInk.muted).accessibilityAddTraits(.isHeader)
                    Rectangle().fill(DeckInk.line).frame(height: 1)
                }.padding(.horizontal, 5).padding(.vertical, 4)
            }
            ForEach(value.rows) { row($0) }
        }
    }

    @ViewBuilder private func row(_ item: BCDMenuRow) -> some View {
        let key = "menu.row." + item.id
        switch item.kind {
        case .note(let tone):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol = item.symbol { Image(systemName: symbol) }
                Text(item.title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 13)).foregroundStyle(tone == .soft ? DeckInk.muted : tone.color)
            .padding(.horizontal, 10).padding(.vertical, 5)
        case .custom(let part):
            if let draw = model.custom[part] { draw().padding(14).background(tile(key)) }
        case .choice(let values, let picked):
            choices(item, values, key: key) { $0 == picked }
        case .multi(let values, let picked):
            choices(item, values, key: key) { picked.contains($0) }
        case .slider(let value, let range, let step, let description):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    titles(item)
                    Spacer(minLength: 8)
                    Text(verbatim: description).monospacedDigit().font(.subheadline.bold())
                        .foregroundStyle(DeckInk.active)
                }.accessibilityHidden(true)
                Slider(value: Binding(get: { value }, set: { number in
                    if item.enabled { run { source.slide(item.id, number) } }
                }), in: range, step: max(step, 0.0001))
                .frame(minHeight: 44)
                .accessibilityLabel(Text(item.title))
                .accessibilityValue(Text(verbatim:description))
                .accessibilityHint(Text(item.detail ?? ""))
            }
            .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 4)
            .background(tile(key))
            .disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45)
            .bcdFocusable(key, enabled: item.enabled, cornerRadius: 11) { startEditing(key) }
            .accessibilityIdentifier(key)
        default:
            action(item, key: key)
        }
    }

    private func tile(_ key: String) -> some View {
        let selected = focus.controllerActive && focus.focused == key
        return RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(selected ? DeckInk.blue.opacity(0.4) : Color.white.opacity(0.063))
    }

    private func titles(_ item: BCDMenuRow, danger: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(danger ? Self.danger : .white)
            if let detail = item.detail, !detail.isEmpty {
                Text(detail).font(.system(size: 13)).foregroundStyle(DeckInk.muted)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ item: BCDMenuRow, key: String) -> some View {
        let destructive = item.isDanger
        let primary = item.isPrimary
        let enabled = item.canPress
        return Button { activate(item) } label: {
            HStack(spacing: 12) {
                if let data = item.picture, let picture = UIImage(data: data) {
                    Image(uiImage: picture).resizable().scaledToFit().frame(width: 64, height: 40)
                        .background(.black).clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                } else if let symbol = item.symbol ?? item.defaultIcon {
                    Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                        .foregroundStyle(destructive ? Self.danger : primary ? .white : DeckInk.active)
                        .frame(width: 24).accessibilityHidden(true)
                }
                titles(item, danger: destructive)
                Spacer(minLength: 2)
                trailing(item)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: primary ? 56 : 52)
            .background {
                if primary {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LinearGradient(colors: [DeckInk.blue, Color(red: 0.03, green: 0.36, blue: 0.67)],
                                             startPoint: .leading, endPoint: .trailing))
                } else { tile(key) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress()).disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .bcdFocusable(key, enabled: enabled, cornerRadius: 11) {
            // Actions registered on appearance must not replay an old toggle
            // value, stale file list or obsolete quit confirmation.
            if let current = rows.first(where: { $0.id == item.id }) { activate(current) }
        }
        .accessibilityIdentifier(key)
        .accessibilityValue(Text(verbatim: item.spokenState))
        .accessibilityAddTraits(item.kind == .pick(selected: true) ? .isSelected : [])
    }

    @ViewBuilder private func trailing(_ item: BCDMenuRow) -> some View {
        switch item.kind {
        case .page(_, let value):
            if let value, !value.isEmpty {
                Text(value).font(.subheadline).foregroundStyle(DeckInk.muted)
                    .lineLimit(2).multilineTextAlignment(.trailing).layoutPriority(-1)
            }
            chevron
        case .pick(let selected):
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? DeckInk.active : DeckInk.dim)
        case .toggle(let on):
            DeckGameSwitch(on: on)
        case .share: Image(systemName: "square.and.arrow.up").foregroundStyle(DeckInk.muted)
        case .action(let primary, _):
            if primary { Image(systemName: "arrow.right").font(.headline) }
            else if item.confirm != nil { chevron }
        default: EmptyView()
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(DeckInk.dim)
    }

    private func choices(_ item: BCDMenuRow, _ options: [BCDChoice], key: String,
                         selected: @escaping (String) -> Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            titles(item)
            BCDChipFlow(spacing: 6) {
                ForEach(options) { option in
                    let on = selected(option.id)
                    let target = key + "." + option.id
                    Button { choose(item, option) } label: {
                        HStack(spacing: 5) {
                            if on { Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true) }
                            Text(option.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                        }
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(on ? DeckInk.blue : DeckInk.inset, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DeckPress())
                    .bcdFocusable(target, enabled: item.enabled, cornerRadius: 9) { choose(item, option) }
                    .accessibilityLabel(Text(item.title) + Text("，") + Text(option.title))
                    .accessibilityIdentifier(target)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tile(key))
        .disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45)
    }

    private func confirm(_ item: BCDMenuRow, _ question: BCDConfirm) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(question.title, systemImage: "exclamationmark.triangle")
                .font(.title3.bold()).foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if !question.message.isEmpty {
                Text(question.message).foregroundStyle(DeckInk.muted).font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(question.answers) { answer in
                let key = "menu.confirm." + answer.id
                Button { reply(item, answer.id) } label: {
                    Text(answer.title).font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(answer.destructive ? Color(red: 0.63, green: 0.18, blue: 0.2) : DeckInk.blue,
                                    in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(DeckPress())
                .bcdFocusable(key, cornerRadius: 11) { reply(item, answer.id) }
                .accessibilityIdentifier(key)
            }
            Button(action: back) {
                Text("取消").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(tile("menu.confirm.cancel"))
            }
            .buttonStyle(DeckPress())
            .bcdFocusable("menu.confirm.cancel", cornerRadius: 11, action: back)
            .accessibilityIdentifier("menu.confirm.cancel")
        }
        .padding(6)
    }
}

private extension BCDInGameMenu {
    struct Export: Identifiable {
        let id = UUID()
        let files: [URL]
    }

    struct ExportSheet: UIViewControllerRepresentable {
        let files: [URL]
        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: files, applicationActivities: nil)
        }
        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }

    func run(_ operation: () -> Void) {
        operation()
        model.changed()
    }

    func activate(_ row: BCDMenuRow) {
        guard row.canPress, asking == nil else { return }
        if row.confirm != nil {
            asking = row
            restore()
            return
        }
        switch row.kind {
        case .pick:
            guard let id = pages.last else { return }
            run { source.choose(id, row.id) }
            back()
        case .page(let id, _):
            anchors.append("menu.row." + row.id)
            pages.append(id)
            restore()
        case .action: run { source.act(row.id) }
        case .toggle(let on): run { source.toggle(row.id, !on) }
        case .share(let files): share = Export(files: files)
        default: break
        }
    }

    func choose(_ item: BCDMenuRow, _ option: BCDChoice) {
        guard item.enabled else { return }
        run { source.choose(item.id, option.id) }
    }

    func reply(_ row: BCDMenuRow, _ answer: String) {
        // A game may have exited or its cloud status changed during the question.
        guard let current = rows.first(where: { $0.id == row.id }), current.enabled,
              current.confirm == row.confirm, asking?.id == row.id else {
            asking = nil
            restore()
            return
        }
        asking = nil
        run { source.answer(row.id, answer) }
        if case .pick = row.kind { back() } else { restore() }
    }

    func back() {
        if share != nil { share = nil; return }
        if focus.deckAdjusting != nil { focus.deckAdjusting = nil; return }
        if focus.hasControl("menu.touch.confirm.cancel") {
            focus.activate("menu.touch.confirm.cancel")
            focus.focused = "menu.touch.layout"
            return
        }
        if !focus.visibleControls("menu.touch.layout.").isEmpty {
            focus.activate("menu.touch.layout")
            focus.focused = "menu.touch.layout"
            return
        }
        if let question = asking {
            asking = nil
            restore("menu.row." + question.id)
        } else if !pages.isEmpty {
            pages.removeLast()
            restore(anchors.popLast())
        } else { source.close() }
    }

    func select(_ next: BCDSessionTab) {
        guard topLevel else { return }
        tab = next
        restore()
    }

    func cycle(_ step: Int) {
        let tabs = source.tabs
        guard tabsShown, let index = tabs.firstIndex(of: tab) else { return }
        select(tabs[(index + step + tabs.count) % tabs.count])
    }

    func restore(_ anchor: String? = nil) {
        focus.deckAdjusting = nil
        if asking != nil {
            // Never put a destructive answer underneath a second press of A.
            focus.focused = "menu.confirm.cancel"
            return
        }
        let targets = rows.compactMap { item -> String? in
            guard item.enabled else { return nil }
            let id = "menu.row." + item.id
            switch item.kind {
            case .choice(let options, let selected):
                let value = options.first(where: { $0.id == selected }) ?? options.first
                return value.map { id + "." + $0.id }
            case .multi(let options, _): return options.first.map { id + "." + $0.id }
            case .custom(let part):
                return part == "touch" && model.custom[part] != nil ? "menu.touch.visible" : nil
            case .note: return nil
            default: return item.canPress ? id : nil
            }
        }
        focus.focused = anchor.flatMap { targets.contains($0) ? $0 : nil } ?? targets.first ?? "menu.close"
    }

    func startEditing(_ key: String) {
        focus.deckAdjusting = focus.deckAdjusting == key ? nil : key
    }

    func adjust(_ id: String, _ direction: BCDMove) {
        guard direction == .left || direction == .right else { return }
        if BCDFocusSteppers.step(id, direction) { return }
        guard let item = rows.first(where: { "menu.row." + $0.id == id }), item.enabled,
              case .slider(let value, let range, let size, _) = item.kind else { return }
        let next = min(range.upperBound, max(range.lowerBound, value + (direction == .left ? -size : size)))
        if next != value { run { source.slide(item.id, next) } }
    }

    func install() {
        focus.steer = { direction in move(direction); return true }
        focus.setHandlers([
            (BCDHint(button: .b, title: "返回"), back),
            (BCDHint(button: .menu, title: "返回游戏"), { source.close() }),
            (BCDHint(button: .leftShoulder, title: "上一项"), { cycle(-1) }),
            (BCDHint(button: .rightShoulder, title: "下一项"), { cycle(1) })
        ])
    }

    func command(_ command: BCDSessionCommand) {
        if share != nil {
            if command == .back { share = nil }
            return
        }
        // Mark controller input before dispatching: the first direction counts.
        if !focus.controllerActive {
            focus.press(.options)
            if focus.hasControl("menu.touch.confirm.cancel") { focus.focused = "menu.touch.confirm.cancel" }
        }
        switch command {
        case .up: move(.up)
        case .down: move(.down)
        case .left: move(.left)
        case .right: move(.right)
        case .accept:
            if let key = focus.focused, focus.hasControl(key) { focus.press(.a) }
            else { restore() }
        case .back: back()
        case .previousTab: cycle(-1)
        case .nextTab: cycle(1)
        case .menu: source.close()
        }
    }

    func move(_ input: BCDMove) {
        guard let key = focus.focused, focus.hasControl(key) else { restore(); return }
        if key == focus.deckAdjusting {
            adjust(key, input)
            return
        }
        let tabKey = "menu.tab." + tab.id
        if key == "menu.close" || key == "menu.back" {
            if input == .down {
                if tabsShown { focus.focused = tabKey } else { restore() }
            } else if input == .left && !topLevel { focus.focused = "menu.back" }
            else if input == .right { focus.focused = "menu.close" }
            return
        }
        if key.hasPrefix("menu.tab.") {
            let tabs = source.tabs
            guard let index = tabs.firstIndex(where: { key == "menu.tab." + $0.id }) else { restore(); return }
            switch input {
            case .up: focus.focused = "menu.close"
            case .down: select(tabs[index])
            case .left, .right:
                let next = (index + (input == .left ? -1 : 1) + tabs.count) % tabs.count
                focus.focused = "menu.tab." + tabs[next].id
            }
            return
        }
        let direction: DeckMenuNavigation.Direction
        switch input {
        case .up: direction = .up
        case .down: direction = .down
        case .left: direction = .left
        case .right: direction = .right
        }
        var frames: [String: CGRect] = [:]
        for id in focus.visibleControls("menu.") where id.hasPrefix("menu.row.") ||
            id.hasPrefix("menu.touch.") || id.hasPrefix("menu.confirm.") {
            frames[id] = focus.frame(of: id)
        }
        if focus.hasControl("menu.touch.confirm.cancel") {
            frames = frames.filter { $0.key.hasPrefix("menu.touch.confirm.") }
            if !key.hasPrefix("menu.touch.confirm.") { focus.focused = "menu.touch.confirm.cancel"; return }
        }
        if let next = DeckMenuNavigation.next(key, direction, frames: frames) {
            focus.focused = next
        } else if input == .up && asking == nil && !key.hasPrefix("menu.touch.confirm.") {
            focus.focused = tabsShown ? tabKey : topLevel ? "menu.close" : "menu.back"
        }
    }

    func hints(compact: Bool) -> some View {
        HStack(spacing: 16) {
            if focus.deckAdjusting != nil {
                hint("↔", "调整")
                hint("A", "完成")
                hint("B", "返回")
            } else {
                if tabsShown { hint(compact ? "LB  RB" : "↕", compact ? "切换" : "导航") }
                Spacer(minLength: 0)
                hint("A", "选择")
                hint("B", asking != nil ? "取消" : pages.isEmpty ? "返回游戏" : "返回")
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 17).frame(maxWidth: .infinity, minHeight: compact ? 36 : 50)
        .background(DeckInk.top)
        .overlay(alignment: .top) { Rectangle().fill(DeckInk.line).frame(height: 1) }
        .accessibilityHidden(true)
    }

    func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: key).font(.system(size: 12, weight: .bold)).foregroundStyle(DeckInk.base)
                .padding(.horizontal, key.count == 1 ? 3 : 8)
                .frame(minWidth: 21, minHeight: 21).background(Color.white, in: Capsule())
            Text(verbatim: text).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

private extension BCDMenuRow {
    var isPrimary: Bool {
        if case .action(let primary, _) = kind { return primary }
        return false
    }
    var isDanger: Bool {
        if case .action(_, let danger) = kind { return danger }
        return false
    }
    var canPress: Bool {
        if case .share(let items) = kind { return enabled && !items.isEmpty }
        return enabled
    }
    var defaultIcon: String? {
        switch kind {
        case .action(let primary, _): return primary ? "play.fill" : nil
        case .share: return "doc.text"
        default: return nil
        }
    }
    var spokenState: String {
        if case .toggle(let on) = kind { return on ? "已开启" : "已关闭" }
        return ""
    }
}

struct DeckGameSwitch: View {
    let on: Bool
    var body: some View {
        Capsule().fill(on ? DeckInk.blue : DeckInk.dim.opacity(0.5))
            .frame(width: 46, height: 26)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 20, height: 20).padding(3)
            }
            .accessibilityHidden(true)
    }
}
