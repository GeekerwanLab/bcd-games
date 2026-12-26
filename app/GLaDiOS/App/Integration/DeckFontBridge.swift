// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum DeckFontBridge {
    @MainActor static func checkIdle() throws {
        #if !IDECK_PREVIEW
        guard LibraryModel.shared.current == nil, LibraryModel.shared.startingJIT == nil,
              wine_process_is_running() == 0, wineserver_is_running() == 0 else { throw DeckFileError.busy }
        #endif
    }

    /// For a genuinely new prefix only, use the engine's template. Never seed
    /// over a user's hives, including an interrupted upgrade.
    static func install() throws {
        #if !IDECK_PREVIEW
        guard wineserver_is_running() == 0, wine_process_is_running() == 0 else { throw DeckFileError.busy }
        guard let resource = Bundle.main.url(forResource: "NotoSansCJKsc-Regular", withExtension: "otf",
                                              subdirectory: "fonts-ea") else {
            throw DeckFileError.message("缺少内置中文字体。请安装完整版 GLaDiOS。")
        }
        let prefix = BCDGameSetup.prefix
        let fm = FileManager.default
        if ![".update-timestamp", "system.reg", "user.reg", "userdef.reg"].contains(where: {
            fm.fileExists(atPath: prefix.appendingPathComponent($0).path)
        }) {
            madeira_seed_prefix_if_needed(prefix.path)
        }
        try DeckWineFonts.prepare(prefix: prefix, resource: resource)
        #else
        throw DeckFileError.message("界面预览没有 Windows 环境。")
        #endif
    }

    static func repair(importing url: URL? = nil) throws -> String {
        try install()
        #if !IDECK_PREVIEW
        if let url {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            let face = try DeckWineFonts.add(prefix: BCDGameSetup.prefix, from: url)
            return "已安装 \(face.name)。" + (face.chinese ? "常用中文字形检查通过。" : "缺少部分中文字形，已保留内置中文回退。")
        }
        #endif
        return "已检查中文菜单常用字形，修复 Windows 字体登记和回退列表。下次启动 Windows 程序时生效。"
    }
}
