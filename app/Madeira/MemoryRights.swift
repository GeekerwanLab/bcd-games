// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import Foundation

// Missing memory rights are advisory. The library shows a guide without blocking play.
enum MemoryRights {
    /// Read once per run; the entitlements do not change while BCD runs.
    static let lacking: Bool = !EntitlementStatus.check().increasedMemory

    /// Where a log is sent (Settings › Logs, a game's page).
    static let sendLogAdvice = "此安装没有提高内存上限的权限，游戏可能会因此退出。"
        + "发送日志前，请先在「设置 › 关于 GLaDiOS › 安装自检」核对内存授权。"

    /// Where a game has just stopped on an install without the limit (the Dock's stopped screen, auto-tune's alert): round 624 (agent N S1;
    /// Q9NC0W/YNBVQ8 wrote "does not start on iPhone 15 Pro" and "Wine starts but not the game"); the install, not the game, is the usual reason.
    static let failureNote = "此安装没有提高内存上限的权限，这是游戏在启动初期退出的常见原因。"
        + "请让签名工具为主程序申请提高内存上限，续签后在「安装自检」核对授权。"

}

@MainActor final class MemoryRightsNotice: ObservableObject {
    static let shared = MemoryRightsNotice()

    @Published var message: String?
    /// The box's title: "内存上限", or the one of the box below.
    @Published var title = "内存上限"
    private var started = false
    @Published private(set) var guideReady = false
    private var poolStop: String?

    /// madeira-bcd 2026-11-29: the preceding start ended before the JIT pool was ready. Show this once from the phase marker,
    /// ahead of the separate memory-limit notice.
    static let poolStopTitle = "上次启动提前结束"
    /// Round 630 (agent A1 S6): the box's title for a copy that cannot use JIT.
    static let notDebuggableTitle = "无法开启 JIT"
    static let poolStopWords = "上次游戏启动时，GLaDiOS 在 JIT 内存准备就绪前就已退出。"
        + "请先检查「设置 › JIT 与 VPN」，然后重新启动游戏。若再次出现，可在「设置 › 日志与诊断」中查看上次启动的最后一步。"
    func lastStartStoppedDuringPoolSetup() {
        if started {
            if message == nil { title = Self.poolStopTitle; message = Self.poolStopWords }
        } else {
            poolStop = Self.poolStopWords
        }
    }

    /// When the library first appears, once per run.
    func start() {
        guard !started else { return }
        started = true
        if let words = poolStop {
            poolStop = nil
            title = Self.poolStopTitle
            message = words
            return
        }
        // Round 630 (agent A1 S6; YKKBBN): a copy signed without get-task-allow can never turn JIT on, and said so only when Play was
        // pressed. Said at the first library screen of every run, before the memory-limit words (which then wait for a later run).
        if !SigningStatus.current.debuggable {
            title = Self.notDebuggableTitle
            message = SigningStatus.notDebuggableMessage
            return
        }
        guideReady = true
    }
}
