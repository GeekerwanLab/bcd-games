// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 125hz
// Copyright 2026 thebcd69 (BCD)
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Portions copyright 2026 creeper4004: colour profiles and Settings > Appearance, from thebcd69/bcd-games pull request #27; GPL-3.0-only, modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.
// Derived from Onboarding.swift (125hz) by BCD (thebcd69), 2026-10-18: the same setup steps with BCD's
// own look and wording. Not BCD Material: LICENSE-BCD.md's terms cover files BCD wrote from scratch.

// Modified by BCD on 2026-12-03 for the selected interface appearance.
// Modified by BCD on 2026-12-14 for local connection recovery.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// BCD's first-run setup (2026-10-18): BCD's own look (BCDStyle) and wording over the setup
/// steps OnboardingRules and OnboardingModel (Onboarding.swift) define. The steps and
/// what each does are unchanged: LocalDevVPN, the JIT method (built-in pairing, a
/// pairing file, StikDebug) and the JIT shortcut, Steam sign-in, Valve's client files
/// for BCD Dock, Wine Mono. Every step can be put off; Settings › JIT and Settings ›
/// Steam reopen the whole setup. Log tag: [onboarding] (no names, tokens or paths).
struct OnboardingView: View {
    @ObservedObject private var model = OnboardingModel.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var pairing = OnDevicePairing.shared
    @ObservedObject private var signIn = SteamSignInModel.shared
    @ObservedObject private var dock = MadeiraDockModel.shared
    @ObservedObject private var shortcut = JITNetworkShortcut.shared
    @ObservedObject private var mono = WineMonoModel.shared
    @ObservedObject private var vcrt = VCRuntime.shared
    @State private var showSignIn = false
    /// For BCD's pairing panel (BCDJIT.swift); setup is touch only, so it reads no controller.
    @StateObject private var pairingFocus = BCDFocus(watchControllers: false)
    @State private var importingPairingFile = false
    @State private var pairingImportError: String?
    @State private var jitPath: JITSetupPath?
    /// Checked again whenever BCD returns to the front (from the App Store, say).
    @State private var localDevVPNInstalled = LocalDevVPN.isInstalled
    @Environment(\.scenePhase) private var scenePhase

    enum JITSetupPath: String {
        case onDevice = "in-app", pairingFile = "pairing-file", stikDebug = "stikdebug"
        /// After a method is set up (iOS 27): the JIT shortcut, on its own page.
        case shortcut
    }

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    var body: some View {
        NavigationStack {
            ZStack {
                BCDBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if let position = OnboardingRules.position(of: model.step, in: model.steps), position.count > 1 {
                            progress(position.number, of: position.count)
                        }
                        switch model.step {
                        case .welcome: welcome
                        case .localDevVPN: localDevVPNPage
                        case .jit: jitPage
                        case .signIn: signInPage
                        case .dockClient: dockClientPage
                        case .wineMono: wineMonoPage
                        case .vcRuntime: vcRuntimePage
                        case .done: donePage
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 28)
                    .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity)
                    .animation(.default, value: jitPath)
                    .animation(.default, value: pairing.phase)
                }
            }
            .foregroundStyle(BCDStyle.text)
            .tint(BCDStyle.lavender)
        }
        .preferredColorScheme(BCDEdition.colorScheme)
        .interactiveDismissDisabled()
        .sheet(isPresented: $showSignIn) { BCDSteamSignInSheet() }   // BCD's own sign-in (BCDAccountsLive.swift)
        .fileImporter(isPresented: $importingPairingFile,
                      allowedContentTypes: [.propertyList, .data]) { result in
            switch result {
            case .success(let url):
                jit.importPairingFile(url)
                if jit.pairingImported {
                    jit.method = .builtIn
                    pairingImportError = nil
                    LogStore.shared.log("[onboarding] JIT method=built-in pairing=imported")
                }
            case .failure(let failure):
                pairingImportError = failure.localizedDescription
                LogStore.shared.log("[onboarding] pairing import failed")
            }
        }
        .onAppear {
            jit.refreshPairingStatus()
            signIn.refresh()
            dock.refresh()
            localDevVPNInstalled = LocalDevVPN.isInstalled
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { localDevVPNInstalled = LocalDevVPN.isInstalled }
        }
    }

    // MARK: Pieces

    /// "2 / 5" with a bar of segments, lit up to the current step.
    private func progress(_ number: Int, of count: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(1...count, id: \.self) { index in
                    Capsule()
                        .fill(index <= number ? AnyShapeStyle(BCDStyle.glow) : AnyShapeStyle(BCDStyle.stroke))
                        .frame(height: 5)
                }
            }
            Text("\(number) / \(count)").font(BCDStyle.label(13)).foregroundStyle(BCDStyle.textSoft).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(number) 步，共 \(count) 步")
    }

    private func primary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }.buttonStyle(BCDPrimaryButtonStyle())
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(BCDSecondaryButtonStyle())
    }

    private func note(_ text: LocalizedStringKey, symbol: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
            .font(BCDStyle.body(14)).foregroundStyle(BCDStyle.textSoft)
    }

    private func status(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(BCDStyle.heading(17)).foregroundStyle(BCDStyle.mint)
    }

    private func failure(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(BCDStyle.body(15)).foregroundStyle(BCDStyle.alert)
    }

    private func point(_ number: Int, _ text: LocalizedStringKey, done: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            ZStack {
                if done {
                    Circle().fill(BCDStyle.mint.opacity(0.18))
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(BCDStyle.mint)
                } else {
                    Circle().fill(BCDStyle.glow)
                    Text("\(number)").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(BCDStyle.onAccent)
                }
            }
            .frame(width: 26, height: 26).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            .accessibilityHidden(true)
            Text(text).font(BCDStyle.body(16)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(done ? BCDStyle.textSoft : BCDStyle.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? Text("完成") : Text(""))
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            DeckMark(decorative: false).frame(width: 84, height: 84)
            if !OnboardingModel.debuggable {
                // Night round 2026-11-11 (A1 S8): a copy signed without get-task-allow can never turn JIT on; none of the setup pages could help it.
                Text("此版本暂时无法运行游戏").font(BCDStyle.title(34)).accessibilityAddTraits(.isHeader)
                Text(SigningStatus.notDebuggableMessage).font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
                primary("好", symbol: "checkmark") { model.finish() }.padding(.top, 6)
            } else if model.since > 0 {
                // After an update: only the pages added since this device last ran setup.
                Text("新增设置").font(BCDStyle.title(34)).accessibilityAddTraits(.isHeader)
                Text("自上次设置后，GLaDiOS 新增了以下功能：").font(BCDStyle.body(18)).foregroundStyle(BCDStyle.textSoft)
            } else {
                Text("开始畅玩").font(BCDStyle.title(34)).accessibilityAddTraits(.isHeader)
                Text("用 GLaDiOS 在此 \(device) 上运行 Windows 游戏和支持的 Mac 游戏。").font(BCDStyle.body(19))
                Text("下面将介绍各项设置。每一步都可以跳过，稍后可随时回来设置。")
                    .font(BCDStyle.body(15)).foregroundStyle(BCDStyle.textSoft).fixedSize(horizontal: false, vertical: true)
            }
            if OnboardingModel.debuggable {
                let pages = model.steps
                let offered: [LocalizedStringKey] =
                    (pages.contains(.localDevVPN) ? ["为 JIT 设置本地连接"] : [])
                    + (pages.contains(.jit) ? ["选择此设备启用 JIT 的方式"] : [])
                    + (pages.contains(.signIn) ? ["连接 Steam 账户"] : [])
                    + (pages.contains(.dockClient) ? ["获取 GLaDiOS Dock 所需的 Steam 客户端文件"] : [])
                    + (pages.contains(.wineMono) ? ["为 .NET 游戏添加 Wine Mono"] : [])
                    + (pages.contains(.vcRuntime) ? ["获取大多数游戏所需的微软 Visual C++ 运行库"] : [])
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(offered.indices, id: \.self) { index in point(index + 1, offered[index]) }
                }
                .bcdCard(padding: 18)
                primary("开始设置", symbol: "arrow.right") { model.next() }.padding(.top, 6)
                secondary("暂时跳过") { model.skip() }
            }
        }
    }

    /// This page is offered when setup could not find LocalDevVPN.
    private var localDevVPNPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "本地连接")
            Text("GLaDiOS 的 JIT 辅助进程通过兼容的本地 VPN 连接此 \(device)。已有可用连接时，请继续，并在「设置 › JIT 与 VPN」中测试。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            if localDevVPNInstalled {
                status("LocalDevVPN 可用")
                primary("继续", symbol: "arrow.right") { model.next() }
            } else {
                note("如果以前下载过 LocalDevVPN，请尝试从 App Store 账户重新下载。", symbol: "arrow.down.app")
                primary("继续", symbol: "arrow.right") { model.next() }
                secondary("重新下载帮助") {
                    UIApplication.shared.open(LocalDevVPN.redownloadHelp)
                }
            }
        }
    }

    // JIT: pick one of three methods, then follow its numbered steps.

    private var pairedOnDevice: Bool { jit.pairingImported && jit.pairingSource == .onDevice }
    private var fileImported: Bool { jit.pairingImported && jit.pairingSource == .imported }

    @ViewBuilder private var jitPage: some View {
        switch jitPath {
        case nil: jitChoices
        case .onDevice: onDeviceGuide
        case .pairingFile: pairingFileGuide
        case .stikDebug: stikDebugGuide
        case .shortcut: shortcutPage
        }
    }

    private var jitChoices: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "开启 JIT")
            Text("运行 Windows 游戏和使用内置 Mac 运行环境的游戏需要 JIT。请选择此 \(device) 开启 JIT 的方式。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) {
                jitChoice("内置", symbol: "iphone.radiowaves.left.and.right",
                          detail: !OnDevicePairing.isSupported ? "需要 iOS 27 或更新版本。"
                              : pairedOnDevice ? "此 \(device) 已配对。"
                              : "只需在“设置”中配对一次，无需电脑。",
                          done: pairedOnDevice, enabled: OnDevicePairing.isSupported) { choose(.onDevice) }
                jitChoice("内置，使用配对文件", symbol: "doc.badge.plus",
                          detail: fileImported ? "已添加配对文件。" : "导入在电脑上创建的配对文件。",
                          done: fileImported) { choose(.pairingFile) }
                jitChoice("StikDebug", symbol: "ant",
                          detail: "让 StikDebug 开启 JIT。",
                          done: jit.method == .stikDebug) { choose(.stikDebug) }
            }
            secondary("稍后决定") { model.next() }
        }
    }

    private var onDeviceGuide: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "配对此 \(device)")
            VStack(alignment: .leading, spacing: 16) {
                point(1, "连接无线局域网，轻点**开始配对**，并允许访问本地网络。",
                      done: pairing.phase != .idle || pairedOnDevice)
                point(2, "在“设置 › 隐私与安全性 › 开发者模式”中滚动到底部，轻点**与 \(OnDevicePairing.hostName) 配对**。",
                      done: pairing.isShowingPin || pairedOnDevice)
                point(3, "输入 GLaDiOS 显示的配对码，也可在屏幕顶部横幅和通知中查看。",
                      done: pairedOnDevice)
            }
            .bcdCard(padding: 18)
            if pairedOnDevice {
                status("此 \(device) 已配对")
                vpnNote
                primary("继续", symbol: "arrow.right") { useBuiltIn() }
                secondary("重新配对") { startPairing() }
            } else {
                primary("开始配对", symbol: "dot.radiowaves.left.and.right") { startPairing() }
                    .disabled(pairing.active)
                BCDJITPairingPanel(run: BCDJITLive.pairingRun(), idPrefix: "setup.jit.") { pairing.cancel() }
                    .environmentObject(pairingFocus)
            }
            secondary("查看其他方式") { leaveGuide() }
        }
    }

    private var pairingFileGuide: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "添加配对文件")
            VStack(alignment: .leading, spacing: 16) {
                point(1, "按照 [StikDebug 配对文件指南](https://github.com/StikDebug/StikDebug-Guide/blob/main/pairing_file.md) 在电脑上为此 \(device) 创建配对文件。",
                      done: fileImported)
                point(2, "使用“文件”或隔空投送传到此 \(device)。", done: fileImported)
                point(3, "轻点**选择配对文件**并选中该文件。", done: fileImported)
            }
            .bcdCard(padding: 18)
            note("GLaDiOS 将配对文件存储在此 \(device) 的钥匙串中。", symbol: "lock.fill")
            if fileImported {
                status("已添加配对文件")
                vpnNote
                primary("继续", symbol: "arrow.right") { useBuiltIn() }
                secondary("选择其他文件") { importPairingFile() }
            } else {
                primary("选择配对文件", symbol: "folder") { importPairingFile() }
            }
            if let error = pairingImportError ?? jit.error {
                failure(error)
            }
            secondary("查看其他方式") { leaveGuide() }
        }
    }

    private var stikDebugGuide: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "使用 StikDebug")
            VStack(alignment: .leading, spacing: 16) {
                point(1, "安装 [StikDebug](https://github.com/StikDebug/StikDebug/releases/latest)，并添加此 \(device) 的配对文件。")
                point(2, "连接本地 VPN，然后在**设置 › JIT 与 VPN** 中轻点**测试**检查连接。")
                point(3, "每次启动游戏时，GLaDiOS 会转到 StikDebug 启用 JIT，再自动返回。")
            }
            .bcdCard(padding: 18)
            primary("使用 StikDebug", symbol: "arrow.right") {
                jit.method = .stikDebug
                LogStore.shared.log("[onboarding] JIT method=StikDebug")
                finishJIT()
            }
            secondary("查看其他方式") { leaveGuide() }
        }
    }

    /// Users without the optional LocalDevVPN shortcut connect their VPN separately.
    @ViewBuilder private var vpnNote: some View {
        let link = DeckJITNetwork.shared
        if jitPath != .stikDebug && link.embedded && link.automatic {
            note("游戏启动时会自动使用内置 VPN。首次请允许添加「GLaDiOS JIT」配置，JIT 代码区就绪后会自动断开。", symbol:"bolt.shield")
        } else if jitPath != .stikDebug && link.automatic && link.available && !link.usesWireGuard && getenv("LC_HOME_PATH") == nil {
            note("点「开始游戏」时会短暂打开 LocalDevVPN，JIT 就绪后自动断开并返回。", symbol:"network")
        } else if link.embedded || !JITShortcutFile.supported || !localDevVPNInstalled || getenv("LC_HOME_PATH") != nil {
            note("启动游戏前，请连接本地 VPN，并在**设置 › JIT 与 VPN** 中轻点**测试**。",
                 symbol: "network")
        }
    }

    private func jitChoice(_ title: String, symbol: String, detail: String, done: Bool, enabled: Bool = true,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(BCDStyle.glow).frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(BCDStyle.heading(17)).foregroundStyle(BCDStyle.text)
                    Text(detail).font(BCDStyle.body(14)).foregroundStyle(BCDStyle.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: done ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(done ? BCDStyle.mint : BCDStyle.textSoft)
            }
            .bcdCard(padding: 16)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }

    private func choose(_ way: JITSetupPath) {
        pairingImportError = nil
        LogStore.shared.log("[onboarding] JIT way=\(way.rawValue)")
        jitPath = way
    }

    private func leaveGuide() {
        if pairing.active { pairing.cancel() }
        jitPath = nil
    }

    private func startPairing() {
        pairingImportError = nil
        LogStore.shared.log("[onboarding] JIT in-app pairing started")
        pairing.start()
    }

    private func importPairingFile() {
        pairingImportError = nil
        importingPairingFile = true
    }

    private func useBuiltIn() {
        jit.method = .builtIn
        LogStore.shared.log("[onboarding] JIT method=built-in")
        finishJIT()
    }

    /// Offer the legacy shortcut only where LocalDevVPN and the callback are available.
    private func finishJIT() {
        if jit.method == .builtIn && DeckJITNetwork.shared.automatic && DeckJITNetwork.shared.available {
            model.next()
        } else if JITShortcutFile.supported, localDevVPNInstalled, getenv("LC_HOME_PATH") == nil, JITShortcutFile.url != nil {
            jitPath = .shortcut
        } else {
            model.next()
        }
    }

    /// The JIT shortcut (iOS 27; JITShortcutFile), on its own page so each JIT guide fits
    /// on one screen. Added from its iCloud link (straight to Add Shortcut) or, offline,
    /// from the local copy through the share sheet; then switched on. It drives
    /// LocalDevVPN with LocalDevVPN's own Shortcuts action.
    private var shortcutPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "自动连接")
            Text("JIT 快捷指令会帮你处理网络设置。轻点“启用 JIT”后，它会连接 LocalDevVPN，无无线局域网时会关闭蜂窝数据。游戏启动后会恢复这两项设置及原先连接的 VPN。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 16) {
                point(1, "请保留 **LocalDevVPN**，以便快捷指令正常工作。", done: localDevVPNInstalled)
                point(2, "轻点**添加快捷指令**，然后在“快捷指令”应用中轻点**添加快捷指令**。")
                point(3, "开启下方的**用于 JIT**。", done: shortcut.enabled)
            }
            .bcdCard(padding: 18)
            Button {
                LogStore.shared.log("[jit-shortcut] add: iCloud link")
                UIApplication.shared.open(JITShortcutFile.iCloudLink)
            } label: {
                Label("添加快捷指令", systemImage: "plus.square.on.square")
            }
            .buttonStyle(BCDOutlineButtonStyle())
            if let url = JITShortcutFile.url {
                ShareLink(item: url) {
                    Text("离线时可共享本地副本，然后从列表中选择“快捷指令”。")
                        .font(BCDStyle.body(13)).foregroundStyle(BCDStyle.lavender).frame(maxWidth: .infinity)
                }
            }
            Toggle("用于 JIT", isOn: $shortcut.enabled)
                .font(BCDStyle.label(16)).tint(BCDStyle.fuchsia)
                .bcdCard(padding: 14)
            primary("继续", symbol: "arrow.right") {
                LogStore.shared.log("[onboarding] JIT shortcut on=\(shortcut.enabled ? 1 : 0)")
                model.next()
            }
        }
    }

    private var signInPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "连接 Steam")
            Text(model.steps.contains(.dockClient)
                 ? "通过 GLaDiOS Dock 启动游戏时，GLaDiOS 会将登录信息传给 Valve 的 Steam 客户端，供 Steam 验证游戏所有权。"
                 : "连接 Steam 账户后，GLaDiOS 将使用你的身份启动 Steam 游戏。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                note("密码仅发送给 Steam，GLaDiOS 不会存储密码。", symbol: "lock.fill")
                note("GLaDiOS 将登录信息保存在设备钥匙串中，直到你退出登录。", symbol: "iphone")
            }
            if let name = signIn.accountName {
                status("已连接为 \(name)")
                primary("继续", symbol: "arrow.right") { model.next() }
                secondary("切换账户") {
                    LogStore.shared.log("[onboarding] sign-in replaced")
                    signIn.signOut(); showSignIn = true
                }
            } else {
                primary("登录 Steam", symbol: "person.crop.circle") { showSignIn = true }
                secondary("稍后") { model.next() }
            }
        }
    }

    private var dockClientPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "准备 GLaDiOS Dock")
            Text("GLaDiOS Dock 使用 Valve 官方 Steam 客户端启动已安装的 Steam 游戏，无需显示桌面窗口。GLaDiOS 会直接向 Valve 获取所需的客户端文件。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            if dock.clientInstalled {
                status("Steam 客户端文件已就绪")
                primary("继续", symbol: "arrow.right") { model.next() }
            } else {
                note("将从 Valve 更新服务器下载约 73 MB，每个文件均会核对已知的 SHA-256 哈希值。此过程不会在 Windows 中运行任何程序。",
                     symbol: "checkmark.shield")
                if dock.preparing {
                    HStack(spacing: 12) {
                        ProgressView().tint(BCDStyle.fuchsia)
                        Text(dock.progress).font(BCDStyle.body(15)).foregroundStyle(BCDStyle.textSoft)
                    }
                    .bcdCard(padding: 14)
                } else {
                    if let error = dock.error {
                        failure(error)
                    }
                    primary(dock.error == nil ? "下载文件" : "重试", symbol: "arrow.down.circle.fill") {
                        LogStore.shared.log("[onboarding] components download")
                        dock.prepareClient()
                    }
                }
                // A running download keeps going; Settings › BCD Dock shows it.
                secondary("稍后") { model.next() }
            }
        }
    }

    /// Wine Mono, offered when this device has none: games made with .NET need it. The
    /// download keeps going if the page is left; Settings › .NET Framework shows it.
    private var wineMonoPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: ".NET 游戏")
            Text("部分游戏基于微软 .NET Framework 开发。GLaDiOS 使用 Wine 项目提供的开源 .NET 运行时 Wine Mono 来运行这些游戏。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            if mono.installed {
                status("已安装 Wine Mono")
                primary("继续", symbol: "arrow.right") { model.next() }
            } else {
                note("来自 WineHQ，下载约 42 MB，在设备上占用约 130 MB。大多数游戏无需此组件，也可随时通过“设置”添加。",
                     symbol: "info.circle")
                switch mono.phase {
                case .downloading(let f), .installing(let f):
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: f).tint(BCDStyle.fuchsia)
                        Text(mono.status).font(BCDStyle.body(14)).foregroundStyle(BCDStyle.textSoft).monospacedDigit()
                    }
                    .bcdCard(padding: 14)
                case .idle:
                    if let error = mono.error {
                        failure(error)
                    }
                    primary(mono.error == nil ? "下载 Wine Mono" : "重试", symbol: "arrow.down.circle.fill") {
                        LogStore.shared.log("[onboarding] Wine Mono download")
                        mono.install()
                    }
                }
                secondary("稍后") { model.next() }
            }
        }
    }

    /// Microsoft's Visual C++ runtime, for builds that do not carry it (BCD's public ones):
    /// downloaded from Microsoft by VCRuntime.shared, after the person accepts its licence.
    private var vcRuntimePage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckSetupHeading(title: "Visual C++ 运行库")
            Text("大多数 Windows 游戏由微软 Visual C++ 构建，缺少运行库文件时无法启动。GLaDiOS 可以从微软获取这些文件并存储在此设备上。")
                .font(BCDStyle.body(17)).fixedSize(horizontal: false, vertical: true)
            if vcrt.isAvailable {
                status(vcrt.sourceDescription)
                primary("继续", symbol: "arrow.right") { model.next() }
            } else {
                note("将从微软服务器直接下载约 25 MB。GLaDiOS 仅保留微软提供的原版运行库 DLL，不会运行下载的文件。下载即表示接受微软的运行库许可条款。",
                     symbol: "info.circle")
                Link(destination: URL(string: "https://visualstudio.microsoft.com/license-terms/vs2022-cruntime/")!) {
                    Label("阅读微软许可条款", systemImage: "doc.text")
                        .font(BCDStyle.label(15)).foregroundStyle(BCDStyle.lavender)
                }
                switch vcrt.status {
                case .downloading(let received, let expected):
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: expected > 0 ? Double(received) / Double(expected) : 0).tint(BCDStyle.fuchsia)
                        Text(expected > 0 ? "已下载 \(received / 1_000_000) / \(expected / 1_000_000) MB" : "正在开始下载…")
                            .font(BCDStyle.body(14)).foregroundStyle(BCDStyle.textSoft).monospacedDigit()
                    }
                    .bcdCard(padding: 14)
                    secondary("取消") { vcrt.cancel() }
                case .installing(let fraction):
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: fraction).tint(BCDStyle.fuchsia)
                        Text("正在解包并检查文件…").font(BCDStyle.body(14)).foregroundStyle(BCDStyle.textSoft)
                    }
                    .bcdCard(padding: 14)
                default:
                    if let error = vcrt.lastError {
                        failure(error)
                    }
                    primary(vcrt.lastError == nil ? "接受并下载" : "重试", symbol: "arrow.down.circle.fill") {
                        LogStore.shared.log("[onboarding] VC++ runtime download")
                        vcrt.install()
                    }
                }
                if !vcrt.isBusy {
                    secondary("稍后") { model.next() }
                }
            }
        }
    }

    private var donePage: some View {
        VStack(alignment: .leading, spacing: 20) {
            DeckMark(decorative: false).frame(width: 72, height: 72)
            Text("准备就绪").font(BCDStyle.title(34)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12) {
                if model.steps.contains(.jit) {
                    note("可在「设置 › JIT 与 VPN」中切换方式或添加配对文件。", symbol: "bolt.fill")
                }
                if model.steps.contains(.dockClient) {
                    note("可在“设置 › Steam 客户端”中查看并启动已安装在 GLaDiOS 中的 Steam 游戏。", symbol: "shippingbox")
                    note("要玩 Steam 游戏，请在游戏库中打开游戏，轻点“安装”，然后轻点“开始游戏”。", symbol: "arrow.down.circle")   // round 624 (N S10)
                }
                if model.steps.contains(.wineMono) {
                    note("可在“设置 › .NET 环境”中添加或移除 Wine Mono。", symbol: "shippingbox.and.arrow.backward")
                }
                if model.steps.contains(.vcRuntime) && !vcrt.isAvailable {
                    note("需要 Visual C++ 运行库的游戏必须先下载运行库才能启动。随时可在“设置 › Visual C++”中下载。", symbol: "cpu")
                }
            }
            Text("想修改设置？可在「设置 › JIT 与 VPN」或「设置 › 商店与账号」中重新运行此向导。")
                .font(BCDStyle.body(15)).foregroundStyle(BCDStyle.textSoft).fixedSize(horizontal: false, vertical: true)
            primary("打开我的游戏库", symbol: "square.grid.2x2.fill") { model.finish() }
        }
    }
}
