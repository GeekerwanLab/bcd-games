// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import SwiftUI

/// User-initiated checks work without launching a process from the PC.
struct DeckInstallCheck: View {
    @State private var report: [String: Any]?
    @State private var testingIcon = false
    @State private var notificationStatus: String?

    private func row(_ label: String, _ value: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: label).foregroundStyle(DeckInk.muted)
            Spacer(minLength: 0)
            Text(verbatim: value).foregroundStyle(warning ? Color.orange : Color.primary)
                .multilineTextAlignment(.trailing).monospacedDigit()
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        BCDSettingsGroup {
            BCDSettingsActionRow(id: BCDSettingsID.control(.about, "installation"),
                                 title: "安装自检", note: "检查扩展、内存授权和屏幕适配，完成后可测试通知图标。结果仅保存在本机。",
                                 symbol: "checkmark.shield") {
                report = DeckDeviceReport.checkInstallation()
            }
        }
        if let report {
            let jit = report["jitHelper"] as? Bool == true
            let memory = report["memoryHost"] as? Bool == true
            let embedded = report["transport"] as? String == "embedded"
            let tunnel = report["packetTunnel"] as? Bool == true
            VStack(alignment: .leading, spacing: 10) {
                row("构建版本", report["build"] as? String ?? "未知")
                row("JIT 助手", jit ? "已安装" : "未检测到", warning: !jit)
                row("内存助手", memory ? "已安装" : "未检测到", warning: !memory)
                row("VPN 通道", embedded != tunnel ? "扩展配置不一致" : (embedded ? "内置" : "外置或手动"),
                    warning: embedded != tunnel)
                let increased = report["memoryLimit"] as? Bool == true
                if increased {
                    row("提高内存上限", "已授权")
                } else {
                    DeckMemorySettingsAction(section: .about)
                }
                if let limit = report["processLimitMiB"] as? Int {
                    row("当前应用内存上限（估算）", "\(limit) MiB")
                }
                row("扩展虚拟地址", report["extendedVA"] as? Bool == true ? "已授权" : "未授权")
                Divider()
                row("屏幕像素", report["panel"] as? String ?? "未知")
                row("新游戏推荐分辨率", report["newGameDefault"] as? String ?? "未知")
                if let supported = report["frameGenerationFX"] as? Bool {
                    row("MetalFX 帧生成", supported ? "设备支持" : "设备不支持")
                }
                if !jit || !memory || embedded != tunnel {
                    Text("请保留现有数据，使用原签名身份重新安装并保留所需扩展。")
                        .font(.footnote).foregroundStyle(.orange)
                }
                Text(verbatim: report["written"] as? Bool == true
                     ? "已生成本次自检结果。安装状态不代表 JIT 已开启。"
                     : "结果未能写入本机缓存，电脑暂时无法读取。")
                    .font(.footnote).foregroundStyle(DeckInk.muted)
            }
            .bcdCard(padding: 16)
            BCDSettingsGroup {
                BCDSettingsActionRow(id: BCDSettingsID.control(.about, "notificationIcon"),
                                     title: "测试通知图标",
                                     note: notificationStatus ?? "使用已有权限，5 秒后发送一条静音通知。无需下载或启动游戏。",
                                     symbol: "bell.badge", enabled: !testingIcon) {
                    guard !testingIcon else { return }
                    testingIcon = true
                    Task { @MainActor in
                        notificationStatus = await DeckNotificationCheck.schedule()
                        testingIcon = false
                    }
                }
            }
            HStack(alignment: .top, spacing: 10) {
                DeckMark().frame(width: 36, height: 36)
                Text("若主屏幕已显示橙眼，通知仍是旧图标，请在游戏和下载结束后重启设备，再发一条测试通知。无需卸载。")
                    .font(.footnote).foregroundStyle(DeckInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
