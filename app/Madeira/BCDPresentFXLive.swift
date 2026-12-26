// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import Foundation
import os

// present-fx's engine side in the app (winemetal's madeira_pfx_* functions, tools/patch-winemetal-present-fx.py): what a session's start
// exports for upscaling, and the in-game menu's live switch. Without env.MADEIRA_PRESENT_FX and without the "to the screen" choice
// `launch()` answers nil and the callers do what they always did. Engine-bound: the preview build leaves this file out.

@MainActor enum BCDPresentFXLive {
    /// This session's presenter enlarges the picture (env.MADEIRA_PRESENT_FX = 1 was exported when it started).
    nonisolated static var live: Bool {
        guard let v = getenv("MADEIRA_PRESENT_FX") else { return false }
        return String(cString: v) == "1"
    }

    /// The game's own line, or Settings' line for every game.
    nonisolated private static func setting(_ key: String) -> String? { MadeiraConfig.gameValue(key) ?? MadeiraConfig.get(key) }

    /// A launch whose profile is at hand, before the session's start: whether `launch()` will decide (BCDLaunch.applyExtras then leaves
    /// the old export alone).
    nonisolated static func decidesAtStart(_ profile: GameProfile?) -> Bool {
        let on = (profile?.get(BCDUpscale.presentFXKey) ?? MadeiraConfig.get(BCDUpscale.presentFXKey)) == "1"
        let value = (profile?.get(BCDUpscale.key) ?? MadeiraConfig.get(BCDUpscale.key))?.trimmingCharacters(in: .whitespaces)
        return on || value == BCDUpscale.fit
    }

    /// The session's start (ContentView, where DXMT's options are put together): with present-fx, or for "to the screen", this sets what
    /// the engine reads and returns DXMT's option of the old way (if any) and a line for the log. nil in every other case.
    nonisolated static func launch() -> (option: String?, log: String)? {
        let value = setting(BCDUpscale.key)
        let on = setting(BCDUpscale.presentFXKey) == "1"
        let screen = ResolutionChoices.screen.pixels
        let long = Int(max(screen.width, screen.height)), short = Int(min(screen.width, screen.height))
        let desktop = BCDUpscale.desktopSize(arguments: getenv(BCDUpscale.argumentsVariable).map { String(cString: $0) })
            ?? { let d = ResolutionChoices.defaultSize(); return (width: d.0, height: d.1) }()
        guard let route = BCDUpscale.route(value: value, presentFX: on, desktop: desktop, screenLong: long, screenShort: short) else { return nil }
        madeira_pfx_set_screen(Int32(long), Int32(short))   // "to the screen" needs it: the presenter, or the Direct3D 12 runtime (MadeiraCtl op 30)
        switch route {
        case .presenter(let choice):
            unsetenv("DXMT_METALFX_SPATIAL_SWAPCHAIN")
            setenv("MADEIRA_PFX_UPSCALE", choice, 1)
            return (nil, "present-fx: the presenter enlarges the picture (upscaling \(choice), screen \(long)x\(short)); it can be switched from the in-game menu")
        case .engine(let factor):
            unsetenv("MADEIRA_PFX_UPSCALE")
            setenv("DXMT_METALFX_SPATIAL_SWAPCHAIN", "1", 1)
            return ("d3d11.metalSpatialUpscaleFactor=\(factor)",
                    "MetalFX upscaling: to the screen is \(factor)x for a \(desktop.width)x\(desktop.height) desktop on a \(long)x\(short) screen (Direct3D 11; Direct3D 12 works it out per swap chain)")
        case .off:
            unsetenv("MADEIRA_PFX_UPSCALE")
            unsetenv("DXMT_METALFX_SPATIAL_SWAPCHAIN")
            return (nil, "MetalFX upscaling: to the screen needs no scaler for a \(desktop.width)x\(desktop.height) desktop on a \(long)x\(short) screen")
        }
    }

    static var status: BCDUpscale.Status {
        var gw: Int32 = 0, gh: Int32 = 0, sw: Int32 = 0, sh: Int32 = 0, kind: Int32 = 0
        let mode = madeira_pfx_status(&gw, &gh, &sw, &sh, &kind)
        return BCDUpscale.Status(mode: Int(max(0, mode)), gameWidth: Int(gw), gameHeight: Int(gh), shownWidth: Int(sw), shownHeight: Int(sh), kind: Int(kind))
    }

    /// The session ended: the presenter's upscaling reading goes with it (a later session of the same app run reads its own).
    static func sessionEnded() {
        madeira_pfx_session_reset()
    }

    /// The menu's choice: written to the game's file by the caller; here the presenter takes it at once.
    static func chosen(_ value: String) {
        guard live else { return }
        if value == BCDUpscale.fit {
            madeira_pfx_set_upscale(2, 0)
        } else if let f = BCDUpscale.factor(value) {
            madeira_pfx_set_upscale(1, Int32((f * 1000).rounded()))
        } else {
            madeira_pfx_set_upscale(0, 0)
        }
        LogStore.shared.log("[feel] MetalFX upscaling \(value.isEmpty ? "off" : value) now, while the game runs")
    }
}

/// These files contain sizes and a launch nonce only. A process that never
/// submits a successful command buffer must not inherit the previous result.
enum BCDLocalFXReceipt {
    struct Pass: Equatable {
        let w, h, destW, destH: Int
        // Games often composite a 16:9 render viewport into a taller swapchain.
        // We know both receipts completed in this launch, but never claim that
        // unrelated texture pairs belong to one frame.
        func fitsViewport(in surface: Pass) -> Bool {
            guard destW <= surface.w, destH <= surface.h,
                  (destW == surface.w) != (destH == surface.h),
                  (surface.w - destW) + (surface.h - destH) >= 8,
                  destW >= surface.w/2, destH >= surface.h/2,
                  destW >= w, destH >= h else { return false }
            let expected = Double(h) * Double(destW) / Double(destH)
            return abs(Double(w) - expected) <= max(4, expected*0.012)
        }
        var value: String { "\(w)×\(h) → \(destW)×\(destH)" }
    }
    struct Summary {
        var status: String
        var temporal: Pass?
        var spatial: Pass?
        var note: String
        var hud:(String,String,String)? {
            func inSize(_ value:Pass) -> String { "\(value.w)×\(value.h)" }
            func outSize(_ value:Pass) -> String { "\(value.destW)×\(value.destH)" }
            if let t=temporal,let s=spatial,outSize(t)==inSize(s) {
                return (inSize(t),outSize(s),"时域 \(outSize(t)) › 空域 \(outSize(s))")
            }
            if let t=temporal,let s=spatial,t.fitsViewport(in:s) {
                return (inSize(t),outSize(s),"时域 \(outSize(t)) · 空域 \(inSize(s))›\(outSize(s))")
            }
            if let s=spatial {return (inSize(s),outSize(s),"空域 \(outSize(s))")}
            if let t=temporal {return (inSize(t),outSize(t),"时域 \(outSize(t))")}
            return nil
        }
    }
    static func base(_ id:String) -> URL? {
        guard id.count==16, id.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else {return nil}
        return FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("BCD-MetalFX-"+id)
    }
    static func mark(_ id:String, _ route:String, _ plan:String) {
        guard let url=base(id) else{return}
        let nonce=String(format:"%016llx",UInt64.random(in:1...UInt64.max))
        do {
            try "\(nonce) \(route) \(plan)".write(to:url.appendingPathExtension("request"),atomically:true,encoding:.utf8)
            setenv("BCD_FX_RECEIPT",id,1)
            setenv("BCD_FX_LAUNCH",nonce,1)
        } catch {
            try? FileManager.default.removeItem(at:url.appendingPathExtension("request"))
        }
    }
    static func read(_ id:String, matching token:String?=nil) -> Summary? {
        guard let file=base(id) else{return nil}
        func text(_ url:URL) -> String? {
            guard let n=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, n<=128 else{return nil}
            return try? String(contentsOf:url,encoding:.utf8)
        }
        guard let request=text(file.appendingPathExtension("request")) else{return nil}
        if let token,!request.hasPrefix(token+" "){return nil}
        let parent=file.deletingLastPathComponent()
        func receipt(_ i:Int) -> String? {
            text(parent.appendingPathComponent(file.lastPathComponent+"-\(i).txt"))
        }
        return parse(request,receipt(0),receipt(1))
    }
    static func parse(_ request:String,_ t:String?,_ s:String?)->Summary? {
        let req=request.split(separator:" ")
        guard req.count==3, req[0].count==16, UInt64(req[0],radix:16) != nil, ["ngx","xess","dual","native"].contains(String(req[1])) else{return nil}
        let size=req[2].split(separator:",").map {Int($0) ?? 0}
        guard size.count==6, size.allSatisfy({(1...8192).contains($0)}) else{return nil}
        var failed=false
        func pass(_ raw:String?)->Pass? {
            guard let row=raw?.split(separator:" "), row.count==6, row[0]==req[0] else{return nil}
            let a=row.dropFirst(2).map {Int($0) ?? 0}
            guard a.allSatisfy({(1...16384).contains($0)}) else{return nil}
            guard row[1]=="1" else {failed=true;return nil}
            return Pass(w:a[0],h:a[1],destW:a[2],destH:a[3])
        }
        let input=pass(t), output=pass(s)
        let expectsSpatial=size[2] != size[4] || size[3] != size[5]
        let native=req[1]=="native"
        let temporal=input == Pass(w:size[0],h:size[1],destW:size[2],destH:size[3])
        let spatial=output == Pass(w:size[2],h:size[3],destW:size[4],destH:size[5])
        let status:String, note:String
        if failed {
            status="GPU 执行失败"; note="有一段未完成。可切回游戏自带超分，或关闭分级超分。"
        } else if native {
            status=output == nil ? (expectsSpatial ? "未检测到空域" : "由游戏处理") : (spatial ? "空域已生效" : "空域尺寸有变化")
            note="游戏自行处理第一段。实际渲染比例请在游戏内确认。"
        } else if input == nil {
            status=output == nil ? "未收到超分帧" : "仅检测到空域"
            note="请在游戏内选择对应的超分选项。只有收到时域 GPU 回执，才能确认 MetalFX 时域重建生效。"
        } else if let scene=input,let surface=output,spatial,scene.fitsViewport(in:surface) {
            let relative = Double(scene.w)*Double(size[2]) / (Double(scene.destW)*Double(size[0]))
            status=abs(relative-1) <= 0.013 ? "两段均已生效" : "实际尺寸有变化"
            note="检测到不同尺寸。时域输出为 \(scene.destW)×\(scene.destH)，空域输入为 \(surface.w)×\(surface.h)。游戏可能在中间合成了界面或黑边。"
        } else if output == nil && expectsSpatial {
            status="仅检测到时域";note="交换链未完成第二段。检查游戏内的显示分辨率。"
        } else {
            let exact=temporal && (expectsSpatial ? spatial : output==nil)
            // The engine may quantise its percentage and round to an even/tile
            // boundary. Never accept a mismatched intermediate or final size.
            let aligned = input.map { pass in
                pass.destW == size[2] && pass.destH == size[3] &&
                abs(pass.w-size[0]) <= min(8, max(2, size[0]/100)) &&
                abs(pass.h-size[1]) <= min(8, max(2, size[1]/100)) &&
                (expectsSpatial ? spatial : output==nil)
            } ?? false
            if exact || aligned {
                status=expectsSpatial ? "两段均已生效" : "时域已生效"
                note=exact ? "来自上次运行中 GPU 已完成的帧。" :
                    "游戏调整了输入尺寸。目标为 \(size[0])×\(size[1])，实际为 \(input?.w ?? 0)×\(input?.h ?? 0)。中间与最终尺寸符合设置。"
            } else {
                status="实际尺寸有变化"
                note="请核对游戏的渲染比例和显示分辨率。下方是分别观察到的实际尺寸。"
            }
        }
        return Summary(status:status,temporal:input,spatial:output,note:note)
    }
}

import Metal
import MetalFX

@MainActor enum BCDLocalFXLive {
    typealias FX = BCDLocalFX
    static var pixels: FX.Size {
        let p = ResolutionChoices.screen.pixels
        return FX.Size(Int(p.width),Int(p.height))
    }
    static let capability: (temporal: Bool, spatial: Bool) = {
        guard let d = MTLCreateSystemDefaultDevice() else {return (false,false)}
        return (MTLFXTemporalScalerDescriptor.supportsDevice(d), MTLFXSpatialScalerDescriptor.supportsDevice(d))
    }()
    static func clean(_ key: String, _ value: String) -> String? {
        let raw = FX.clean(value)
        if raw.isEmpty { return key == FX.key ? "off" : "" }
        if key == FX.key {return (FX.presets.contains(where: {$0.0 == raw}) || ["custom","auto","off"].contains(raw)) ? raw : nil}
        if key == FX.source {return ["ngx","xess","native"].contains(raw) ? raw : nil}
        guard raw.utf8.count <= 24, raw.unicodeScalars.allSatisfy({ "0123456789xX×.,，".unicodeScalars.contains($0) }) else {return nil}
        return raw.replacingOccurrences(of:"×",with:"x").replacingOccurrences(of:",",with:".").replacingOccurrences(of:"，",with:".")
    }
    static func controls(_ entry: LibraryEntry, _ file: GameProfile) -> [BCDGameSetting] {
        guard entry.desktop != true && entry.bits == 64 else { return [] }
        let stored = file.values
        let component = automaticComponent(entry,values:stored,option:nil)
        let values = DeckAutomaticFX.effective(stored,component:component)
        let mode = values[FX.key] == "off" ? "" : (values[FX.key] ?? "")
        let path = values[FX.source] ?? "ngx"
        let plan = FX.plan(values, resolution:entry.resolution, screen:pixels)
        let screen = pixels
        let inferred = component.map { [BCDGameChoice(value:"auto",label:$0.dual ? "自动 · DLSS 优先，XeSS 备用" : $0 == .standby ? "自动 · XeSS 待命" : $0.source == "xess" ? "自动 · XeSS → MetalFX" : "自动 · DLSS → MetalFX")] } ?? []
        let list: [BCDGameChoice] = [BCDGameChoice(value:"",label:"关闭")] + inferred + FX.presets.map { p in
            var label = p.1
            if case .success(let test?) = FX.plan([FX.key:p.0],resolution:entry.resolution,screen:screen) {
                label += " · \(test.render)"
            }
            return BCDGameChoice(value:p.0,label:label)
        } + [BCDGameChoice(value:"custom",label:"自定义")]
        var rows = [BCDGameSetting(id:FX.key,title:"MetalFX 分级超分",kind:.choice(list),value:mode,defaultValue:"",
                                  note:"64 位 DX12 游戏专用。先做时域重建，再按屏幕比例做空域放大。关闭后恢复原分辨率和超分选项，重开游戏后生效。")]
        var completed = [BCDGameSetting]()
        let id = String(format:"%016llx",CoverStore.stableHash(entry.windowsPath.lowercased()))
        if let last = BCDLocalFXReceipt.read(id) {
            completed.append(BCDGameSetting(id:"bcd-fx-actual",title:"上次实测",kind:.info,value:last.status,note:last.note))
            if let pass = last.temporal {
                completed.append(BCDGameSetting(id:"bcd-fx-actual-temporal",title:"上次时域",kind:.info,value:pass.value))
            }
            if let pass = last.spatial {
                completed.append(BCDGameSetting(id:"bcd-fx-actual-spatial",title:"上次空域",kind:.info,value:pass.value))
            }
        }
        if mode.isEmpty {return rows + completed}
        let own = path == "native"
        if mode != "auto" { rows.append(BCDGameSetting(id:FX.source,title:"时域输入", kind:.choice([
            BCDGameChoice(value:"ngx",label:"DLSS 接口 → MetalFX")] + (permitsXeSS(entry) ? [BCDGameChoice(value:"xess",label:"XeSS 接口 → MetalFX")] : []) + [
            BCDGameChoice(value:"native",label:"游戏自带时域超分")
        ]),value:path,defaultValue:"ngx",note:path == "xess" ? "在游戏内选择 XeSS 超分。GLaDiOS 将颜色、深度和运动矢量交给 MetalFX 时域重建。请关闭帧生成。" : own ?
        "在游戏内选择它支持的时域超分。启动器设置中间分辨率和最终空域放大，渲染比例由游戏决定。" :
        "仅本次启动向游戏报告 NVIDIA RTX 4090，显存按实际额度。进入游戏选择 DLSS 超分辨率，关闭帧生成。只有游戏实际提交深度和运动矢量后才会启用 MetalFX 时域重建。若游戏不支持 DLSS，可改用游戏自带时域超分。")) }
        if mode == "custom" {
            rows += [
                BCDGameSetting(id:FX.input,title:"渲染分辨率",kind:.text(prompt:"宽×高"),value:values[FX.input] ?? "",
                    note:"输入偶数宽高，例如 960×626。留空会根据两段倍率计算。",blank:"自动"),
                BCDGameSetting(id:FX.temporal,title:"时域倍率",kind:.text(prompt:"1.00 – 2.00"),value:values[FX.temporal] ?? "",
                    note:"第一段。输入 1 到 2 之间的倍率，例如 1.5。留空可由另两项计算。",blank:"自动"),
                BCDGameSetting(id:FX.spatial,title:"空域倍率",kind:.text(prompt:"1.00 – 2.00"),value:values[FX.spatial] ?? "",
                    note:"第二段。1 表示直接输出时域结果。留空会根据屏幕与中间分辨率计算。",blank:"自动")
            ]
        }
        switch plan {
        case .success(let p?):
            let supported = (capability.temporal || own) && (capability.spatial || p.middle == p.output)
            let state = supported ? (mode == "auto" && component?.dual == true ? "优先选择 DLSS。若无此选项，请在游戏内选择 XeSS。" : p.gameNote(path:path,wukong:entry.steamAppID == 2358720)) : "设备不支持，沿用原配置。"
            if supported {
                rows.append(BCDGameSetting(id:"bcd-fx-game-scale",title:"游戏内建议比例",kind:.info,value:p.gameScale,note:state))
            }
            rows.append(BCDGameSetting(id:"bcd-fx-summary", title:"预计输出",kind:.info,value:p.labels,
                note:"\(p.factors) · \(state)"))
            rows.append(BCDGameSetting(id:"bcd-fx-factors", title:"两段倍率",kind:.info,value:p.factors,note:"维持原画幅。游戏合成的界面和字幕也会随最后一段放大。若文字模糊，可降低空域倍率。"))
        case .failure(let issue):
            rows.append(BCDGameSetting(id:"bcd-fx-error",title:"未应用超分",kind:.info,value:"检查输入",note:issue.message))
        case .success(nil): break
        }
        return rows + completed
    }
    /// Work on a copy passed to the session only. Never change the stored
    /// resolution, launch arguments, NVIDIA setting or the user's .ini files.
    static func session(_ original: LibraryEntry, option: SteamLaunchOption? = nil) -> LibraryEntry {
        guard original.desktop != true, original.bits == 64 || original.bits == 0 else {return original}
        let file = GameProfile(windowsPath:original.windowsPath)
        guard let url = file.url, let text = try? DeckFXFile.load(url) else {return original}
        let saved = GameProfile.parse(text)
        let component = automaticComponent(original,values:saved,option:option)
        let values = DeckAutomaticFX.effective(saved,component:component)
        guard let raw = values[FX.key], !raw.isEmpty, raw != "off",
              original.bits == 64 || raw == "auto" || (saved[FX.source] == nil && component != nil) ||
              (values[FX.source] == "xess" && component?.source == "xess") else {return original}
        guard case .success(let p?) = FX.plan(values,resolution:original.resolution,screen:pixels) else {return original}
        let path = values[FX.source] ?? "ngx"
        guard (capability.temporal || path == "native"), (capability.spatial || p.middle == p.output),
              path == "ngx" || path == "native" || (path == "xess" && permitsXeSS(original,option:option)) else {return original}
        let automatic = raw == "auto" || saved[FX.source] == nil
        let backend = automatic && path == "ngx" && component?.dual == true ? "dual" : path
        var entry = original
        entry.resolution = p.middle.dimensions
        entry.metalFXUpscale = nil
        if path == "ngx" {
            entry.reportNVIDIA = true
            let args = original.programArguments + " " + (option?.arguments ?? "")
            if DeckAutomaticFX.requestNGX(component,arguments:args,api:original.graphicsAPI) {
                entry.arguments += (entry.arguments.isEmpty ? "" : " ") + "-ngxenable"
                LogStore.shared.log("[fx-plan] Unreal DLSS plugin detected, requesting NGX at startup")
            }
        }
        // UE ignores the Windows desktop size when a user saved a smaller
        // window. For this title only, request this start's size via UE flags.
        if original.steamAppID == 2358720, !original.arguments.lowercased().contains("-resx"),
           !original.arguments.lowercased().contains("-resy") {
            entry.arguments += " -ResX=\(p.middle.w) -ResY=\(p.middle.h) -ForceRes"
        }
        let lines = ["bcd-fx-plan = \(p.encoded)", "bcd-fx-backend = \(backend)"]
        entry.config = ([original.config ?? ""] + lines).joined(separator:"\n")
        return entry
    }
    nonisolated static func apply(_ profile:LibraryEntry?) -> Bool {
        unsetenv("BCD_FX_RECEIPT")
        unsetenv("BCD_FX_LAUNCH")
        unsetenv("BCD_FX_PATH")
        guard let path = MadeiraConfig.gameValue("bcd-fx-backend"), ["ngx","xess","dual","native"].contains(path),
              let encoded = MadeiraConfig.gameValue("bcd-fx-plan"),
              encoded.split(separator:",").count == 6, encoded.utf8.count < 36 else {return false}
        if let profile {
            let id = String(format:"%016llx",CoverStore.stableHash(profile.windowsPath.lowercased()))
            BCDLocalFXReceipt.mark(id,path,encoded)
        }
        setenv("BCD_FX_PATH",path,1)
        unsetenv("DXMT_METALFX_SPATIAL_SWAPCHAIN")
        setenv("MADEIRA_PFX_UPSCALE","off",1)
        if path == "ngx" || path == "dual" { setenv("DXMT_ENABLE_NVEXT","1",1) }
        LogStore.shared.log("[fx-plan] backend=\(path) sizes=\(encoded) requested; waiting for the game's first frame")
        return true
    }
}



// BCD's NVAPI advertises an AD102 4090. Match that one virtual identity
// across DXGI, GDI and the registry. Do not override VRAM, feature levels,
// ray tracing capabilities or any on-disk game / driver's configuration.
enum BCDLocalFXAdapter {
    static let card = BCDGPUCard(id:"fx-ngx",title:"NVIDIA GeForce RTX 4090",
                          vendor:BCDGPUCards.nvidia,device:0x2684,name:"NVIDIA GeForce RTX 4090")
    static func options(_ original:[String]) -> [String]? {
        let kept = original.filter { !BCDGPUCards.isIdentityOption($0) }
        // This path is D3D12. No need to spend 100 of DXMT's 259
        // characters on a D3D9 identity that will never be queried.
        let ids = BCDGPUCards.dxmtOptions(card).filter { $0.hasPrefix("dxgi.") }
        let all = kept + ids
        guard all.joined(separator:";").utf16.count <= BCDGPUCards.dxmtConfigLimit else {return nil}
        return all
    }
    static func apply(_ options:inout [String]) {
        guard let path=getenv("BCD_FX_PATH"), ["ngx","dual"].contains(String(cString:path)) else {return}
        guard let adjusted = Self.options(options) else {
            LogStore.shared.log("[fx-adapter] DXMT options too long, retaining existing GPU")
            return
        }
        options = adjusted
        for (name,value) in BCDGPUCards.environment(card).set {setenv(name,value,1)}
        setenv("MADEIRA_NVAPI_DEVICE_ID",card.deviceHex,1)
        setenv("MADEIRA_KMT_ADAPTER","1",1)
        setenv("MADEIRA_DXGI_SRC","1",1)
        LogStore.shared.log("[fx-adapter] \(card.name) \(card.vendorHex):\(card.deviceHex) DXGI/GDI/NVAPI requested; VRAM unchanged")
    }
}
