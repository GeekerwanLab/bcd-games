// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import Metal
import MetalFX

/// No probing on the present path. Resolve the device once, when settings
/// are viewed or when a deployment check was explicitly requested.
@MainActor enum DeckFrameLive {
    static let supported: Bool = {
        guard #available(iOS 26.0, *), let device = MTLCreateSystemDefaultDevice() else { return false }
        return MTLFXFrameInterpolatorDescriptor.supportsDevice(device)
    }()

    private static func picker(_ entry: LibraryEntry, lossless: Bool = true) -> DeckFramePicker {
        let api = entry.graphicsAPI?.lowercased() ?? ""
        let vulkanOnly = api.contains("vulkan") && !api.contains("d3d") && !api.contains("direct3d")
        if #available(iOS 26.0, *) {
            return DeckFramePicker(metal: supported && !vulkanOnly, video: true, lossless: lossless)
        }
        return DeckFramePicker(metal: false, video: false, lossless: lossless)
    }

    static func setting(_ entry: LibraryEntry, _ profile: GameProfile) -> BCDGameSetting {
        let global = MadeiraConfig.all()
        let saved = DeckFrameMode.selected(profile.values, global: global)
        return picker(entry).setting(saved, inherited: DeckFrameMode.selected([:], global: global))
    }

    private static var session: DeckFrameMode.Session {
        if BCDLosslessLive.shared.live { return .lossless }
        if let variable = getenv(BCDVTInterp.variable) {
            return .video(BCDVTInterp.frames(String(cString: variable)))
        }
        return BCDFrameGenLive.live ? .metal : .locked
    }

    private static var running: DeckFrameMode {
        switch session {
        case .lossless:
            let current = BCDLosslessLive.shared.control
            return current.enabled ? .selected([DeckFrameMode.losslessKey: String(current.generated)]) : .off
        case .video(let n): return BCDVTInterpLive.on ? .selected([DeckFrameMode.videoKey: String(n)]) : .off
        case .metal, .locked: return madeira_fgl_get() != 0 ? .metal : .off
        }
    }

    static func section(_ entry: LibraryEntry?) -> BCDMenuSection? {
        guard let entry, entry.desktop != true else { return nil }
        let file = GameProfile(windowsPath: entry.windowsPath)
        let saved = DeckFrameMode.selected(file.values, global: MadeiraConfig.all())
        let active = running
        let ls = BCDLosslessLive.shared
        var controls: [BCDMenuRow] = []
        // Keep each backend's telemetry, GPU guard, measurement, flow and quality
        // rows. Replace only the competing mode selectors with a single row.
        switch session {
        case .lossless:
            BCDFrameGenLive.sectionBuilt()
            if let menu = BCDLosslessMenu.section(live: true, ready: ls.usable, wanted: saved.losslessFrames,
                                                  control: ls.control, status: ls.engineStatus()) {
                controls = Array(menu.rows.dropFirst())
            }
        case .video(let n):
            BCDFrameGenLive.sectionBuilt()
            controls = Array(BCDVTInterp.section(wanted: n, live: true, on: BCDVTInterpLive.on,
                                                 status: BCDVTInterpLive.status).rows.dropFirst())
        case .metal where active == .metal:
            BCDFrameGenLive.sectionBuilt()
            controls = Array(BCDFrameGenMenu.section(on: true, status: BCDFrameGenLive.status,
                             guardOn: BCDFrameGenLive.guardOn(file), measuring: BCDFrameGenLive.measuring).rows.dropFirst())
        case .locked where active == .metal:
            controls = [BCDMenuRow(id: "mm.fgen.note", title: "本次已启用 MetalFX 帧生成，帧率上限将被忽略。",
                                   kind: .note(.soft))]
        default: break
        }
        return picker(entry, lossless: ls.usable || ls.live)
            .section(saved: saved, running: active, session: session, controls: controls)
    }

    @discardableResult
    static func choose(_ raw: String, for entry: LibraryEntry, inSession: Bool) -> Bool {
        guard let mode = DeckFrameMode(rawValue: raw) else { return false }
        let options = picker(entry)
        guard mode != .metal || options.metal, mode.videoFrames == nil || options.video else { return false }
        let file = GameProfile(windowsPath: entry.windowsPath)
        do {
            guard let url = file.url else { throw DeckFXWriteError.unavailable }
            let text = try DeckFXFile.load(url)
            let updated = mode.updating(text, global: MadeiraConfig.all())
            if text != updated { try Data(updated.utf8).write(to: url, options: .atomic) }
        } catch {
            LibraryModel.shared.error = "无法保存帧生成设置，请检查可用存储空间。"
            return false
        }
        guard inSession, session.accepts(mode) else { return true }
        switch session {
        case .lossless:
            let ls = BCDLosslessLive.shared
            var next = ls.control
            next.enabled = mode.losslessFrames != nil
            if let n = mode.losslessFrames { next.generated = n }
            ls.apply(next)
        case .video: BCDVTInterpLive.switched(on: mode != .off)
        case .metal: BCDFrameGenLive.switched(on: mode == .metal)
        case .locked: break
        }
        return true
    }
}
#endif
