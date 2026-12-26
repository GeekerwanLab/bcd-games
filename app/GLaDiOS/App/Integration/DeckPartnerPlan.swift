// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// The Wine bridge applies the game profile *after* the launcher resolves
/// Steam launch options. Carry the identity once and read the final DLL list
/// only when the bridge is ready to build its per-session links.
final class DeckLibraryRequest: @unchecked Sendable {
    static let current = DeckLibraryRequest()
    private let lock = NSLock()
    private var pending: (app: Int, ea: Bool)?

    func stage(app: Int?, ea: Bool) {
        lock.withLock { pending = app.map { ($0, ea) } }
    }

    func take(app: Int?, existing: String?) -> String? {
        let request = lock.withLock {
            defer { pending = nil }
            return pending
        }
        guard let request, app == request.app else { return nil }
        return DeckPartnerPlan.optionalLibraries(app: request.app, ea: request.ea, existing: existing)
    }
}

@_cdecl("ideck_finalize_game_libraries")
public func ideckFinalizeGameLibraries() -> Int32 {
    let game = getenv("MADEIRA_STEAM_HOST_APPID").flatMap { Int(String(cString: $0)) }
    let existing = getenv("MADEIRA_OPTIN_DLLS").map { String(cString: $0) }
    guard let libraries = DeckLibraryRequest.current.take(app: game, existing: existing) else { return 0 }
    return setenv("MADEIRA_OPTIN_DLLS", libraries, 1) == 0 ? 1 : 0
}

enum DeckPartnerPlan {
    /// Crysis 3 and Need for Speed Most Wanted (2012) share the installed
    /// EA Desktop browser. Match only a selected Steam-to-EA launch option.
    static func usesInstalledEABrowser(app: Int, ea: Bool) -> Bool {
        ea && (app == 1282690 || app == 1262560)
    }

    /// Only return a replacement if this session needs a change. Auto-tune
    /// may already have selected other libraries, e.g. dbgcore after a crash.
    static func optionalLibraries(app: Int, ea: Bool = false, existing: String? = nil) -> String? {
        var required: [String]
        if app == 4115450 {
            // PBZ imports tbs before its first window. Its Electra menu
            // needs the optional Media Foundation H.264 and AAC decoders.
            required = ["tbs", "msmpeg2vdec", "msauddecmft"]
        } else if ea && app > 0 {
            // EASteamLauncher imports RstrtMgr. Its service also requires msi.
            required = ["rstrtmgr", "msi"]
            if usesInstalledEABrowser(app: app, ea: ea) {
                // The installed EA service uses MSI's imports. Its browser imports DXVA2.
                required += ["mspatcha", "odbccp32", "sxs", "dxva2"]
            }
        } else {
            return nil
        }
        guard let existing else { return required.joined(separator: ",") }
        // WineProcessBridge accepts plain names, with or without .dll.
        // Preserve an explicit disable, an unknown format or a user override.
        let names = existing.lowercased().split { ",; ".contains($0) }
        guard !names.isEmpty, names.allSatisfy({ name in
            !["0", "no", "off", "none", "false"].contains(name)
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }) else { return nil }
        let extra = required.filter { part in
            !names.contains { $0 == part || $0 == part + ".dll" }
        }
        return extra.isEmpty ? nil : ([existing] + extra).joined(separator: ",")
    }

    /// Wine re-exports bcd.cfg and the game file after the Swift launch worker.
    /// Keep the merged list in the session copy so a later env line cannot
    /// silently replace it. User profiles and the global file stay untouched.
    static func sessionSettings(app: Int, ea: Bool, active: String, global: [String: String],
                                inherited: String?, launcher: [String] = [], tuned: Set<String> = [],
                                installing: Bool = false, eaRenderer: String? = nil) -> String? {
        let key = "env.MADEIRA_OPTIN_DLLS"
        let values = global.merging(MadeiraConfig.parse(active)) { $1 }
        var extra = [String]()
        if let list = optionalLibraries(app: app, ea: ea, existing: values[key] ?? inherited) {
            extra.append(key + " = " + list)
        }
        // Watch Dogs 2 can spend minutes recompiling the same page before
        // showing Ubisoft Connect. FEX checks hot blocks per instruction.
        if app == 447040, !ea, !installing, values["env.MADEIRA_SMC_HOT_PAGE"] == nil,
           values["env.FEX_SMCCHECKS"] == nil {
            extra.append("env.MADEIRA_SMC_HOT_PAGE = 64")
        }
        // Select the browser's address layout as a unit before allocating
        // JIT. First-run installers use only the optional DLLs above.
        if usesInstalledEABrowser(app: app, ea: ea), !installing, !launcher.isEmpty {
            // The generic chromium-top-window-reserve retry can be kept from
            // an earlier run. Its partial 64 GiB mapping collides with EA's
            // browser pools. Only supersede that exact, auto-generated pair.
            let retry: Set<String> = ["oversize-reserve", "oversize-reserve-min-mb"]
            let reserves = Set(values.keys.filter { $0.hasPrefix("oversize-reserve") })
            let replaceRetry = reserves == retry && retry.isSubset(of: tuned)
                && retry.isDisjoint(with: global.keys)
                && values["oversize-reserve"] == "1" && values["oversize-reserve-min-mb"] == "65000"
            var defaults = MadeiraConfig.parse(launcher.joined(separator: "\n"))
            // A launch may use EA's own render process for the Qt web channel.
            // Pair the allocator with the checked thread reaper in the session
            // copy only. Preserve explicit browser and helper settings.
            let browser = "env.MADEIRA_EA_CEF"
            let pools = "env.MADEIRA_EA_BROWSER_POOLS"
            let reaper = "env.MADEIRA_THREAD_REAP_CHECKED"
            if eaRenderer == "separate", defaults[browser] == "1",
               defaults["env.MADEIRA_SC_PA_POOLS"] == "2",
               defaults[pools] == nil, defaults[reaper] == nil,
               [browser, pools, reaper, browser + "_FLAGS", browser + "_CMDLINE",
                "env.MADEIRA_CHILD_ARGS", "env.MADEIRA_CEF_POOL_IMAGES"].allSatisfy({ values[$0] == nil }) {
                defaults[browser] = "0"
                defaults[pools] = "1"
                defaults[reaper] = "1"
            }
            if (reserves.isEmpty || replaceRetry), !defaults.isEmpty,
               defaults.allSatisfy({ values[$0.key] == nil || values[$0.key] == $0.value }) {
                if replaceRetry { extra.append("oversize-reserve = 0") }
                for (name, value) in defaults.sorted(by: { $0.key < $1.key }) where values[name] == nil {
                    extra.append(name + " = " + value)
                }
                for name in ["pool-split", "env.MADEIRA_X64_IMAGE_NOCOPY"] where values[name] == nil {
                    extra.append(name + " = 1")
                }
                // The 2012 Steam launch keeps several GB of the FEX arena
                // after EA's helpers exit. Reuse their mappings and trim the
                // unused return stacks only with the standard EA layout.
                if app == 1262560, defaults[browser] == "1", defaults["env.MADEIRA_SC_PA_POOLS"] == "2" {
                    if values["env.MADEIRA_FEX_ARENA"] == nil, values["env.MADEIRA_FEX_ARENA_REAP"] == nil {
                        extra.append("env.MADEIRA_FEX_ARENA_REAP = 1")
                    }
                    if values["env.MADEIRA_FEX_CALLRET_ELIDE"] == nil, values["env.MADEIRA_FEX_CALLRET_RESERVE_KB"] == nil {
                        extra.append("env.MADEIRA_FEX_CALLRET_RESERVE_KB = 64")
                    }
                    if values["env.MADEIRA_NFS13_WINDOW"] == nil {
                        extra.append("env.MADEIRA_NFS13_WINDOW = 1")
                    }
                }
                // Keep FEX code in the lower run when available. Otherwise
                // the EA helpers can exhaust the image pool before D3D loads.
                // The pool-low-no-region-c retry supplies only a margin. It
                // needs the low region that the previous session requested.
                let margin = "pool-low-margin"
                let retryLow = tuned.contains(margin) && global[margin] == nil && values[margin] == "112"
                let customPool = values.keys.contains { key in
                    if key == margin && retryLow { return false }
                    return key == "pool" || (key.hasPrefix("pool-") && key != "pool-split")
                        || key.hasPrefix("exe-window")
                }
                if !customPool, (values["pool-split"] ?? "1") == "1" {
                    extra += ["pool-low = 1", "pool-page-fit = 1"]
                }
            }
        }
        return extra.isEmpty ? nil : active + "\n" + extra.joined(separator: "\n") + "\n"
    }

    static func prepareSession(app: Int, ea: Bool, launcher: [String], tuned: Set<String>, installing: Bool) throws -> Bool {
        guard ea || app == 447040, let url = MadeiraConfig.gameURL else { return false }
        let path = getenv("MADEIRA_CFG_GAME").map { String(cString: $0) } ?? ""
        let active = path.isEmpty ? "" : try String(contentsOfFile: path, encoding: .utf8)
        guard let text = sessionSettings(app: app, ea: ea, active: active, global: MadeiraConfig.all(),
                                        inherited: getenv("MADEIRA_OPTIN_DLLS").map { String(cString: $0) },
                                        launcher: launcher, tuned: tuned, installing: installing,
                                        eaRenderer: getenv("IDECK_EA_RENDERER").map { String(cString: $0) })
        else { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return setenv("MADEIRA_CFG_GAME", url.path, 1) == 0
    }

    /// Only inspect Steam's public Windows handoff for this app. The URL itself
    /// stays with the Steam client. Never open it via UIKit or look for it on disk.
    static func usesEA(_ options: [SteamLaunchOption]?, app: Int, selected: UInt32? = nil) -> Bool {
        guard app > 0, let options else { return false }
        return options.contains { entry in
            // Preflight scans all entries. At launch, match Steam's original
            // key, allowing a single unindexed entry from an old cache.
            if let selected, entry.index != selected,
               !(selected == 0 && entry.index == nil && options.count == 1) { return false }
            guard entry.betaKey.isEmpty, ["", "0"].contains(entry.requiredDLC ?? ""),
                  entry.oslist.isEmpty || entry.oslist.lowercased().split(separator: ",").contains("windows"),
                  ["", "none", "default"].contains(entry.type.lowercased()) else { return false }
            let route = entry.executable.lowercased().split(separator: "?", maxSplits: 1,
                                                           omittingEmptySubsequences: false).first
            return route == "steam2ea://launchgame/\(app)" || route == "link2ea://launchgame/\(app)"
        }
    }

    /// A read-only first-run check. Calling prepare() here would consume reset
    /// requests, write the batch and flip the game's "run next time" choice.
    static func needsWeb(_ game: DockGame, drive: URL, prefix: URL, skip: Set<String>) -> Bool {
        let ledger = DockInstallLedger.load(prefix: prefix)
        let request = ledger.request(game.id)
        guard request != .record else { return false }
        let reset = request == .reset || request == .resetSignOut
        guard reset || !DockInstallers.flag("MADEIRA_DOCK_INSTALL_CHOICE") || ledger.runsNext(game.id) else {
            return false
        }
        let installers = DockInstallers.found(game, drive: drive).processes.filter {
            DockInstallScripts.isEAAppInstaller($0.executable)
                && !skip.contains(DockInstallScripts.label($0.run).lowercased())
                && DockInstallers.isFile($0.executable, drive: drive)
        }
        guard !installers.isEmpty else { return false }
        if reset { return true }
        let records = DeckInstallRecords(installers, prefix: prefix)
        return installers.contains { !records.marked($0.run) }
    }
}

/// One snapshot per planning step. A reset or an installer may change the
/// registry between the preflight, the actual plan and the next launch.
struct DeckInstallRecords {
    private var recorded = [SteamInstallRun: UInt32]()

    init(_ processes: [SteamInstallProcess], prefix: URL) {
        let runs = Set(processes.map(\.run))
        for (hive, group) in Dictionary(grouping: runs, by: \.hive) {
            let url = prefix.appendingPathComponent(hive == .machine ? "system.reg" : "user.reg")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let keys = Set(group.flatMap(SteamInstallScripts.keys))
            let selected = Self.sections(text, keys: keys)
            for run in group {
                recorded[run] = DockInstallScripts.recorded(run, in: selected)
            }
        }
    }

    func value(_ run: SteamInstallRun) -> UInt32? { recorded[run] }
    func marked(_ run: SteamInstallRun) -> Bool { (recorded[run] ?? 0) >= run.value }

    /// Scan the hive once. Keep all matching sections in their original order
    /// so Wine's two registry views, duplicates and escaping still go through
    /// the same parser. Unusual keys with embedded delimiters use the full text.
    private static func sections(_ source: String, keys: Set<String>) -> String {
        guard !keys.contains(where: { $0.utf8.contains(93) }) else { return source }
        let wanted = Set(keys.map { ("[" + SteamInstallScripts.escape($0) + "]").lowercased() })
        var text = source
        var selected = [UInt8]()
        text.withUTF8 { bytes in
            var keep = false
            var start = 0
            while start < bytes.endIndex {
                let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
                if bytes[start] == 91 { // [
                    keep = false
                    if let close = bytes[start..<end].firstIndex(of: 93) { // ]
                        let header = String(decoding: bytes[start...close], as: UTF8.self)
                        keep = wanted.contains(header.lowercased())
                    }
                }
                if keep { selected.append(contentsOf: bytes[start..<end]); selected.append(10) }
                start = end + 1
            }
        }
        return String(decoding: selected, as: UTF8.self)
    }
}
#endif
