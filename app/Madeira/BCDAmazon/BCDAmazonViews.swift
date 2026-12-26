// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import SwiftUI

// The experimental Amazon Games store in BCD's interface (Porthole port, item 13): its card in Settings › Accounts, with the
// switch that turns it on. Engine-bound (it reads AmazonLibrary), and outside app/Madeira's top level, so the preview build never compiles it.
// Built like the EA card beside it (BCDEA/BCDEAViews.swift). Amazon's sign-in is Amazon's own login page in BCD's sign-in sheet
// (BCDLiveStoreAmazon.signInToAmazon), not a form of ours.

/// The switch and the sign-out.
@MainActor enum BCDAmazonActions {
    /// Turns the experimental store on or off (`env.BCD_AMAZON` in bcd.cfg; removed when off). Off, nothing of Amazon is read, fetched, written
    /// or listened to; installed games and the sign-in stay.
    static func setEnabled(_ on: Bool) {
        MadeiraConfig.set("env.BCD_AMAZON", on ? "1" : nil)
        if on {
            LogStore.shared.log("[amazon] switched on")
        } else {
            AmazonLibrary.shared.switchedOff()
            LogStore.shared.log("[amazon] switched off")
        }
        BCDAmazonSignal.shared.changed()
        BCDStoresUI.shared.refresh()
    }

    static func signOut() {
        AmazonLibrary.shared.signOut()
        BCDAmazonSignal.shared.changed()
        BCDStoresUI.shared.refresh()
    }
}

struct BCDAmazonCard: View {
    @ObservedObject private var ui = BCDStoresUI.shared
    private static var prefix: String { "settings.accounts.amazon." }

    var body: some View {
        BCDSectionKit.Card(eyebrow: "Amazon 游戏（实验性）", symbol: "flask") {
            BCDSectionKit.SwitchRow(
                title: "Use Amazon Games in GLaDiOS",
                detail: AmazonLibrary.enabled
                    ? "已开启。可在游戏库的「Amazon 游戏」中查看。"
                    : "已关闭。GLaDiOS 不会连接 Amazon。",
                isOn: AmazonLibrary.enabled, id: Self.prefix + "switch") { BCDAmazonActions.setEnabled($0) }
            if AmazonLibrary.enabled {
                BCDAmazonAccount(amazon: AmazonLibrary.shared)
            }
            BCDSectionKit.Note(
                text: "此为实验功能。GLaDiOS 按 Amazon Games 的方式登录，列出已购买或通过 Prime Gaming 领取的游戏，从 Amazon 下载并按签名清单逐个核对文件，随后直接启动游戏。Amazon 未参与开发，也不提供支持。要求 Amazon Games 应用保持运行的游戏可能无法启动。",
                symbol: "flask")
        }
    }
}

/// The signed-in or signed-out part once the store is on.
private struct BCDAmazonAccount: View {
    @ObservedObject var amazon: AmazonLibrary
    @ObservedObject private var ui = BCDStoresUI.shared
    private static var prefix: String { "settings.accounts.amazon." }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if amazon.signedIn {
                HStack(spacing: 14) {
                    BCDSectionKit.StoreAvatar(name: amazon.accountName ?? "Amazon 账户")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(amazon.accountName ?? "Amazon 账户").bcdFont(.heading, 19).lineLimit(1)
                        Text(amazon.refreshing ? "Amazon 账户 · 正在读取游戏…" : "Amazon 账户 · \(amazon.owned.count) 款游戏")
                            .bcdFont(.body, 14).foregroundStyle(BCDStyle.textSoft).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    BCDStatusChip(text: "Signed in", color: BCDStyle.mint)
                }
                .accessibilityElement(children: .combine)
                if ui.question == "amazon.signout" {
                    BCDSectionKit.Confirm(
                        title: "Sign out of Amazon Games?",
                        message: "GLaDiOS 将通知 Amazon 移除此设备，并删除此 \(BCDSectionKit.deviceWord) 钥匙串中的登录信息及本地 Amazon 游戏列表。已安装的游戏会保留。",
                        choices: [
                            .init(title: "Sign out", kind: .danger, id: Self.prefix + "signout.confirm") {
                                _ = ui.close(focusing: Self.prefix + "signin")
                                BCDAmazonActions.signOut()
                            },
                            .init(title: "Cancel", kind: .outline, id: Self.prefix + "signout.cancel") {
                                _ = ui.close(focusing: Self.prefix + "signout")
                            },
                        ])
                } else {
                    BCDSectionKit.ActionButton(title: "Sign out", symbol: "rectangle.portrait.and.arrow.right", kind: .danger,
                                               id: Self.prefix + "signout") {
                        ui.remember(Self.prefix + "signout")
                        ui.ask("amazon.signout", focusing: Self.prefix + "signout.cancel")
                    }
                }
            } else {
                Text("Sign in to see the games your Amazon account owns, download them and play them in GLaDiOS.")
                    .bcdFont(.body, 14).foregroundStyle(BCDStyle.textSoft).fixedSize(horizontal: false, vertical: true)
                BCDSectionKit.ActionButton(title: "Sign in to Amazon", symbol: "person.crop.circle.badge.plus", kind: .primary, fill: true,
                                           id: Self.prefix + "signin") { BCDLiveStore.shared.signIn(.amazon) }
                BCDSectionKit.Note(text: "请在 Amazon 官方页面登录，GLaDiOS 不会读取密码。如无法在应用内完成，请轻点登录页顶部的「使用 Safari」。",
                                   symbol: "safari")
            }
        }
        .onAppear { amazon.start() }
    }
}
