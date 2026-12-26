// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Build the displayed hierarchy and the controller's row order from the same
/// visible items. Empty groups never participate in shoulder-button navigation.
struct DeckMenuGroup<Item: Equatable>: Identifiable {
    let title: String
    let items: [Item]
    var id: String { title }

    init(_ title: String, _ items: [Item]) {
        self.title = title
        self.items = items
    }

    func keeping(_ include: (Item) -> Bool) -> Self? {
        let visible = items.filter(include)
        return visible.isEmpty ? nil : Self(title,visible)
    }

    static func jump(from item: Item, by step: Int, in groups: [Self]) -> Item? {
        let visible = groups.filter { !$0.items.isEmpty }
        guard visible.count > 1, let i = visible.firstIndex(where: { $0.items.contains(item) }) else { return nil }
        return visible[(i + visible.count + step % visible.count) % visible.count].items.first
    }
}

struct DeckMenuSearch {
    private let terms: [String]
    private static func fold(_ text: String) -> String {
        text.folding(options:[.caseInsensitive,.widthInsensitive,.diacriticInsensitive],
                     locale:Locale(identifier:"zh_Hans_CN"))
    }
    init(_ query: String) {
        terms = Self.fold(query).split(whereSeparator:\.isWhitespace).map(String.init)
    }
    var isEmpty: Bool { terms.isEmpty }
    func matches(_ text: String) -> Bool {
        if isEmpty { return true }
        let index = Self.fold(text)
        return terms.allSatisfy { index.contains($0) }
    }
}

/// Only the root of a game's Options panel is reorganized. A game's own
/// setting groups, editors, confirmations and nested links keep their owners.
enum DeckGameFolder: String, CaseIterable {
    case launch, input, compatibility, files, management

    var id: String { "folder."+rawValue }
    var title: String {
        switch self {
        case .launch: "启动"
        case .input: "扩展控制"
        case .compatibility: "兼容性与调优"
        case .files: "存档与文件"
        case .management: "游戏管理"
        }
    }
    var symbol: String {
        switch self {
        case .launch: "play.rectangle"
        case .input: "gamecontroller"
        case .compatibility: "cpu"
        case .files: "folder"
        case .management: "square.stack"
        }
    }
    // Keep an optional short example beside the key that makes it true.
    // A preview must never suggest a feature this game does not expose.
    private var entries: [(key:String, example:String?)] {
        switch self {
        case .launch:
            [("group.launch","启动方式与参数"),("group.start","启动规则")]
        case .input:
            [("group.aim","瞄准"),("group.gyro","陀螺仪"),("group.binds","手柄映射"),
             ("group.turbo","连发与宏"),("group.radial",nil),("group.gestures","触控手势"),
             ("group.pencil","Apple Pencil"),("group.touchlook","触控外观")]
        case .compatibility:
            [("group.direct3d","Direct3D"),("group.compat",nil),("group.windows","Windows"),
             ("group.components",nil),("group.fex",nil),("group.fixes",nil),("group.desktop","Wine 桌面"),
             ("tuning","自动调优"),("config","游戏配置")]
        case .files:
            [("group.saveplace",nil),("group.savebackups","自动备份"),("backup","导出存档"),
             ("restore",nil),("group.location",nil),("repair","修复"),("mods","模组"),("workshop","创意工坊")]
        case .management:
            [("group.library",nil),("group.steam",nil),("group.gog-galaxy","GOG Galaxy"),
             ("group.dlc","DLC"),("group.version","版本"),("group.desktopshortcuts","桌面快捷方式"),
             ("shortcut","添加到主屏幕"),("desktopShortcut","Windows 桌面"),("group.help","本游戏帮助"),
             ("compatibility-reports","兼容性报告"),("report",nil)]
        }
    }
    var keys:[String] { entries.map(\.key) }

    func summary(of visible:[String]) -> String? {
        let examples=entries.compactMap { visible.contains($0.key) ? $0.example : nil }.prefix(3)
        return examples.isEmpty ? nil : examples.joined(separator:"、")
    }
}

struct DeckGameMenu {
    let sections: [DeckMenuGroup<String>]
    let folders: [DeckGameFolder:[String]]

    init(_ keys: [String]) {
        var available=Set(keys)
        func take(_ ordered:[String]) -> [String] {
            ordered.filter { available.remove($0) != nil }
        }
        var children:[DeckGameFolder:[String]]=[:]
        func group(_ folder:DeckGameFolder) -> [String] {
            let rows=take(folder.keys)
            guard rows.count>1 else { return rows }
            children[folder]=rows
            return [folder.id]
        }
        var common=take(["group.display","group.controls","group.sound"])
        common += group(.launch)
        common += take(["group.download","cloud","recommended"])
        let removal=take(["remove","deleteGameFiles"])
        var other=DeckGameFolder.allCases.filter { $0 != .launch }.flatMap(group)
        // Keep new engine actions reachable, even before they have a category.
        other += take(keys)
        sections=[DeckMenuGroup("常用",common),DeckMenuGroup("更多选项",other),
                  DeckMenuGroup("移除",removal)].filter { !$0.items.isEmpty }
        folders=children
    }

    func parent(of key:String) -> DeckGameFolder? {
        DeckGameFolder.allCases.first { folders[$0]?.contains(key) == true }
    }
}
