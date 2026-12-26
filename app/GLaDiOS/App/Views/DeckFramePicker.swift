// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension DeckFrameMode {
    var label: String {
        switch self {
        case .off: "关闭"
        case .metal: "MetalFX 2×"
        case .video2: "系统视频插帧 2×"
        case .video4: "系统视频插帧 4×"
        case .lossless2: "Lossless Scaling 2×"
        case .lossless3: "Lossless Scaling 3×"
        case .lossless4: "Lossless Scaling 4×"
        }
    }
}

/// Shared presentation for launch settings, the live HUD menu and the offline preview.
struct DeckFramePicker {
    let metal: Bool
    let video: Bool
    var lossless = true

    func setting(_ choice: DeckFrameMode, inherited: DeckFrameMode = .off) -> BCDGameSetting {
        let modes = DeckFrameMode.choices(metal: metal, video: video, lossless: true, current: choice)
        let list = modes.map { mode -> BCDGameChoice in
            var title = mode.label
            var group = "常用"
            if mode == .metal { title += metal ? " · 推荐" : " · 当前不可用" }
            if mode.videoFrames != nil { group = "系统视频插帧 · 实验性" }
            if mode.losslessFrames != nil { group = "Lossless Scaling · 需单独购买" }
            return BCDGameChoice(value: mode.rawValue, label: title, group: group)
        }
        var hint = metal ? "建议原始帧率稳定在 40 FPS 以上时先试 MetalFX 2×。" :
            "当前设备或图形路径不支持 MetalFX 帧生成。"
        hint += "插帧会增加延迟，快速移动时可能出现重影。"
        if video { hint += "系统视频插帧会同时开启实时超分与帧生成。" }
        hint += "Lossless Scaling 需先在「设置 › 图形与显示」中配置。"
        let available = modes.contains(inherited) && (inherited != .metal || metal)
        return BCDGameSetting(id: "framegen", title: "帧生成", kind: .choice(list),
                              value: choice.rawValue, defaultValue: available ? inherited.rawValue : "", note: hint)
    }

    func section(saved: DeckFrameMode, running: DeckFrameMode, session: DeckFrameMode.Session,
                 controls: [BCDMenuRow] = []) -> BCDMenuSection? {
        let modes = DeckFrameMode.choices(metal: metal, video: video, lossless: lossless, current: saved)
        guard modes.count > 1 || !controls.isEmpty else { return nil }
        let buttons = modes.map { mode -> BCDChoice in
            let label = mode.label.replacingOccurrences(of: "Lossless Scaling ", with: "LS ")
                .replacingOccurrences(of: "系统视频插帧 ", with: "视频插帧 ")
            return BCDChoice(id: mode.rawValue, title: label)
        }
        var notes: [String] = []
        if metal { notes.append("推荐先试 MetalFX 2×。") }
        if lossless || saved.losslessFrames != nil { notes.append("LS 指 Lossless Scaling。") }
        if session == .locked { notes.append("重启游戏后生效。") }
        else { notes.append("更换插帧技术需重启游戏。") }
        var rows = [BCDMenuRow(id: "mm.frames", title: "帧生成", detail: notes.joined(),
                               kind: .choice(buttons, selected: saved.rawValue))]
        if saved.losslessFrames != nil && !lossless {
            rows.append(BCDMenuRow(id: "mm.frames.setup", title: "请先在「设置 › 图形与显示」配置 Lossless Scaling。",
                                   kind: .note(.warm)))
        } else if saved == .metal && !metal {
            rows.append(BCDMenuRow(id: "mm.frames.unavailable", title: "当前设备或图形路径不支持 MetalFX 帧生成。",
                                   kind: .note(.warm)))
        } else if saved != running {
            let next = saved == .off ? "下次启动时关闭" : "下次启动使用 " + saved.label
            let text = session.accepts(saved) ? "尚未切换到所选方案" : next
            let now = running == .off ? "本次未插帧" : "本次使用 " + running.label
            rows.append(BCDMenuRow(id: "mm.frames.pending", title: now + "，" + text + "。",
                                   symbol: "arrow.clockwise.circle", kind: .note(.warm)))
        }
        rows.append(contentsOf: controls)
        return BCDMenuSection(id: "mm.frames", rows: rows)
    }
}
