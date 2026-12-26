// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import SwiftUI
import UIKit

/// Keep Steam online while the user decides. A cancel, failed download or
/// dismissed sheet must never consume the game's one-time install session.
@MainActor final class DeckPartnerInstaller: ObservableObject {
    static let shared = DeckPartnerInstaller()
    struct Request: Identifiable {
        let id = UUID()
        let title: String
        let retry: () -> Void
    }
    @Published var request: Request?
    private var ready: (() -> Void)?
    var busy: Bool { request != nil || ready != nil }

    static func needsWeb(_ game: DockGame, options: [SteamLaunchOption]?, profile: LibraryEntry?) async -> Bool {
        guard DeckPartnerPlan.usesEA(options, app: game.id),
              !BCDGeckoFiles.ready(BCDGeckoFiles.defaultRoot) else { return false }
        let own = profile.map { GameProfile(windowsPath: $0.windowsPath).text } ?? ""
        let text = (profile?.gameConfigText ?? "") + "\n" + own
        let values = MadeiraConfig.parse(text)
        func enabled(_ name: String) -> Bool {
            if let value = values["env." + name], !value.isEmpty { return value != "0" }
            return DockInstallers.flag(name)
        }
        guard enabled("MADEIRA_DOCK_INSTALLERS"), enabled("MADEIRA_DOCK_EA_GECKO") else { return false }
        let drive = MadeiraDock.drive, prefix = MadeiraDock.prefix
        // A game can live on an external drive and the hive can be several MiB.
        // Leave the Steam launch gate in place while doing this read-only work.
        return await Task.detached(priority: .userInitiated) {
            DeckPartnerPlan.needsWeb(game, drive: drive, prefix: prefix,
                                     skip: DockInstallScripts.installSkipNames(text: text))
        }.value
    }

    func prepare(_ game: DockGame, title: String, needsWeb: Bool, retry: @escaping () -> Void) -> Bool {
        guard !busy else { return false }
        guard needsWeb, !BCDGeckoFiles.ready(BCDGeckoFiles.defaultRoot) else { return true }
        LogStore.shared.log("[ideck-launcher] app=\(game.id) ea installer waiting for Wine Gecko")
        request = Request(title: title, retry: retry)
        return false
    }

    func finish(_ item: Request) {
        guard request?.id == item.id, BCDGeckoModel.shared.isReady else { return }
        ready = item.retry
        request = nil
    }

    func dismissed() {
        let action = ready
        ready = nil
        // Re-enter the normal preflight. In particular, never skip cloud
        // checks or start the VPN in the background after a long download.
        if UIApplication.shared.applicationState == .active { action?() }
    }
}

struct DeckPartnerPrompt: ViewModifier {
    @ObservedObject private var flow = DeckPartnerInstaller.shared
    let focus: BCDFocus
    func body(content: Content) -> some View {
        content.sheet(item: $flow.request, onDismiss: flow.dismissed) { item in
            DeckPartnerSheet(item: item)
                .environmentObject(focus)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct DeckPartnerSheet: View {
    let item: DeckPartnerInstaller.Request
    @ObservedObject private var gecko = BCDGeckoModel.shared
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var ownsDownload = false
    @State private var problem: String?
    private let prefix = "partner.web."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("EA app 需要网页组件", systemImage: "globe")
                    .font(.title2.bold()).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text("《\(item.title)》首次安装 EA app 时需要显示网页。GLaDiOS 将从 WineHQ 下载并校验 Wine Gecko（约 \(BCDFormat.bytes(BCDGeckoPin.totalBytes))），其他游戏也能复用。")
                    .foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
                if let problem { Text(problem).foregroundStyle(.orange) }
                if working {
                    if case let .downloading(done, total, _) = gecko.state, total > 0 {
                        ProgressView(value: Double(min(done, total)), total: Double(total))
                        Text(done >= total ? "正在校验文件…" : "正在下载 \(BCDFormat.bytes(done)) / \(BCDFormat.bytes(total))")
                            .font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.muted)
                    } else {
                        ProgressView("正在准备网页组件…")
                    }
                } else {
                    DeckAction(name: problem == nil ? "下载并继续" : "重试", symbol: "arrow.down.circle",
                               fill: true, action: start)
                        .bcdFocusable(prefix + "download", cornerRadius: 24, action: start)
                        .id(prefix + "download")
                }
                DeckAction(name: working && ownsDownload ? "取消下载" : "取消", symbol: "xmark",
                           tone: .subdued, fill: true, action: cancel)
                    .bcdFocusable(prefix + "cancel", cornerRadius: 24, action: cancel)
                    .id(prefix + "cancel")
            }
            .frame(maxWidth: 520).padding(.horizontal, 22).padding(.vertical, 30)
            .frame(maxWidth: .infinity)
        }
        .background(DeckInk.backdrop.ignoresSafeArea()).preferredColorScheme(.dark)
        .modifier(DeckSheetKeys(prefix: prefix, initial: working ? "cancel" : "download",
                                order: working ? ["cancel"] : ["download", "cancel"],
                                done: "取消", onClose: cancel))
        .interactiveDismissDisabled(working)
        .onChange(of: working) { _, downloading in
            // During download Cancel is the only target. On error the same
            // button remains in the list, so a generic focus repair misses it.
            if !downloading, problem != nil, focus.ownsLayer(prefix) {
                focus.focused = prefix + "download"
            }
        }
        .onDisappear { if working { stop() } }
    }

    private func stop() {
        working = false
        if ownsDownload { gecko.cancel() }
        ownsDownload = false
    }

    private func cancel() { stop(); dismiss() }

    private func start() {
        guard !working else { return }
        problem = nil
        working = true
        Task { @MainActor in
            guard working, DeckPartnerInstaller.shared.request?.id == item.id else { return }
            ownsDownload = !gecko.busy
            gecko.log = { LogStore.shared.log($0) }
            defer { working = false; ownsDownload = false }
            do {
                try await gecko.ensure()
                guard working else { return }
                DeckPartnerInstaller.shared.finish(item)
            } catch {
                guard working else { return }
                let issue = error as? BCDLauncherError
                LogStore.shared.log("[ideck-launcher] gecko failed reason=\(issue?.logReason ?? "other")")
                switch issue {
                case .saving, .notEnoughSpace: problem = "无法保存网页组件，请检查可用空间后重试。"
                case .checksum, .redirected, .tooLarge, .notAnInstaller:
                    problem = "文件校验失败，未启动安装器。请稍后重试。"
                case .cancelled: problem = "已取消下载。"
                default: problem = "无法从 WineHQ 下载网页组件，请检查网络后重试。"
                }
            }
        }
    }
}
#endif
