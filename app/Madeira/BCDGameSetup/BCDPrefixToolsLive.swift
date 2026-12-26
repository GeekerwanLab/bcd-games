// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
import Foundation

// Settings › Storage › Windows prefix, engine side (BCDPrefixTools.swift has the words and rows, BCDPrefixKit.swift the file work).
// Everything runs on a background queue and only while no game runs (the wineserver keeps the registry in memory while one does);
// every action that replaces something makes a "Before ..." copy first and stops when it cannot. The log carries counts, never paths.

@MainActor final class BCDPrefixToolsLive: BCDPrefixBackend {
    static let shared = BCDPrefixToolsLive()

    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var copies: [BCDPrefixCopyItem] = []

    private nonisolated static var prefix: URL { BCDGameSetup.prefix }
    private nonisolated static var copiesFolder: URL { LibraryModel.documents.appendingPathComponent("Prefix Copies", isDirectory: true) }
    private nonisolated static var exportsFolder: URL { LibraryModel.documents.appendingPathComponent("Prefix Exports", isDirectory: true) }

    var blocked: String? {
        let library = LibraryModel.shared
        let running = wine_process_is_running() != 0 || wineserver_is_running() != 0 || library.current != nil || library.launching
        return running ? "请先退出游戏。游戏运行时正在使用注册表。" : nil
    }

    func refresh() {
        let folder = Self.copiesFolder
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = Self.list(folder)
            DispatchQueue.main.async { [weak self] in self?.copies = list }
        }
    }

    private nonisolated static func list(_ folder: URL) -> [BCDPrefixCopyItem] {
        BCDPrefixKit.copies(in: folder).map { BCDPrefixCopyItem(id: $0.name, made: $0.made) }
    }

    private nonisolated static func copyURL(_ id: String) -> URL? {
        BCDPrefixKit.copies(in: copiesFolder).first(where: { $0.name == id })?.url
    }

    // MARK: Work

    /// Runs `work` off the main thread; its result line (or the error's words) becomes the message.
    private func run(_ working: String, _ work: @escaping @Sendable () throws -> String) {
        guard !busy, blocked == nil else { return }
        busy = true
        message = working
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Swift.Result { try work() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                busy = false
                switch result {
                case .success(let text):
                    message = text
                    LogStore.shared.log("[prefix] " + text)
                case .failure(let error):
                    message = error.localizedDescription
                    LogStore.shared.log("[prefix] failed: " + error.localizedDescription)
                }
                refresh()
            }
        }
    }

    /// The copy of what is there now that an action makes first.
    private nonisolated static func before(_ label: String) throws {
        _ = try BCDPrefixKit.makeCopy(prefix: prefix, into: copiesFolder, name: BCDPrefixKit.stamp(Date()) + " " + label)
    }

    private nonisolated static func plural(_ n: Int, _ word: String) -> String {
        word == "file" ? "\(n) 个文件" : "\(n) 个存档文件夹"
    }

    func makeCopy() {
        run("正在创建副本…") {
            let made = try BCDPrefixKit.makeCopy(prefix: Self.prefix, into: Self.copiesFolder, name: BCDPrefixKit.stamp(Date()))
            return "副本已保存，\(Self.plural(made.files, "file"))，\(BCDFormat.bytes(made.bytes))，位于「文件 › GLaDiOS › Prefix Copies › \(made.copy.name)」。"
        }
    }

    func putBack(_ id: String) {
        guard let url = Self.copyURL(id) else { message = "找不到该副本，可能已被删除。"; return }
        run("正在还原副本…") {
            try Self.before("Before put back")
            let n = try BCDPrefixKit.putBack(url, prefix: Self.prefix)
            return "已从副本还原 \(Self.plural(n, "file"))。下次启动时生效。"
        }
    }

    func deleteCopy(_ id: String) {
        guard let url = Self.copyURL(id) else { message = "找不到该副本，可能已被删除。"; return }
        run("正在删除副本…") {
            try FileManager.default.removeItem(at: url)
            return "副本已删除。"
        }
    }

    func exportKit() {
        run("正在打包 Windows 环境中的用户数据…") {
            let url = Self.exportsFolder.appendingPathComponent(BCDPrefixKit.stamp(Date()) + " Prefix.zip")
            let made = try BCDPrefixKit.exportZip(prefix: Self.prefix, to: url)
            return "已将 \(Self.plural(made.files, "file"))（\(BCDFormat.bytes(made.bytes))）导出到「文件 › GLaDiOS › Prefix Exports › \(url.lastPathComponent)」。"
                + (made.links > 0 ? "已移出 Windows 环境的 \(Self.plural(made.links, "save folder")) 仍保存在 Game Saves 目录。" : "")
        }
    }

    func describeImport(_ url: URL) -> String? {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let info = try? BCDPrefixKit.inspect(zip: url) else { return "此压缩包并非由 GLaDiOS 或兼容版本的运行环境导出。" }
        return "创建时间为 \(info.made.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: " UTC"))，含 \(Self.plural(info.files, "file"))，"
            + "Windows 用户为 \(info.users.isEmpty ? "无" : info.users.joined(separator: "、"))。"
    }

    func importKit(from url: URL) {
        guard !busy, blocked == nil else { return }
        // The picked file is read in place only while access is open; a copy in the app's own temporary folder is what the work reads.
        let opened = url.startAccessingSecurityScopedResource()
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("prefix-import-\(UUID().uuidString).zip")
        let copied = (try? FileManager.default.copyItem(at: url, to: local)) != nil
        if opened { url.stopAccessingSecurityScopedResource() }
        guard copied else { message = "无法读取压缩包。"; return }
        run("Importing…") {
            defer { try? FileManager.default.removeItem(at: local) }
            guard (try? BCDPrefixKit.inspect(zip: local)) != nil else { throw BCDPrefixKit.Failure(text: "This zip was not made by GLaDiOS's prefix export.") }
            try Self.before("Before import")
            let result = try BCDPrefixKit.importZip(local, prefix: Self.prefix)
            return "已导入 \(Self.plural(result.written, "file"))" + (result.refused > 0 ? "，另有 \(result.refused) 个不属于此运行环境用户数据的条目未导入" : "") + "。下次启动时生效。"
        }
    }

    // MARK: Reconfigure, system files

    /// The template extracted to a scratch folder (madeira_extract_prefix_tgz); the caller removes it.
    private nonisolated static func extractTemplate() throws -> URL {
        guard let archive = Bundle.main.path(forResource: "prefix-template", ofType: "tar.gz") else { throw BCDPrefixKit.Failure(text: "此安装包中缺少 Windows 环境模板。") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bcd-template-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard madeira_extract_prefix_tgz(archive, folder.path) == 0 else {
            try? FileManager.default.removeItem(at: folder)
            throw BCDPrefixKit.Failure(text: "无法解压 Windows 环境模板。")
        }
        return folder
    }

    func reconfigure() {
        run("正在创建初始注册表…") {
            let template = try Self.extractTemplate()
            defer { try? FileManager.default.removeItem(at: template) }
            let user = BCDFixPaths.users(drive: template.appendingPathComponent("drive_c")).first ?? ""
            guard !user.isEmpty else { throw BCDPrefixKit.Failure(text: "运行环境模板中未找到 Windows 用户。") }
            // Refused, with the reason, before any copy is made, when the prefix's Windows user is another one.
            try BCDPrefixKit.requireUser(prefix: Self.prefix, templateUser: user)
            try Self.before("Before reconfigure")
            try BCDPrefixKit.reconfigure(prefix: Self.prefix, template: template, templateUser: user)
            return "已恢复初始注册表，下次启动时生效。原注册表保存在 Prefix Copies 目录中。"
        }
    }

    func reinstallSystemFiles() {
        run("正在检查 Wine 系统文件…") {
            let template = try Self.extractTemplate()
            defer { try? FileManager.default.removeItem(at: template) }
            let n = try BCDPrefixKit.reinstallSystemFiles(prefix: Self.prefix, template: template)
            return n == 0 ? "系统文件完整，无需恢复。" : "已在 Windows 系统目录中恢复 \(Self.plural(n, "file"))。"
        }
    }
}
