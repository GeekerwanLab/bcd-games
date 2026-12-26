// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import Foundation

// OpenGL (docs/OPENGL.md): BCD's own OpenGL driver for the games that draw with OpenGL only (The Binding of Isaac: Rebirth, Mewgenics,
// DOOM 3: BFG Edition, Darkest Dungeon, Balatro, ...). It is a choice of the game, in the game's own file, and off until it is made:
//   gl-backend = zink   desktop OpenGL: Mesa's OSMesa and Zink on MoltenVK, and so on Metal (build/mesa-ios, build/moltenvk-ios)
//   gl-backend = gles   Apple's OpenGL ES through EAGL (a game that asks for desktop OpenGL fails its own version check there)
// No line, or any other word: nothing changes, the game gets no OpenGL, as always (WineProcessBridge.m: bcd_gl_session_setup exports
// MADEIRA_GL_BACKEND only for the two words, and everything OpenGL in the engine waits for it). The recommended lists and auto-tune write
// the same line for a game that cannot start without OpenGL.
//
// Plain values and rules, no engine type: the game page's row (BCDGamePageLive.swift, BCDGamePageSample.swift) and the Settings note
// (BCDSettingsSections.swift) take their words from here, so the three say the same.

enum BCDOpenGL {
    /// The game's line (also a bcd.cfg key, for every game).
    static let key = "gl-backend"
    static let desktop = "zink"
    static let es = "gles"

    /// What the game page's picker shows; the empty value removes the line.
    static var choices: [(String, String)] {
        [("", "自动"), ("off", "关闭"), (desktop, "桌面版 OpenGL"), (es, "OpenGL ES")]
    }

    /// The word the engine acts on, or nil for "off" (no line, an empty value, or a word the engine does not know).
    static func word(_ value: String?) -> String? {
        let v = (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return v == desktop || v == es ? v : nil
    }

    static func isOn(_ value: String?) -> Bool { word(value) != nil }

    /// The game page's note under the row.
    static let pageNote = "若使用 OpenGL 的游戏因无法创建窗口或未检测到 OpenGL 而停止启动，请尝试启用此选项。"
        + "自动模式只为可识别的桌面 OpenGL 程序启用，手动选择优先。建议优先使用桌面版 OpenGL"
        + "（Mesa 与 Metal），适合大多数 OpenGL 游戏。仅在推荐配置明确要求时才使用系统提供的 OpenGL ES。"
        + "依赖桌面版 OpenGL 的游戏会因版本检查失败而退出。这两种实现都会增加内存占用，"
        + "游戏运行时还需编译着色器，部分游戏仍可能较慢。此选项对 Direct3D 游戏没有帮助。下次启动游戏时生效。"

    /// Settings › Graphics says where the choice is made (it is a game's, not every game's).
    static let settingsTitle = "使用 OpenGL 的游戏"
    static let settingsValue = "逐个游戏设置"
    static let settingsNote = "打开对应的游戏，前往「游戏选项 › 兼容性与调优 › Direct3D › OpenGL」选择桌面版 OpenGL 或 OpenGL ES。默认自动识别，也可以单独关闭。"
}
