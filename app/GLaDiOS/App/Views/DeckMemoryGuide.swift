// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension DeckMemoryAccess {
    #if !IDECK_PREVIEW
    private static let embeddedGrant = profileGrant(DeviceDiagnostics.embeddedProfile())
    #endif

    @MainActor static func current() -> Self {
        #if IDECK_PREVIEW
        let fixture = UserDefaults.standard.string(forKey: "DeckMemoryProfile")
        return Self(granted: fixture == nil || fixture == "granted",
                    profileAllows: fixture == "unknown" ? nil : fixture != "missing",
                    limitBytes: fixture == nil || fixture == "granted" ? 6_379_000_000 : 4 << 30, physicalBytes: 8 << 30)
        #else
        let status = BCDMemoryLive.measure()
        let hint = status.increasedLimit ? nil : embeddedGrant
        return Self(granted: status.increasedLimit, profileAllows: hint,
                    limitBytes: status.limitBytes, physicalBytes: status.deviceBytes)
        #endif
    }

    var explanation: String {
        switch status {
        case .granted:
            "当前签名已包含提高内存上限的权限。实际可用内存还取决于机型和系统状态。"
        case .missingSignature:
            "描述文件已允许提高上限，但当前签名没有保留这项权限。请让原签名工具为 GLaDiOS 主程序保留它。"
        case .missingProfileGrant:
            "当前描述文件没有这项权限。请用原签名工具为 GLaDiOS 主程序申请权限并更新描述文件。"
        case .unknownProfile:
            "无法核对描述文件。请用原签名工具检查主程序的描述文件和最终签名，两处都要包含这项权限。"
        }
    }

    // The prompt may leave the device only when the user copies or shares it.
    // No app identifier, team, device, profile, log or game information.
    var repairPrompt: String {
        """
        请按 https://www.gladios.org/AGENTS.md 修复本机 GLaDiOS 的「提高内存上限」权限。\(explanation)
        先只读核对设备、版本和原签名，已授权只需验收。同版工具支持时用 auto --repair-memory。沿用原版本、签名工具、账号、团队、应用标识和钥匙串组，保留数据、配对、两个助手和已有权限，不要卸载或降权。
        优先复用已有授权。需向 Apple 申请或覆盖安装时，先说明影响、确认游戏已退出和备份可用，并征得我同意。只为主程序申请 Increased Memory Limit。登录和系统授权由我完成。装完回读确认 memoryLimit=true 和两个助手都在。
        """
    }
}

/// Reuse the same diagnosis and controller navigation from the library,
/// Settings, installation check and an affected game's details.
struct DeckMemoryGuide: View {
    static let prefix = "ideck.memory."
    @Environment(\.scenePhase) private var phase
    @State private var access = DeckMemoryAccess.current()
    @State private var route: Route?
    @State private var copied = false
    @State private var checked = false

    private enum Route: String, CaseIterable {
        case mac, windows, phone

        var title: String {
            switch self {
            case .mac: "用 Mac 和 Xcode 签名"
            case .windows: "用 Windows 签名"
            case .phone: "用手机上的签名工具"
            }
        }

        var steps: [String] {
            switch self {
            case .mac: [
                "用数据线连接设备。在 Xcode 的 Settings › Apple Accounts 登录原账号。普通账号选择原来的 Personal Team。",
                "用上方指令让电脑处理。自行构建时，选主程序的 Signing & Capabilities › + Capability，添加 Increased Memory Limit，开启自动签名。",
                "核对原团队和应用标识，按提示批准签名。保留 JIT 助手和内存助手，覆盖安装后重新打开 GLaDiOS。"
            ]
            case .windows: [
                "连接设备，用上方指令检查本机开发证书和描述文件。已有匹配授权时，电脑可直接重签。",
                "缺少授权时，用同版 Windows 包的离线助手准备待签 IPA，再在原签名工具中为主程序启用 Increased Memory Limit。离线助手不能签发权限。",
                "确认是原账号、原应用标识并保留两个助手，再覆盖安装。若工具会删除权限或扩展，请停下并保留原安装。"
            ]
            case .phone: [
                "打开最初安装 GLaDiOS 的签名工具，检查是否支持 Increased Memory Limit。请继续使用原账号和应用标识。",
                "例如，原来使用 AltStore Classic 的用户可用 2.2 或更新版本，在 My Apps 点「+」选择同版 GLaDiOS IPA，保留两个扩展并完成签名。",
                "如果它提示要卸载、改标识或移除扩展，请取消。工具不支持时，用上方指令在电脑上检查可用的签名方式。"
            ]
            }
        }
    }

    var body: some View {
        ScrollViewReader { reader in
            guide.onChange(of: route) { _, selection in
                if let selection {
                    reader.scrollTo(Self.prefix + selection.rawValue, anchor: .top)
                }
            }
        }
    }

    private var guide: some View {
        DeckMenuSheet(title: "提高内存上限", prefix: Self.prefix,
                      order: access.granted ? ["check"] : ["copy"] + Route.allCases.map(\.rawValue) + ["check"],
                      done: access.granted ? "完成" : "稍后") {
            diagnosis
            if !access.granted {
                handoff
                DeckSheetGroup(title: "按原签名方式查看步骤") {
                    ForEach(Route.allCases, id: \.self) { item in
                        routeRow(item)
                    }
                }
            }
            DeckSheetGroup {
                Button(action: recheck) {
                    Label(checked && !access.granted ? "仍未授权 · 再次检查" : "重新检查授权", systemImage: "arrow.clockwise")
                }.deckFocus(Self.prefix + "check", action: recheck)
            }
            Text(verbatim: footer)
                .font(.footnote).foregroundStyle(DeckInk.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onChange(of: phase) { _, value in
            if value == .active { access = .current() }
        }
    }

    private var diagnosis: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(access.granted ? "主程序已授权" : "正在使用系统默认上限",
                  systemImage: access.granted ? "checkmark.seal.fill" : "memorychip")
                .font(.headline).foregroundStyle(access.granted ? Color.green : .orange)
            if let limit = access.limitMiB {
                Text(verbatim: "当前进程上限约 \(limit) MiB").font(.subheadline.monospacedDigit())
            }
            if !access.granted {
                Text("大型游戏可能提前退出。普通 Apple 账号也能申请，但需要重新签名，GLaDiOS 无法自行开通。")
            }
            Text(verbatim: access.explanation).foregroundStyle(DeckInk.muted)
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var handoff: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: copy) {
                    Label(copied ? "已复制修复指令" : "复制电脑修复指令",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                        .padding(.horizontal, 8).foregroundStyle(DeckInk.base)
                        .background(DeckInk.active, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(DeckPress())
                .bcdFocusable(Self.prefix + "copy", cornerRadius: 12, action: copy)
                .id(Self.prefix + "copy").accessibilityIdentifier(Self.prefix + "copy")
                ShareLink(item: access.repairPrompt) {
                    Image(systemName: "square.and.arrow.up").frame(width: 48, height: 48)
                        .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityLabel("分享电脑修复指令")
            }
            Text("用数据线连接电脑，将指令粘贴到电脑上的编程助手。先退出游戏、备份存档，再用原账号和标识覆盖安装。请勿卸载。")
                .font(.footnote).foregroundStyle(DeckInk.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func routeRow(_ item: Route) -> some View {
        let expanded = route == item
        let toggle = { route = route == item ? nil : item }
        return VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack {
                    Text(verbatim: item.title)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.bold()).foregroundStyle(DeckInk.muted)
                }
            }
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .deckFocus(Self.prefix + item.rawValue, action: toggle)
            if expanded {
                ForEach(Array(item.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\(index + 1)").bold().foregroundStyle(DeckInk.active)
                        Text(verbatim: step).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline).padding(.horizontal, 12).padding(.bottom, 6)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var footer: String {
        if access.granted { return "当前进程上限是估算值，游戏还需与 GLaDiOS 共享这部分内存。" }
        return "覆盖安装后，重开 GLaDiOS 会自动检查。也可在「设置 › 关于 GLaDiOS › 安装自检」确认「提高内存上限」显示已授权。"
    }

    private func copy() {
        UIPasteboard.general.string = access.repairPrompt
        copied = true
    }

    private func recheck() {
        access = .current()
        checked = true
    }
}

struct DeckMemorySettingsAction: View {
    let section: BCDSettingsSection
    @EnvironmentObject private var model: BCDSettingsModel
    @State private var presented = false

    var body: some View {
        BCDSettingsActionRow(id: BCDSettingsID.control(section, "memoryGuide"), title: "提高内存上限",
                             note: "查看未授权的原因和修复步骤。普通 Apple 账号也可申请。",
                             detail: "未授权") {
            model.cover({ presented = false }, layer: DeckMemoryGuide.prefix)
            presented = true
        }
        .sheet(isPresented: $presented, onDismiss: { model.cover(nil) }) {
            DeckMemoryGuide()
        }
    }
}

/// Count an impression only once the sheet is actually visible. In
/// particular, a launch used just for deployment may end during onboarding.
struct DeckMemoryStartup: ViewModifier {
    let focus: BCDFocus
    let ready: Bool
    let granted: Bool
    @Environment(\.scenePhase) private var phase
    @State private var build: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: ready && phase == .active, initial: true) { _, canPresent in
                guard canPresent, build == nil else { return }
                build = DeckMemoryAccess.pendingBuild(granted: granted,
                    info: Bundle.main.infoDictionary ?? [:], defaults: .standard)
            }
            .sheet(isPresented: Binding(get: { build != nil }, set: { if !$0 { build = nil } }),
                   onDismiss: BCDPresentation.didClose) {
                DeckMemoryGuide()
                    .environmentObject(focus)
                    .onAppear {
                        if let build {
                            UserDefaults.standard.set(build, forKey: DeckMemoryAccess.shownKey)
                        }
                    }
            }
    }
}
