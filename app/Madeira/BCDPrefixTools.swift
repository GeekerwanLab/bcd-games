// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

// Modified by BCD on 2026-12-16 for Wine 12 system backups.
import SwiftUI
import UniformTypeIdentifiers

// Settings › Storage › Windows prefix (round 604): copies of the prefix's own part, an export to Files, an import, a fresh registry and
// Wine's system files put back. The words and rows are here and know nothing of the engine: the live backend
// (BCDGameSetup/BCDPrefixToolsLive.swift) does the work (BCDGameSetup/BCDPrefixKit.swift says what the "own part" is), and the preview
// app can show the group from a sample backend.
//
// What every row says it does is what it does: nothing here touches a game, and nothing runs while a game does. Every action that
// replaces something asks first, and makes a copy of what it replaces first ("Before ...") that stays in Files › BCD › Prefix Copies.

struct BCDPrefixCopyItem: Identifiable, Equatable {
    var id: String
    var made: Date?
    var displayTitle:String {
        // Only translate the app's automatic labels on timestamped copies.
        guard id.range(of:#"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2} "#,options:.regularExpression) != nil else { return id }
        let tags=["Before reconfigure":"重置前","Before import":"导入前","Before put back":"还原前"]
        guard let tag=tags[String(id.dropFirst(20))] else { return id }
        return String(id.prefix(19))+" · "+tag
    }
}

@MainActor protocol BCDPrefixBackend: ObservableObject {
    var busy: Bool { get }
    var message: String? { get }
    var copies: [BCDPrefixCopyItem] { get }
    /// Why the tools cannot run now (a game is running or starting), or nil.
    var blocked: String? { get }
    func refresh()
    func makeCopy()
    func putBack(_ id: String)
    func deleteCopy(_ id: String)
    func exportKit()
    /// What the zip holds ("made on ..., 1 user, 312 files"), or why it is not one BCD's export made.
    func describeImport(_ url: URL) -> String?
    func importKit(from url: URL)
    func reconfigure()
    func reinstallSystemFiles()
}

enum BCDPrefixWords {
    static let groupFooter = "副本包含 Windows 环境的注册表、用户文件夹和 C:\\ProgramData，不包含缓存、游戏或 Wine 系统文件。请先退出游戏。替换数据前会自动备份原文件，保存在「文件 › GLaDiOS › Prefix Copies」。"

    static func copyQuestion(_ item: BCDPrefixCopyItem) -> (title: String, message: String) {
        ("要还原副本「\(item.displayTitle)」吗？",
         "将用副本中的注册表和用户文件覆盖同名文件，其余文件会保留。GLaDiOS 会先备份还原前的状态，游戏文件不受影响。")
    }

    static let reconfigureQuestion = (
        title: "要重置注册表吗？",
        message: "这将把三个注册表文件恢复到 Wine 的初始状态，移除安装程序和游戏添加的设置以及运行库注册信息。保留用户文件夹、存档、游戏和 Wine 文件。GLaDiOS 会先创建副本。如果当前 Windows 用户与初始模板不同，将停止重置。")

    static let reinstallQuestion = (
        title: "要恢复 Wine 系统文件吗？",
        message: "将补齐 C:\\windows 下缺失或为空的字体、INF 文件和 win.ini 等文件。保留已有的非空文件和注册表。每次启动时都会重新链接 Wine 的 DLL。")

    static func importQuestion(_ summary: String) -> (title: String, message: String) {
        ("要导入此 Windows 环境备份吗？",
         summary + "\n\n备份中的注册表和用户文件会覆盖同名文件，其余文件会保留。GLaDiOS 会先创建导入前的副本。备份中不含游戏。")
    }
}

struct BCDPrefixToolsGroup<Backend: BCDPrefixBackend>: View {
    @ObservedObject var backend: Backend
    @EnvironmentObject private var model: BCDSettingsModel
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            BCDSettingsGroup(title: "Windows 运行环境",
                             footer: BCDPrefixWords.groupFooter) {
                BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-copy"), title: backend.busy ? "Working…" : "立即创建副本",
                                     note: backend.blocked ?? backend.message, symbol: "doc.on.doc", enabled: enabled) { backend.makeCopy() }
                ForEach(backend.copies) { item in copyRow(item) }
                BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-export"), title: "导出到「文件」",
                                     note: "将相同范围的数据打包为 ZIP，保存在「文件 › GLaDiOS › Prefix Exports」，可用于迁移到其他设备。", symbol: "square.and.arrow.up", enabled: enabled) {
                    backend.exportKit()
                }
                BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-import"), title: "导入备份",
                                     note: "请选择先前导出的 ZIP 文件。", symbol: "square.and.arrow.down", enabled: enabled) { importing = true }
                BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-reconfigure"), title: "重置注册表",
                                     note: "下次启动时使用初始注册表。", symbol: "arrow.counterclockwise", enabled: enabled) {
                    let q = BCDPrefixWords.reconfigureQuestion
                    model.ask(BCDSettingsConfirm(title: q.title, message: q.message, choices: [.init(title: "重置", destructive: true) { backend.reconfigure() }]))
                }
                BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-system"), title: "恢复 Wine 系统文件",
                                     note: "补齐 C:\\windows 下缺失或为空的文件。", symbol: "wrench.and.screwdriver", enabled: enabled) {
                    let q = BCDPrefixWords.reinstallQuestion
                    model.ask(BCDSettingsConfirm(title: q.title, message: q.message, choices: [.init(title: "恢复") { backend.reinstallSystemFiles() }]))
                }
            }
        }
        .onAppear { backend.refresh() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            guard case .success(let url) = result else { return }
            guard let summary = backend.describeImport(url) else {
                model.ask(BCDSettingsConfirm(title: "无法读取 Windows 环境备份",
                    message: "请选择从兼容版本导出的 Windows 环境 ZIP 文件。当前设置未更改。",
                    choices: []))
                return
            }
            let q = BCDPrefixWords.importQuestion(summary)
            model.ask(BCDSettingsConfirm(title: q.title, message: q.message, choices: [.init(title: "Import", destructive: true) { backend.importKit(from: url) }]))
        }
    }

    private var enabled: Bool { !backend.busy && backend.blocked == nil }

    private func copyRow(_ item: BCDPrefixCopyItem) -> some View {
        BCDSettingsActionRow(id: BCDSettingsID.control(.storage, "prefix-copy." + item.id), title: item.displayTitle,
                             note: "此副本包含 Windows 环境中的用户数据。选中后可还原或删除。", detail: item.made.map { BCDFormat.dateTime($0) },
                             symbol: "clock.arrow.circlepath", enabled: enabled) {
            let q = BCDPrefixWords.copyQuestion(item)
            model.ask(BCDSettingsConfirm(title: q.title, message: q.message, choices: [
                .init(title: "还原此副本", destructive: true) { backend.putBack(item.id) },
                .init(title: "删除此副本", destructive: true) { backend.deleteCopy(item.id) },
            ]))
        }
    }
}
