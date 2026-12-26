// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import SwiftUI

// The experimental EA store in BCD's interface (docs/EA.md): its card in Settings › Accounts, with the switch that turns it on. Engine-bound
// (it reads EALibrary), and outside app/Madeira's top level, so the preview build never compiles it. Built from BCDSectionKit like the Accounts
// cards beside it. EA's sign-in is EA's own login page in BCD's sign-in sheet (BCDLiveStoreEA.signInToEA), not a form of ours.

/// The switch and the sign-out.
@MainActor enum BCDEAActions {
    /// Turns the experimental store on or off (`env.BCD_EA` in bcd.cfg; removed when off). Off, nothing of EA is read, fetched, written or listened
    /// to (EALibrary.switchedOff stops what runs); installed games and the sign-in stay.
    static func setEnabled(_ on: Bool) {
        MadeiraConfig.set("env.BCD_EA", on ? "1" : nil)
        if on {
            EALog.event("[ea-library] switched on")
        } else {
            EALibrary.shared.switchedOff()
            EALog.event("[ea-library] switched off")
        }
        BCDEASignal.shared.changed()
        BCDStoresUI.shared.refresh()
    }

    static func signOut() {
        EALibrary.shared.signOut()
        BCDEASignal.shared.changed()
        BCDStoresUI.shared.refresh()
    }
}

struct BCDEACard: View {
    @ObservedObject private var ui = BCDStoresUI.shared
    private static var prefix: String { "settings.accounts.ea." }

    var body: some View {
        BCDSectionKit.Card(eyebrow: "EA 游戏（实验性）", symbol: "flask") {
            BCDSectionKit.SwitchRow(
                title: "在 GLaDiOS 中启用 EA 游戏",
                detail: EALibrary.enabled
                    ? "已开启。可在游戏库的「EA 游戏」中查看。"
                    : "已关闭。GLaDiOS 不会连接 EA。",
                isOn: EALibrary.enabled, id: Self.prefix + "switch") { BCDEAActions.setEnabled($0) }
            if EALibrary.enabled {
                BCDEAAccount(ea: EALibrary.shared)
            }
            BCDSectionKit.Note(
                text: "此为实验功能。GLaDiOS 登录 EA 账户，从 EA 服务器下载并启动游戏，运行期间提供相应的本地服务，无需启动 EA app。EA 未参与开发，也不提供支持。部分游戏可能无法运行。依赖 EA 内核反作弊的游戏（如《战地 2042》及后续作品、EA SPORTS FC、Madden）无法运行。目前没有云存档、好友和叠加界面。也可在游戏库中通过 Wine 单独运行 EA app。",
                symbol: "flask")
        }
    }
}

/// The signed-in or signed-out part once the store is on.
private struct BCDEAAccount: View {
    @ObservedObject var ea: EALibrary
    @ObservedObject private var ui = BCDStoresUI.shared
    private static var prefix: String { "settings.accounts.ea." }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if ea.signedIn {
                HStack(spacing: 14) {
                    BCDSectionKit.StoreAvatar(name: ea.accountName ?? "EA 账户")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ea.accountName ?? "EA 账户").bcdFont(.heading, 19).lineLimit(1)
                        Text("EA 账户").bcdFont(.body, 14).foregroundStyle(BCDStyle.textSoft).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    BCDStatusChip(text: "Signed in", color: BCDStyle.mint)
                }
                .accessibilityElement(children: .combine)
                BCDSectionKit.Note(text: "已在游戏库中列出 EA 游戏。启动时需要登录该账户，以获取游戏许可和 EA app 设置。", symbol: "info.circle")
                if ui.question == "ea.signout" {
                    BCDSectionKit.Confirm(
                        title: "退出 EA 账户？",
                        message: "GLaDiOS 会移除此 \(BCDSectionKit.deviceWord) 钥匙串中的 EA 登录信息和本地游戏列表。已安装的游戏会保留，再次启动前需要重新登录。",
                        choices: [
                            .init(title: "Sign out", kind: .danger, id: Self.prefix + "signout.confirm") {
                                _ = ui.close(focusing: Self.prefix + "signin")
                                BCDEAActions.signOut()
                            },
                            .init(title: "Cancel", kind: .outline, id: Self.prefix + "signout.cancel") {
                                _ = ui.close(focusing: Self.prefix + "signout")
                            },
                        ])
                } else {
                    BCDSectionKit.ActionButton(title: "Sign out", symbol: "rectangle.portrait.and.arrow.right", kind: .danger,
                                               id: Self.prefix + "signout") {
                        ui.remember(Self.prefix + "signout")
                        ui.ask("ea.signout", focusing: Self.prefix + "signout.cancel")
                    }
                }
            } else {
                Text("登录后可在 GLaDiOS 查看、下载和游玩 EA 账户中的游戏。")
                    .bcdFont(.body, 14).foregroundStyle(BCDStyle.textSoft).fixedSize(horizontal: false, vertical: true)
                BCDSectionKit.ActionButton(title: "登录 EA", symbol: "person.crop.circle.badge.plus", kind: .primary, fill: true,
                                           id: Self.prefix + "signin") { BCDLiveStore.shared.signIn(.ea) }
                BCDSectionKit.Note(text: "请在 EA 官方页面登录，GLaDiOS 不会读取密码。如无法在应用内完成，请轻点登录页顶部的「使用 Safari」。",
                                   symbol: "safari")
            }
        }
        .onAppear { ea.start() }
    }
}
