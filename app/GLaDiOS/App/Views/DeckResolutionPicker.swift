// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The first choice is a policy. Every other choice pins an exact Windows
/// desktop size, even when it happens to match the current device today.
enum DeckResolutionPicker {
    static func setting(_ value: String, metalFX: Bool) -> BCDGameSetting {
        let groups = ResolutionChoices.groups()
        let current = ResolutionChoices.defaultValue.replacingOccurrences(of: "x", with: " × ")
        var sizes = [BCDGameChoice(value: DeckDisplayPolicy.followPanel,
                                   label: "自动匹配本机 · " + current, group: "跟随设备")]
        for group in groups {
            let title = shape(group.title)
            sizes += group.choices.map { BCDGameChoice(value: $0.value, label: name($0), group: title) }
        }
        if let fx = ResolutionChoices.metalFX(in: groups), metalFX || value == fx.value {
            sizes.append(BCDGameChoice(value: fx.value, label: name(fx), group: "其他尺寸"))
        }
        if !sizes.contains(where: { $0.value == value }),
           let saved = ResolutionChoices.extra(value, in: groups, note: "saved") {
            sizes.append(BCDGameChoice(value: value, label: name(saved), group: "其他尺寸"))
        }
        return BCDGameSetting(id: "resolution", title: "分辨率", kind: .choice(sizes), value: value,
                              defaultValue: DeckDisplayPolicy.followPanel,
                              note: "自动匹配本机按屏幕比例设置 Windows 虚拟显示器，换设备后会重新计算。选择具体尺寸可锁定分辨率。游戏自身设置或超分方案可能改变实际画面。")
    }

    private static func name(_ choice: ResolutionChoices.Choice) -> String {
        let notes = ["light": "轻量", "≈1080p": "约 1080p", "native": "原生", "720 lines": "720 行",
                     "for MetalFX 1.5×": "适合 MetalFX 1.5×", "saved": "原有设置", "default": "设备推荐"]
        let size = "\(choice.w) × \(choice.h)"
        guard let key = choice.label.components(separatedBy: " · ").last, let label = notes[key] else { return size }
        return size + " · " + label
    }

    private static func shape(_ title: String) -> String {
        let parts = ["This screen's shape": "本机屏幕比例", "16:9 widescreen": "16:9 宽屏",
                     "4:3 classic": "4:3 经典", "fills this screen": "铺满屏幕",
                     "bars above and below": "上下有黑边", "bars at the sides": "两侧有黑边"]
        return title.components(separatedBy: " · ").map { parts[$0] ?? $0 }.joined(separator: " · ")
    }
}
