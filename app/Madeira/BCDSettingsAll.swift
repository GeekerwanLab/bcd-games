// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Modified by BCD 2026-12-16 for the isolated Wine engine trial.

import SwiftUI

// Settings › All settings: every option the engine reads from bcd.cfg (the generated
// settings catalog), searchable, each with what its code says about it and an editor for its
// value. The same keys and the same writes as before: a value set back to the standard one
// leaves the file. Shown words never carry the old name (BCDSettingsText): env.MADEIRA_X is
// shown as env.X and still written as env.MADEIRA_X.

/// One option of the catalog.
struct BCDConfigEntry: Identifiable, Hashable {
    enum Kind: Hashable { case toggle, number, text, choice }
    var key: String
    var title: String
    var kind: Kind
    var defaultValue: String
    var category: String
    var note: String
    var choices: [BCDSettingsChoice]
    var id: String { key }
}

@MainActor protocol BCDAllSettingsBackend: ObservableObject {
    /// Every option of the catalog but those another section shows (Memory's switches).
    var entries: [BCDConfigEntry] { get }
    /// The catalog's categories, in its order.
    var categories: [String] { get }
    /// Every key the catalog knows; the file's other lines are listed apart.
    var catalogKeys: Set<String> { get }
    /// The config file as it is now.
    var values: [String: String] { get }
    /// Writes one option; nil (or empty) takes it out of the file.
    func set(_ key: String, _ value: String?)
    /// Resets every override this page owns, independent of the current search.
    func resetToDefaults() throws -> Int
    /// Something changed this run: most options are read when BCD starts.
    var changed: Bool { get }
    func refresh()
}

struct BCDAllSettings<Backend: BCDAllSettingsBackend>: View {
    @ObservedObject var backend: Backend
    @EnvironmentObject private var model: BCDSettingsModel
    @Environment(\.bcdLayout) private var layout
    @State private var query = ""
    @State private var guide = DeckOptionGuide()
    @State private var technicalNotes = false
    @State private var newKey = ""
    @State private var newValue = ""
    @State private var resetResult: String?
    @FocusState private var typing: Field?

    private enum Field: Hashable { case search, newKey, newValue }

    /// A line of the list: a category's heading or one option.
    private enum Line: Identifiable {
        case heading(String)
        case option(BCDConfigEntry, first: Bool, last: Bool)
        var id: String {
            switch self {
            case .heading(let title): return "heading." + title
            case .option(let entry, _, _): return BCDConfigRow.focusID(entry.key)
            }
        }
    }

    var body: some View {
        let term = DeckOptionGuide.searchKey(query.trimmingCharacters(in:.whitespacesAndNewlines))
        let shown = term.isEmpty ? backend.entries : backend.entries.filter { guide.matches($0,term:term) }
        let unlisted = unlistedKeys
        let results = lines(shown)
        let filtering = !term.isEmpty
        VStack(alignment: .leading, spacing: 16) {
            if filtering {
                HStack(spacing:10) {
                    searchField(count:shown.count + unlisted.count)
                    Button { technicalNotes.toggle() } label: {
                        Image(systemName:"character.bubble")
                            .font(.system(size:20,weight:.medium))
                            .frame(width:46,height:46)
                            .foregroundStyle(technicalNotes ? BCDStyle.surface : BCDStyle.textSoft)
                            .background(technicalNotes ? Color.white : BCDStyle.surface,in:Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选项说明")
                    .accessibilityValue(technicalNotes ? "技术原文" : "简体中文")
                    .bcdSettingsControl(BCDSettingsID.control(.all, "guide"),cornerRadius:23) { technicalNotes.toggle() }
                }
            } else {
            Text("大部分选项在重开 GLaDiOS 后生效。选择默认值会移除对应配置，也可在手柄上按 Y 恢复。内存开关位于「内存与性能」。")
                .font(BCDStyle.body(layout == .pad ? 15 : 13.5)).foregroundStyle(BCDStyle.textSoft)
                .fixedSize(horizontal: false, vertical: true)
            searchField(count: shown.count)
            BCDSettingsGroup {
                BCDSettingsActionRow(id: BCDSettingsID.control(.all, "guide"),
                    title: "选项说明", detail: technicalNotes ? "技术原文" : "简体中文",
                    symbol: "character.bubble") { technicalNotes.toggle() }
            }
            BCDSettingsGroup {
                BCDSettingsActionRow(id: BCDSettingsID.control(.all, "reset-defaults"), title: "恢复默认设置",
                                     symbol: "arrow.counterclockwise") { confirmReset() }
            }
            if let resetResult { BCDSettingsNotice(text: resetResult) }
            }
            if backend.changed { BCDSettingsNotice(text: bcdSettingsRestartNote) }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(results) { line in
                    switch line {
                    case .heading(let title):
                        BCDEyebrow(text: guide.category(title)).padding(.leading, 4).padding(.top, 18).padding(.bottom, 8)
                    case .option(let entry, let first, let last):
                        BCDConfigRow(entry: guide.display(entry,technical:technicalNotes), value: backend.values[entry.key], separator: !first) { setOption(entry.key, $0) }
                            .background(BCDStyle.surface, in: UnevenRoundedRectangle(
                                topLeadingRadius: first ? 18 : 0, bottomLeadingRadius: last ? 18 : 0,
                                bottomTrailingRadius: last ? 18 : 0, topTrailingRadius: first ? 18 : 0, style: .continuous))
                    }
                }
            }
            .scrollTargetLayout()
            if shown.isEmpty && unlisted.isEmpty {
                Text("没有与「\(query)」匹配的项目。").font(BCDStyle.body(15)).foregroundStyle(BCDStyle.textSoft)
            }
            if !unlisted.isEmpty {
                BCDSettingsGroup(title: "其他全局配置",
                                 footer: "这些全局选项会直接传给兼容层，例如 env.FEX_*。") {
                    ForEach(unlisted, id: \.self) { key in
                        BCDConfigRow(entry: BCDConfigEntry(key: key, title: "", kind: .text, defaultValue: "", category: "",
                                                           note: "", choices: []),
                                     value: backend.values[key]) { setOption(key, $0) }
                    }
                }
            }
            addEntry
        }
        // Rows below the screen are not built yet, so the whole order comes from here.
        .transformPreference(BCDSettingsOrderKey.self) { $0 = order(results, unlisted, filtering:filtering) }
        .bcdKeyboardDone { typing = nil }
        .onAppear {
            backend.refresh()
            if !model.allQuery.isEmpty { query = model.allQuery }
            #if IDECK_PREVIEW
            if let sample = UserDefaults.standard.string(forKey:"DeckOptionQuery") { query = sample }
            #endif
        }
        .onChange(of: model.allQuery) { _, new in if !new.isEmpty { query = new } }
    }

    private func confirmReset() {
        typing = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let message = "要重置此页的所有选项吗？自定义配置、Steam 云选项和未显示的搜索结果都将重置。游戏、存档、单独的游戏设置和专用内存开关会保留。"
        model.ask(BCDSettingsConfirm(title: "恢复此页所有选项的默认值？", message: message,
                                     choices: [.init(title: "恢复默认值", destructive: true, run: {
            do {
                let count = try backend.resetToDefaults()
                newKey = ""
                newValue = ""
                resetResult = count == 0 ? "所有选项已是默认值。" : "已恢复默认设置。"
            } catch {
                resetResult = "无法重置全局配置，请确认配置文件可写后重试。"
            }
        })], focusCancel: true))
    }

    private var unlistedKeys: [String] {
        backend.values.keys.filter { key in
            key != "env.BCD_ITCH" && !backend.catalogKeys.contains(key) && BCDSettingsText.matches(query, key: key, title: "", note: "", category: "")
        }
        .sorted()
    }

    private func lines(_ shown: [BCDConfigEntry]) -> [Line] {
        let grouped = Dictionary(grouping:shown,by: { $0.category })
        var out: [Line] = []
        out.reserveCapacity(shown.count + grouped.count)
        for category in backend.categories {
            let options = grouped[category] ?? []
            guard !options.isEmpty else { continue }
            out.append(.heading(category))
            for (index, entry) in options.enumerated() {
                out.append(.option(entry, first: index == 0, last: index == options.count - 1))
            }
        }
        return out
    }

    private func order(_ results:[Line], _ unlisted:[String], filtering:Bool) -> [String] {
        var first = [BCDSettingsID.control(.all, "search"), BCDSettingsID.control(.all, "guide")]
        if !filtering { first.append(BCDSettingsID.control(.all, "reset-defaults")) }
        let rows = results.compactMap { item -> String? in
            if case .option(let entry, _, _) = item { return BCDConfigRow.focusID(entry.key) }
            return nil
        }
        return first + rows
            + unlisted.map(BCDConfigRow.focusID)
            + [BCDSettingsID.control(.all, "new-key"), BCDSettingsID.control(.all, "new-value"), BCDSettingsID.control(.all, "add")]
    }

    // MARK: Search

    private func searchField(count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(BCDStyle.textSoft)
            TextField("搜索中文说明、英文或配置键", text: $query)
                .font(BCDStyle.body(16))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($typing, equals: .search)
                .submitLabel(.search)
            if !query.isEmpty {
                Text("\(count)").font(BCDStyle.label(13)).foregroundStyle(BCDStyle.textSoft).monospacedDigit()
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(BCDStyle.textSoft) }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14).frame(height: 46)
        .bcdArcadeGlass(in: Capsule(), interactive: false) {
            Capsule().fill(BCDStyle.surface).overlay(Capsule().strokeBorder(BCDStyle.stroke))
        }
        .bcdSettingsControl(BCDSettingsID.control(.all, "search"), cornerRadius: 23) { typing = .search }
    }

    // MARK: A line of your own

    private var addEntry: some View {
        BCDSettingsGroup(title: "添加配置",
                         footer: "可输入未列出的环境变量或配置键，也可使用上方显示的简写。请先确认兼容层支持该选项。") {
            field("new-key", "配置键或 env.NAME", text: $newKey, field: .newKey)
            field("new-value", "值", text: $newValue, field: .newValue)
            BCDSettingsActionRow(id: BCDSettingsID.control(.all, "add"), title: "写入全局配置", symbol: "plus",
                                 enabled: valid(newKey)) { add() }
        }
    }

    private func field(_ name: String, _ prompt: String, text: Binding<String>, field: Field) -> some View {
        TextField(prompt, text: text)
            .font(.system(size: 15, design: .monospaced))
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .focused($typing, equals: field)
            .padding(.horizontal, 14).frame(height: 48)
            .overlay(alignment: .top) { Rectangle().fill(BCDStyle.stroke.opacity(0.55)).frame(height: 1).padding(.leading, 14) }
            .bcdSettingsControl(BCDSettingsID.control(.all, name), cornerRadius: 12) { typing = field }
    }

    private func valid(_ key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespaces)
        return !k.isEmpty && !k.contains("=") && !k.hasPrefix("#")
    }

    private func add() {
        guard valid(newKey) else { return }
        let known = Array(backend.catalogKeys) + Array(backend.values.keys)
        setOption(BCDSettingsText.realKey(newKey, known: known), newValue.trimmingCharacters(in: .whitespaces))
        newKey = ""
        newValue = ""
        typing = nil
    }

    private func setOption(_ key: String, _ value: String?) {
        if DeckMetalBackend.requiresConfirmation(key: key, value: value) {
            model.ask(BCDSettingsConfirm(
                title: DeckMetalBackend.confirmTitle,
                message: DeckMetalBackend.confirmMessage,
                choices: [.init(title: DeckMetalBackend.confirmAction, destructive: true) {
                    backend.set(key, value)
                }], focusCancel: true))
            return
        }
        backend.set(key, value)
    }
}

/// One option: its title and what the code says about it, the key as shown, and its value.
struct BCDConfigRow: View {
    let entry: BCDConfigEntry
    let value: String?
    /// A hairline above the row (the lazy list draws its own; a card's group draws them for it).
    var separator = false
    let set: (String?) -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool
    @Environment(\.bcdLayout) private var layout

    static func focusID(_ key: String) -> String { BCDSettingsID.control(.all, "key." + key) }

    private var title: String { entry.title.isEmpty ? BCDSettingsText.key(entry.key) : BCDSettingsText.scrub(entry.title) }

    var body: some View {
        switch entry.kind {
        case .toggle, .choice: menuRow
        case .number, .text: fieldRow
        }
    }

    private var token: String { value ?? "\u{0}" }
    private var reset: (() -> Void)? { value == nil ? nil : { set(nil) } }

    // MARK: Words

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(BCDStyle.label(layout == .pad ? 16 : 14.5)).fixedSize(horizontal: false, vertical: true)
            if !entry.note.isEmpty {
                Text(verbatim:entry.note).font(BCDStyle.body(layout == .pad ? 13.5 : 12)).foregroundStyle(BCDStyle.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if !entry.title.isEmpty { Text(BCDSettingsText.key(entry.key)).font(.system(size: 11, design: .monospaced)) }
                if !entry.defaultValue.isEmpty { Text("默认 \(BCDSettingsText.scrub(entry.defaultValue))").font(.system(size: 11, design: .rounded)) }
                if value != nil { Text("已设置").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(BCDStyle.lavender) }
            }
            .foregroundStyle(BCDStyle.textSoft)
        }
        .multilineTextAlignment(.leading)    // a Menu's label would centre it
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func frame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) { content() }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { if separator { BCDSettingsSeparator() } }
            .contentShape(Rectangle())
    }

    // MARK: A value from a list

    private var choices: [BCDSettingsChoice] {
        var list: [BCDSettingsChoice]
        if entry.kind == .toggle {
            let standard = entry.defaultValue == "1" ? "默认开启" : entry.defaultValue == "0" ? "默认关闭" : "默认"
            list = [BCDSettingsChoice(value: "", label: standard), BCDSettingsChoice(value: "1", label: "开启"),
                    BCDSettingsChoice(value: "0", label: "关闭")]
        } else {
            list = entry.choices.map { BCDSettingsChoice(value: $0.value, label: BCDSettingsText.scrub($0.label)) }
            if !list.contains(where: { $0.value.isEmpty }) { list.insert(BCDSettingsChoice(value: "", label: "默认"), at: 0) }
        }
        if let value, !list.contains(where: { $0.value == value }) { list.append(BCDSettingsChoice(value: value, label: "自定义（\(value)）")) }
        return list
    }

    private var current: String { value ?? "" }

    private var menuRow: some View {
        let list = choices
        let shown = list.first { $0.value == current }?.label ?? current
        return Menu {
            ForEach(list, id: \.self) { choice in
                Button { choose(choice.value) } label: {
                    if choice.value == current { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                }
            }
        } label: {
            frame {
                words
                Text(shown).font(BCDStyle.label(14)).foregroundStyle(BCDStyle.lavender)
                    .multilineTextAlignment(.trailing).lineLimit(2)
                    .frame(maxWidth: layout == .phonePortrait ? 120 : 200, alignment: .trailing)
            }
        }
        .bcdSettingsControl(Self.focusID(entry.key), token: token, step: step, reset: reset, action: primary)
    }

    private func choose(_ chosen: String) { set(chosen.isEmpty ? nil : chosen) }

    private func step(_ delta: Int) {
        let list = choices
        guard !list.isEmpty else { return }
        let from = list.firstIndex { $0.value == current } ?? 0
        let to = min(max(from + delta, 0), list.count - 1)
        if to != from { choose(list[to].value) }
    }

    // MARK: A number or text

    private var fieldRow: some View {
        frame {
            words
            TextField(entry.defaultValue.isEmpty ? "默认" : BCDSettingsText.scrub(entry.defaultValue), text: $draft)
                .font(.system(size: 14, design: .monospaced)).foregroundStyle(BCDStyle.lavender)
                .multilineTextAlignment(.trailing)
                .keyboardType(entry.kind == .number ? .numbersAndPunctuation : .default)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($editing)
                .onSubmit { commit() }
                .frame(maxWidth: layout == .phonePortrait ? 110 : 170)
        }
        .onAppear { draft = value ?? "" }
        .onChange(of: value) { _, new in if !editing { draft = new ?? "" } }
        .onChange(of: editing) { _, on in if !on { commit() } }
        .bcdSettingsControl(Self.focusID(entry.key), token: token, reset: reset, action: primary)
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        if text != (value ?? "") { set(text.isEmpty ? nil : text) }
    }

    /// A: the next choice, or typing into the field.
    private func primary() {
        switch entry.kind {
        case .toggle, .choice:
            let list = choices
            guard !list.isEmpty else { return }
            let from = list.firstIndex { $0.value == current } ?? -1
            choose(list[(from + 1) % list.count].value)
        case .number, .text:
            editing = true
        }
    }
}
