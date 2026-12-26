// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import Foundation

// "这是什么意思？" under a message BCD shows (Porthole port, item 15). Porthole links its messages to its website's documentation
// (app/Sources/Core/DocsLink.swift: a list of message pieces and the entry each one has); the idea is taken as knowledge only. BCD keeps
// the explanations in the app, in these words: nothing is opened, fetched or sent, and there is no website. A message with no entry here
// gets no button, so every message that existed before reads exactly as it did.
//
// Plain values only: tests/host/check-bcd-explain.py compiles this file alone. The library's alert (BCDLiveFrontEnd.swift) shows the button.

struct BCDExplanation: Equatable {
    /// Short, stable: the check names entries by it.
    var id: String
    var title: String
    var text: String
}

enum BCDExplain {
    /// (a piece of the message, lower case; the explanation). The first entry whose piece is in the message wins.
    static let entries: [(match: String, explanation: BCDExplanation)] = [
        ("jit has to be enabled", BCDExplanation(
            id: "jit-needed", title: "Why JIT has to be on",
            text: "GLaDiOS 需要开启 JIT 才能在设备上实时转译 Windows 游戏代码。每次重新打开 GLaDiOS 后都需要启用一次。请在「设置 › JIT 与 VPN」中配置内置助手或 StikDebug，然后再点「开始游戏」。")),
        ("jit is now enabled, but the game didn't start", BCDExplanation(
            id: "jit-then-play", title: "JIT is on, the game did not start",
            text: "JIT 已开启，但游戏没有随之启动。请再点一次「开始游戏」。")),
        ("another session is still running", BCDExplanation(
            id: "one-session", title: "One game at a time",
            text: "GLaDiOS 同时只能运行一个 Windows 会话，上一个会话还在关闭。请稍后再试。若此提示反复出现，请在多任务界面关闭 GLaDiOS 后重新打开。")),
        ("windows is still running", BCDExplanation(
            id: "desktop-running", title: "The Windows desktop is still open",
            text: "Windows 桌面正在占用唯一的会话。请从主页打开并关闭桌面，或先点「停止」，再启动游戏。")),
        ("increased memory limit", BCDExplanation(
            id: "memory-limit", title: "The increased memory limit",
            text: "iOS 限制每个应用可用的内存。许多 Windows 游戏需要签名中的「提高内存上限」权限。普通 Apple 账号也可以尝试申请，请在「设置 › 关于 GLaDiOS › 安装自检」核对实际授权和当前应用的内存上限。内存不足时，系统可能会提前结束大型游戏。")),
        ("external drive is not connected", BCDExplanation(
            id: "drive-missing", title: "The game is on an external drive",
            text: "游戏文件只保存在外置存储上。请接入设备，等它出现在「文件」中后重试。")),
        ("steam no longer accepts your sign-in", BCDExplanation(
            id: "steam-signin", title: "Steam's sign-in ran out",
            text: "这台设备保存的 Steam 登录已失效，可能由于会话到期、更改了密码或已从全部设备退出。请在「设置」中退出 Steam 后重新登录。已安装的游戏会保留。")),
        ("not enough free space", BCDExplanation(
            id: "free-space", title: "Not enough room on the device",
            text: "下载需要为游戏文件及校验过程留出空间。请释放一些存储空间后重试。已下载的文件会保留。")),
        ("longer than bcd allows", BCDExplanation(
            id: "command-line", title: "The start line is too long",
            text: "程序路径和启动参数的总长度超过 Windows 限制。请在游戏详情中缩短参数，或将游戏移至路径较短的文件夹。")),
    ]

    /// The explanation for a message, or nil when it has none.
    static func explanation(for message: String?) -> BCDExplanation? {
        guard let message, !message.isEmpty else { return nil }
        let lower = message.lowercased()
        return entries.first { lower.contains($0.match) }?.explanation
    }

    static let buttonTitle = "这是什么意思？"
}
