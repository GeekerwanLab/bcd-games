// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Modified 2026-12-27 for GLaDiOS: share launch check limitations with Help.

import Foundation

// The launch readiness check (round 604, D6): before a player presses Play, the game page can say "this game wants X, which this device does
// not have yet", in one line, with where to get it. A game that stops at start with c0000135 ("a DLL was not found") says nothing that a
// player understands; the log of 1,426 sessions shows the usual few: MFC 2015-2022 (mfc140u.dll, mfc140.dll: five games), PhysX
// (physxloader.dll), OpenAL (openal32.dll), and a .NET program with no Wine Mono. The check reads what the game's own program files import
// (BCDGraphicsScan.inspect: the import tables, a few kilobytes of each) and compares it with what this device has. It changes nothing and
// blocks nothing: it is a note on the page. Plain values: tests/host/check-bcd-readiness.py compiles this file alone with BCDGraphicsScan.swift.

/// What one program file of the game imports.
struct BCDReadinessModule: Equatable {
    var file: String
    var is64: Bool
    var imports: Set<String>
}

/// What this device has for a game to find, as the live side reads it.
struct BCDReadinessProvided: Equatable {
    /// Microsoft's Visual C++ 2015-2022 x64 copy (Settings › Visual C++ runtime, or bundled): it carries mfc140.dll and mfc140u.dll.
    var vcRuntimeX64 = false
    /// Round 625 (the owner's item 26): Microsoft's 32-bit MFC (Settings › Visual C++ runtime › 32-bit MFC): mfc140.dll, mfc140u.dll,
    /// mfcm140.dll and mfcm140u.dll, which a 32-bit game gets with env.MADEIRA_MFC32 = 1.
    var vcRuntimeX86 = false
    /// Wine Mono (Settings › .NET Framework).
    var wineMono = false
    /// The Start menu's BCD Runtimes installers that have run (their markers in C:\ProgramData\BCD\Runtimes).
    var openAL = false
    var physX = false
    var xna = false
    var directX2010 = false
    /// Round 624 (agent N S12/S13): the install has the increased memory limit and extended VA (EntitlementStatus); true by default, so a caller
    /// that does not know adds no finding.
    var increasedMemory = true
    var extendedVA = true
    /// The device's task address map in GB (jit_task_map_range: 17, 63, 454, 512 ...); nil when unknown.
    var mapGB: Int? = nil
}

struct BCDReadinessFinding: Equatable, Identifiable {
    var id: String
    /// One sentence for the game's page.
    var text: String
    /// Whether BCD can supply it at all (false: nothing BCD offers fixes this).
    var fixable: Bool
}

enum BCDReadiness {
    /// Why a finished request cannot confirm that the game has everything it needs.
    enum Limitation: Equatable { case disabled, unavailable, partial }

    /// The most the page shows: the first one or two, most useful first.
    static let maxShown = 2

    /// The 32-bit DLLs Microsoft's DirectX June 2010 redistributable has and BCD's 32-bit farm does not (ajan49's list, round 603).
    static let missing32DirectX: Set<String> = [
        "xapofx1_0.dll", "d3dcsx_42.dll", "d3dcsx_43.dll", "d3dx10.dll",
        "xactengine2_1.dll", "xactengine2_2.dll", "xactengine2_3.dll", "xactengine2_5.dll", "xactengine2_6.dll", "xactengine2_8.dll", "xactengine2_10.dll",
    ]

    /// BCD has no 64-bit XACT at all (a 64-bit program importing any xactengine finds none), and lacks the same few others.
    static func missing64DirectX(_ name: String) -> Bool {
        name.hasPrefix("xactengine") || ["xapofx1_0.dll", "d3dcsx_42.dll", "d3dcsx_43.dll", "d3dx10.dll"].contains(name)
    }

    static func isMFC(_ name: String) -> Bool {
        name.hasPrefix("mfc140") || name.hasPrefix("mfcm140")
    }

    /// Round 625: what Microsoft's 32-bit package gives (VCRuntimePackage.x86).
    static let mfc32Names: Set<String> = ["mfc140.dll", "mfc140u.dll", "mfcm140.dll", "mfcm140u.dll"]

    /// The findings for a game: `modules` are the program files that were read, `files` every file name (lowercased) found in the game's
    /// folder tree (a DLL the game carries itself is found next to it, so it is not missing). `complete` is false when the scan stopped at
    /// its limit: a file the game carries may then simply not have been reached, so nothing is called missing from the game's own copy.
    static func evaluate(modules: [BCDReadinessModule], files: Set<String>, provided: BCDReadinessProvided,
                         complete: Bool = true, mainFile: String? = nil, mainPath: String? = nil, steamAppID: Int? = nil) -> [BCDReadinessFinding] {
        var out: [BCDReadinessFinding] = []
        func add(_ id: String, _ text: String, fixable: Bool = true) {
            if !out.contains(where: { $0.id == id }) { out.append(BCDReadinessFinding(id: id, text: text, fixable: fixable)) }
        }
        for m in modules {
            for name in m.imports.sorted() {
                // madeira-bcd (round 624, agent E1 S1, Aliens: Colonial Marines VMJ4WV): Valve's steam_api is part of the game's own copy, never
                // of Windows or BCD; a program that imports it from a folder tree without it ends with 0xC0000135 before its first window.
                if complete && (name == "steam_api.dll" || name == "steam_api64.dll") && !files.contains(name) {
                    add("steamapi", "\(m.file) 需要的 \(name) 不在游戏文件夹中。"
                        + "请补齐缺失文件或重新安装游戏后再试。", fixable: false)
                }
                // Round 668 (R1, merge N037; Red Dead Redemption 2 G4C8X3): NVIDIA's low-latency library is a file of the game's own copy,
                // beside RDR2.exe; without it the program ends with c0000135 before its first window.
                if complete && name == "nvlowlatencyvk.dll" && !files.contains(name) &&
                   !(steamAppID == 2358720 && m.is64 && m.file.lowercased() == "sl.common.dll") {
                    add("nvlowlatency", "\(m.file) 需要 \(name)，它是游戏自带的 NVIDIA 低延迟库。"
                        + "当前游戏文件夹中缺少此文件，请补齐或重新安装游戏后再试。",
                        fixable: false)
                }
                if isMFC(name) && !files.contains(name) {
                    if m.is64 {
                        // Microsoft's own copy has mfc140.dll and mfc140u.dll; the other MFC files (debug, language, mfcm) it does not.
                        if !provided.vcRuntimeX64 || !["mfc140.dll", "mfc140u.dll"].contains(name) {
                            add("mfc64", provided.vcRuntimeX64
                                ? "\(m.file) 需要 \(name)，但微软的 Visual C++ 运行库没有提供该组件，GLaDiOS 也无法补充。"
                                : "\(m.file) 需要 \(name)（微软 MFC）。请先在设置中下载 Visual C++ 运行库。",
                                fixable: !provided.vcRuntimeX64)
                        }
                    } else {
                        // Round 625 (the owner's item 26): the 32-bit package's four MFC DLLs, downloaded in Settings; the game takes them
                        // with env.MADEIRA_MFC32 = 1 (auto-tune adds it after the start that fails for want of them).
                        let carried = mfc32Names.contains(name)
                        if !provided.vcRuntimeX86 || !carried {
                            add("mfc32", carried
                                ? "\(m.file) 是 32 位程序，需要 \(name)（微软 MFC）。请前往「设置 › Visual C++」下载 32 位 MFC。"
                                : "\(m.file) 是 32 位程序，需要 \(name)。微软的 32 位 MFC 没有提供该组件，GLaDiOS 也无法补充。",
                                fixable: carried)
                        }
                    }
                }
                switch name {
                case "mscoree.dll" where !provided.wineMono:
                    add("mono", "\(m.file) 是 .NET 程序。请先在「设置 › .NET 环境」下载 Wine Mono。")
                case "openal32.dll" where !provided.openAL && !files.contains(name):
                    add("openal", "\(m.file) 需要 OpenAL。请在 Windows 开始菜单中打开「GLaDiOS Runtimes › OpenAL」进行安装。")
                // Night round 2026-11-11 (G10 S12, X-Men Origins: Wolverine EWCBZQ, feedback RPPFA5 and HZDEKS): a PhysX 2.x game ships PhysXLoader.dll
                // but the physics core (PhysXCore.dll) comes from NVIDIA's PhysX System Software; the loader finds it through the registry. A game
                // that ships the loader and no core stops on the empty result (a NULL fault in the 32-bit code) without the software, so the loader
                // alone no longer silences the note. A game that ships a core, or a scan that stopped at its limit (the core may not have been
                // reached), gets no note from the shipped loader; a game that does not ship the loader is judged as before.
                case "physxloader.dll" where !provided.physX
                    && (!files.contains(name) || (complete && !files.contains("physxcore.dll") && !files.contains("physxcore64.dll"))):
                    add("physx", "\(m.file) 需要 NVIDIA PhysX。请在 Windows 开始菜单中打开「GLaDiOS Runtimes › PhysX (legacy)」进行安装。")
                // Round 660 (M111; Requiem: Avenging Angel's GOG 3DFX.exe F40PAW): a program that imports a Glide runtime the game's folder does not carry
                // stops with c0000135 at once; the Steam copy ships a wrapper, the GOG copy's 3dfx program has none.
                case "glide2x.dll" where complete && !files.contains(name), "glide3x.dll" where complete && !files.contains(name):   // a where binds one pattern
                    add("glide", "\(m.file) 需要 Glide 运行库（\(name)），游戏文件夹中缺少此文件。"
                        + "请使用游戏的 Direct3D 或软件渲染版本，或在同一目录放入 Glide 兼容组件。", fixable: false)
                default:
                    break
                }
                if !provided.directX2010 && !files.contains(name) && (m.is64 ? missing64DirectX(name) : missing32DirectX.contains(name)) {
                    add("dx2010", "\(m.file) 需要旧版 DirectX 文件 \(name)。请在 Windows 开始菜单中打开「GLaDiOS Runtimes › DirectX June 2010」进行安装。")
                }
            }
        }
        // Round 624 (agent N S12/S12b): Unity asks for several 512 MB blocks of address space when it starts; an install without the limit has too
        // little of it (28 of 28 such logs failed on it, 0 of 202 with the limit), and so does a small map. Nothing is blocked: a note.
        if files.contains("unityplayer.dll") {
            if !provided.increasedMemory {
                add("unity-no-rights", "这款游戏使用 Unity 引擎。启动时需要多个 512 MB 的地址空间块。"
                    + "当前安装缺少提高内存上限的权限，可用空间不足，多数 Unity 游戏会在启动时退出。"
                    + "请沿用原账号和标识重新签名，在「安装自检」中确认已获提高内存上限的权限。", fixable: false)
            } else if let gb = provided.mapGB, gb < 40 {
                // Round 2026-11-17 (K2, N112): about 4 to 5 GB of that are free, the engine asks for 6 to 17 GB in 511 MB blocks. env.MADEIRA_UNITY_SMALL_VA
                // (build 669; turned on after such a stop) fits at most 16 blocks: 22 % of the archive's Unity games ask for so few.
                add("unity-small-map", "此游戏使用 Unity 引擎。即使已提高内存上限，这台设备也只为 GLaDiOS 提供 \(gb) GB 地址空间，"
                    + "其中约 4 至 5 GB 可用，多数 Unity 游戏无法启动。部分设备会在失败后尝试另一种分配方式，"
                    + "最多可容纳 16 个 511 MB 的地址空间块，多数 Unity 游戏需要更多。", fixable: false)
            } else if let gb = provided.mapGB, gb > 400, gb < 500, !provided.extendedVA {
                // Round 668 (K1, merge N051; Hollow Knight G3AFNB, Y5HR3K on 454 GB maps, iPhone SE 2020 / iPad 10th generation class): the map
                // ends at 454 GB and, without extended VA, has no free 511 MB block left for Unity's engine (the archive's two such Unity sessions,
                // 0 frames). The 454 GB maps that ran Unity were M-class iPads with extended VA; 63 GB and 512 GB maps are not flagged.
                add("unity-small-map", "此游戏使用 Unity 引擎。此设备有 \(gb) GB 地址空间，但未获得扩展虚拟寻址权限，"
                    + "GLaDiOS 可用的空间仅约 5 GB，多数 Unity 游戏无法启动。"
                    + "游戏退出后，GLaDiOS 会尝试最多容纳 16 个 511 MB 地址空间块的模式。多数 Unity 游戏需要更多。", fixable: false)
            }
        }
        // Round 624 (agent N S13): a 32-bit MAIN program needs a 4 GB block of address space of its own; an install without the limit and without
        // extended VA has none (57 of 57 such starts were refused, "[wow-window] refused"). Only the launched program: a 64-bit game with 32-bit
        // helpers is never flagged.
        if !provided.increasedMemory && !provided.extendedVA, let main = mainFile, let m = modules.first(where: { $0.file.lowercased() == main }), !m.is64 {
            add("wow-window", "\(m.file) 是 32 位游戏，需要连续的 4 GB 地址空间。当前安装无法提供这段空间。"
                + "请让签名工具为主程序申请提高内存上限，续签后在「安装自检」核对授权。", fixable: false)
        }
        // XNA is a set of .NET assemblies a game carries a reference to: the game's folder names them.
        if !provided.xna && files.contains("microsoft.xna.framework.dll") && !files.contains("xnafx40_redist.msi") {
            add("xna", "这款游戏使用 Microsoft XNA。请在 Windows 开始菜单中打开「GLaDiOS Runtimes › XNA Framework 4.0」进行安装。")
        }
        // Round 660 (M112): the program's path (relative to drive C) holds a character Windows' ANSI code page (1252) cannot hold: every ANSI-API
        // path of that folder reads "?" there, so a game that opens its files that way cannot find them (the player's retry was wasted).
        if let mainPath, let bad = firstNonANSI(mainPath) {
            add("ansi-path", "游戏文件或文件夹名称中的「\(bad)」不受旧版 Windows 文件接口支持，"
                + "可能导致游戏无法打开文件。请将名称改为只含英文字母和数字。", fixable: false)
        }
        // Blocking findings (nothing BCD offers fixes them) come last: the fixable ones tell the player what to do.
        return out.filter(\.fixable) + out.filter { !$0.fixable }
    }

    /// The note for the page: nil when nothing is missing.
    static func note(_ findings: [BCDReadinessFinding]) -> String? {
        guard !findings.isEmpty else { return nil }
        let shown = findings.prefix(maxShown).map(\.text)
        let more = findings.count - shown.count
        return shown.joined(separator: " ") + (more > 0 ? "（另有 \(more) 项，详见日志。）" : "")
    }

    /// The line the log gets when the check ran.
    static func logLine(game: String, modules: Int, findings: [BCDReadinessFinding]) -> String {
        "[readiness] \(game): \(modules) program file\(modules == 1 ? "" : "s") read; "
            + (findings.isEmpty ? "nothing missing" : findings.map { $0.id + (($0.fixable) ? "" : "(no fix)") }.joined(separator: ", "))
    }

    /// Round 660 (M112): the first character of `path` that Windows-1252 (the ANSI code page of an English Windows) cannot hold, or nil.
    static func firstNonANSI(_ path: String) -> Character? {
        path.first { String($0).data(using: .windowsCP1252, allowLossyConversion: false) == nil }
    }

    /// A program file name for the check's reading of a folder: .exe and .dll only.
    static func isProgram(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "exe" || ext == "dll"
    }

    /// Reads a game folder: every program file's imports (bounded) and every file name. Never follows a symbolic link, never writes, skips the
    /// redistributable folders. `limits` keeps a start from waiting: the page asks on a background queue and shows nothing until it is done.
    static func scan(_ root: URL, maxFiles: Int = 4000, maxModules: Int = 400, seconds: Double = 3.0,
                     now: () -> Date = Date.init) -> (modules: [BCDReadinessModule], files: Set<String>, complete: Bool) {
        let started = now()
        var modules: [BCDReadinessModule] = []
        var files = Set<String>()
        var seen = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            return ([], [], false)
        }
        while let item = walker.nextObject() as? URL {
            seen += 1
            if seen > maxFiles || (seen % 128 == 0 && now().timeIntervalSince(started) > seconds) { return (modules, files, false) }
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { walker.skipDescendants(); continue }
            let name = item.lastPathComponent.lowercased()
            if values.isDirectory == true {
                if BCDGraphicsScan.skippedFolders.contains(name) { walker.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            files.insert(name)
            if isProgram(name), modules.count < maxModules, let info = BCDGraphicsScan.inspect(item) {
                modules.append(BCDReadinessModule(file: item.lastPathComponent, is64: info.is64, imports: info.imports))
            }
        }
        return (modules, files, modules.count < maxModules)
    }
}
