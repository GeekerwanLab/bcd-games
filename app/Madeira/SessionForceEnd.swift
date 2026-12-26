// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
//
//  SessionForceEnd.swift
//  Madeira
//
//  A game that ignores Close (round 707, G1-S15: Hollow Knight, DEQCHZ; 31 of 330 archive logs with a close request show no return
//  to the library a minute later): the player pressed Quit game, BCD posted Alt+F4, and the game never ended, so the only way out
//  was to kill BCD. The rules below say when BCD offers "立即结束游戏" and what it says. Foundation only and pure
//  (tests/host/check-session-force-end.py): what the library knows goes in, a phase comes out. LibraryModel (Library.swift) keeps the clocks,
//  logs, and ends the session the way the app already ends one that nothing of the game is left in (wine_session_dock_game_quit:
//  the player's quit, not a crash); the in-game menu (BCDSessionLive.swift) shows the row.
//
//  Only a game's session that is showing, after a Close that did not end it in `offerAfter` seconds. A game that closes by itself, a
//  session that has not asked to close, the Windows desktop (whose Close ends it its own way) and a start that is still under way
//  are never touched.

import Foundation

enum SessionForceEnd {
    /// Seconds after the player's Close before "立即结束游戏" is offered.
    static let offerAfter: TimeInterval = 45
    /// Seconds after the player chose to end it before the session still being up is said, with the way out that is left.
    static let recoverAfter: TimeInterval = 10

    enum Phase: Equatable {
        /// Nothing to offer: no Close yet, not 45 s yet, or the session is over.
        case none
        /// The game did not close: the menu offers "立即结束游戏".
        case offered
        /// The player chose it; the engine is ending the session.
        case ending
        /// The player chose it and the session is still up after `recoverAfter` seconds: only closing BCD is left.
        case stuck
    }

    /// - sinceClose: seconds since the player's first Close of this session; nil when the player has not asked to close.
    /// - sinceEnd: seconds since the player chose "立即结束游戏"; nil before.
    /// - sessionUp: the engine's session is still running.
    static func phase(sinceClose: TimeInterval?, sinceEnd: TimeInterval?, sessionUp: Bool) -> Phase {
        guard sessionUp, let sinceClose, sinceClose >= offerAfter else { return .none }
        guard let sinceEnd else { return .offered }
        return sinceEnd >= recoverAfter ? .stuck : .ending
    }

    /// Whether a session may ever be offered this: a game that is showing (not the Windows desktop, not a start under way).
    static func applies(desktop: Bool, launching: Bool) -> Bool { !desktop && !launching }

    // MARK: Words

    /// The session line once it is offered (over the game, at the top).
    static let offerWords = "游戏未响应退出请求。可在菜单中选择「立即结束游戏」，未保存的进度会丢失。"
    static let endingWords = "正在结束游戏…"
    /// The wording the Windows desktop's close error already uses (Library.swift desktopCloseError).
    static let stuckWords = "未能结束游戏，请重新打开 GLaDiOS。"

    /// The menu's row, in place of Quit game while `phase` is `.offered`.
    static let menuTitle = "立即结束游戏"
    static let menuDetail = "游戏未响应退出请求。立即结束会丢失未保存的进度。"
    static let confirmTitle = "立即结束游戏？"
    static let confirmMessage = "将立即结束游戏，未保存的进度会丢失。游戏没有机会在退出前询问是否保存。"
    static let answerTitle = "立即结束游戏"

    /// The line the log gets when the player ends it: how long after Close, and what of the game was still running.
    static func logLine(secondsAfterClose: Int, running: Int, names: String) -> String {
        "[force-end] player ended the game \(secondsAfterClose) s after Close: "
            + (running > 0 ? "\(running) process(es) still run (\(names))" : "no process of its own was left")
    }
}
