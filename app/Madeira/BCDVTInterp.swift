// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import Foundation

// Apple's VideoToolbox frame interpolation as a frame generator (an experiment; winemetal's madeira_vti_* functions,
// tools/patch-winemetal-vt-interp.py), as plain values: the game's line, what the engine reports, the in-game menu's rows and the words of
// the device test in Settings. BCDVTInterpLive.swift reads and drives the engine; nothing here does, so the preview build and
// tests/host/bcd_vt_interp_checks.swift use this file as it is.

enum BCDVTInterp {
    /// The game's own line: "1" or "3" pictures between every two frames; no line is off.
    static let key = "vt-interpolation"
    /// What the app exports for the engine when the line is there (and iOS is 26 or later).
    static let variable = "MADEIRA_VT_INTERP"
    /// It works on the picture the live present path holds, so that switch has to be on for the game too.
    static let presentKey = "env.MADEIRA_PRESENT_FX"
    /// The app sets this for a session with Lossless Scaling frame generation (BCDLosslessLive.launch); one generator runs at a time.
    static let losslessVariable = "MADEIRA_LSFG_CTL"
    /// The same for a Vulkan game whose driver makes Lossless Scaling's frames itself (build 706; BCDLosslessLive.launch sets it only
    /// when its shaders were translated, so a session where they could not be still gets the pictures).
    static let losslessKosmicKrispVariable = "MADEIRA_LSFG_HOST_CTL"
    /// The game's Vulkan driver line; `kosmickrisp` makes the pictures in that driver (build 703).
    static let vulkanKey = "vulkan"
    static let kosmickrispValue = "kosmickrisp"

    static let title = "Apple 插帧（实验性）"
    static let choices = [("", "关闭"), ("1", "每两帧之间插入 1 帧"), ("3", "最多插入 3 帧")]
    static let note = "使用系统视频插帧，在游戏相邻两帧间生成 1 帧或 3 帧，无需游戏支持。需要 iOS 26 或更高版本。建议先在「设置 › 图形与显示 › 实验性功能」中测试支持的分辨率和耗时，再从较低分辨率开始尝试。启用后会打开此游戏的「实时超分与帧生成」，关闭 MetalFX 帧生成。帧率上限只限制原始帧，额外生成的帧会略微增加延迟。使用 KosmicKrisp 的 Vulkan 游戏由驱动直接插帧，无需开启实时超分。若已开启 Lossless Scaling 帧生成，则优先使用该功能，Apple 插帧会停用。"

    /// The line's value as a number of pictures: 1, 3, or 0 for anything else.
    static func frames(_ value: String?) -> Int {
        switch value?.trimmingCharacters(in: .whitespaces) {
        case "1": return 1
        case "3": return 3
        default: return 0
        }
    }

    /// What a session start does with the line. `ios26`: the system has the processor. `lossless`: Lossless Scaling runs in this
    /// session (one frame generator at a time). `presentFX`: the live present path is on for this game.
    enum Start: Equatable {
        case off
        case on(Int)
        case refused(String)

        var log: String? {
            switch self {
            case .off: return nil
            case .on(let n):
                return "[vt-interp] Apple frame interpolation on for this session: up to \(n) picture\(n == 1 ? "" : "s") between two frames (\(BCDVTInterp.variable)=\(n)); MetalFX frame generation off"
            case .refused(let why):
                return "[vt-interp] this game asks for Apple frame interpolation, but \(why): off for this session"
            }
        }
    }

    /// `kosmickrisp`: the game's own line says `vulkan = kosmickrisp` (build 703): KosmicKrisp's present makes the pictures itself
    /// (build/mesa-ios/playport-patches/0036), so it needs no live present path. `lossless`: Lossless Scaling's frames are made in this
    /// session (for such a game by the same driver since build 706, when its shaders could be translated): no pictures then.
    static func start(line: String?, ios26: Bool, lossless: Bool, presentFX: Bool, kosmickrisp: Bool = false) -> Start {
        let n = frames(line)
        guard n > 0 else { return .off }
        guard ios26 else { return .refused("需要 iOS 26 或更高版本") }
        guard !lossless else { return .refused("本次已启用 Lossless Scaling 帧生成") }
        guard presentFX || kosmickrisp else { return .refused("本游戏未启用实时超分与帧生成（\(presentKey) = 1）") }
        return .on(n)
    }

    /// What the engine reports (madeira_vti_status).
    struct Status: Equatable {
        enum State: Int32 { case off = 0, loading = 1, ready = 2, making = 3, impossible = 4 }
        var state: State = .off
        var width = 0, height = 0
        var gameFPS = 0.0, generatedFPS = 0.0
        /// VideoToolbox's time for one pair of frames, in milliseconds.
        var pairMs = 0.0
        /// Why no pictures can be made (state impossible), as the engine says it.
        var why = ""

        init(state: State = .off, width: Int = 0, height: Int = 0, gameFPS: Double = 0, generatedFPS: Double = 0, pairMs: Double = 0, why: String = "") {
            self.state = state; self.width = width; self.height = height
            self.gameFPS = gameFPS; self.generatedFPS = generatedFPS; self.pairMs = pairMs; self.why = why
        }

        init(raw: Int32, width: Int32, height: Int32, gameFPS: Double, generatedFPS: Double, pairMs: Double, why: String) {
            self.init(state: State(rawValue: raw) ?? .loading, width: Int(width), height: Int(height),
                      gameFPS: gameFPS.isFinite ? max(0, gameFPS) : 0, generatedFPS: generatedFPS.isFinite ? max(0, generatedFPS) : 0,
                      pairMs: pairMs.isFinite ? max(0, pairMs) : 0, why: why)
        }

        private var sizeWords: String? { width > 0 && height > 0 ? "\(width) × \(height)" : nil }

        var words: String {
            switch state {
            case .off:
                return "Off."
            case .loading:
                return "正在加载系统插帧模型" + (sizeWords.map { "（画面尺寸为 \($0)）" } ?? "") + "。加载期间游戏可照常运行。"
            case .ready:
                return "模型已就绪。游戏刚启动，或游戏帧率已超过屏幕刷新率的一半，暂时无需插帧。"
            case .making:
                var out = "每秒额外生成 \(Int(generatedFPS.rounded())) 帧，游戏原始帧率为 \(Int(gameFPS.rounded())) FPS"
                if let size = sizeWords { out += "，画面尺寸为 \(size)" }
                out += "."
                if pairMs > 0 { out += String(format: " 每对画面处理耗时 %.1f 毫秒。", pairMs) }
                return out
            case .impossible:
                return "无法插帧，" + (why.isEmpty ? "系统未提供原因" : why) + "."
            }
        }

        var tone: BCDSessionTone {
            switch state {
            case .impossible: return .warm
            case .making: return .good
            default: return .soft
            }
        }
    }

    /// The Display tab's section. `wanted`: the pictures the game's line asks for (0: none). `live`: this session was started with it
    /// (only then can it be switched now). `on`: the menu's switch in this session.
    static func section(wanted: Int, live: Bool, on: Bool, status: Status) -> BCDMenuSection {
        let selected = wanted == 0 || (live && !on) ? "" : String(wanted)
        var rows = [BCDMenuRow(id: "mm.vti",
                               title: "Apple 插帧",
                               detail: "使用系统视频插帧，在相邻两帧之间额外生成 1 帧或 3 帧。若启动游戏时已启用，可即时开关。修改插帧数量或首次开启，需下次启动游戏才会生效。",
                               kind: .choice([BCDChoice(id: "", title: "关闭"), BCDChoice(id: "1", title: "插入 1 帧"), BCDChoice(id: "3", title: "最多插入 3 帧")], selected: selected))]
        if live {
            rows.append(BCDMenuRow(id: "mm.vti.note", title: on ? status.words : "本次会话已关闭。", kind: .note(on ? status.tone : .soft)))
        } else if wanted > 0 {
            rows.append(BCDMenuRow(id: "mm.vti.note", title: "下次启动此游戏时生效。", symbol: "arrow.clockwise.circle", kind: .note(.warm)))
        }
        return BCDMenuSection(id: "mm.vti", title: "Apple 插帧", rows: rows)
    }

    /// The device test in Settings (madeira_vti_probe): no game needed.
    struct Probe: Equatable {
        var running = false
        /// The lines the test wrote, newest run; empty before the first.
        var text = ""

        static let title = "测试本机的 Apple 插帧性能"
        static let detail = "无需启动游戏，即可检测系统支持的画面尺寸、每对画面的处理耗时以及插帧结果是否正确。测试最长约需 1 分钟，需要 iOS 26 或更高版本。也可在日志中搜索「[vt-interp] probe」查看结果。"
        /// What the log's lines start with.
        static let logPrefix = "[vt-interp] probe: "
        static let needsIOS26 = "需要 iOS 26 或更高版本。"
        static let whileGameRuns = "游戏运行时无法测试，以免占用游戏所需的内存和 GPU 资源。"

        var value: String { running ? "测试中" : text.isEmpty ? "未测试" : "已完成" }
        var words: String { running ? "正在测试，最长约需 1 分钟。" : text.isEmpty ? Probe.detail : text }
    }
}
