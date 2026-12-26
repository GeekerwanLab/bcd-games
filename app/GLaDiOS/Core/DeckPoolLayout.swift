// SPDX-License-Identifier: GPL-3.0-only
// GLaDiOS 2026-12-23. The main pool holds images and anonymous allocations.
// Keeping it above the game leaves a separate lower run for FEX code.
import Foundation

enum DeckPoolLayout {
    static let window = 708
    static let main = 280
    static let margin = 32
    static let prefix = 28
    static let suffix = main - prefix
    static let phantomID = 4115450
    static let phantomWindow = 480
    static let phantomMain = 448
    static let phantomLarge = 272
    static let phantomSmall = phantomMain - phantomLarge
    static let handoff = Notification.Name("iDeck.releaseLaunchSpace.v1")

    // Inject only into the temporary launch settings, never a profile file.
    private static func poolConfig(_ size: Int) -> String {
        """
        pool = \(size)
        pool-above-window = 1
        pool-low = 1
        pool-low-margin = \(margin)
        pool-page-fit = 1
        pool-split = 1
        pool-window-cut = 1
        """
    }
    static let baseConfig = "exe-window-mb = \(window)\n" + poolConfig(main)

    static func launchID(_ profile: Int?, dockGame: Int?, installing: Bool) -> Int? {
        if profile == phantomID && (installing || dockGame != profile) { return nil }
        return profile
    }

    // An equal-size split can keep the entire lower run available for FEX.
    // Restrict this tie-break to the measured layout. All ordinary A/B fit
    // checks still apply, including alignment and the minimum size for B.
    static func phantomLayout(steamID: Int?, imageBytes: UInt, requested: Int) -> Bool {
        steamID == phantomID && imageBytes == UInt(phantomWindow) << 20 && requested == phantomMain << 20
    }

    static func preferUpperPair(steamID: Int?, imageBytes: UInt, requested: Int,
                                single: UInt, below: Bool) -> Bool {
        phantomLayout(steamID: steamID, imageBytes: imageBytes, requested: requested)
            && below && single == UInt(requested)
    }

    // Do not consume a 240 MiB lead in full if a 280 MiB run follows the
    // stack. 176 + 272 keeps a larger contiguous block than 240 + 208,
    // at the same total cost. Leave a good lead or a single run alone.
    static func phantomTail(lead: Int, following: Int) -> Int? {
        guard lead < phantomMain, following < phantomMain else { return nil }
        if lead >= phantomLarge, following >= phantomSmall { return phantomSmall }
        if lead >= phantomSmall, following >= phantomLarge { return phantomLarge }
        return nil
    }

    // Inspect the allocator's live census after returning the lease. Only
    // the run that begins at the end of the PE may serve as the short lead.
    static func phantomLargeTail(above: UInt, ceiling: UInt,
                                 runs: [(base: UInt, size: UInt)]) -> Bool {
        guard above < ceiling, ceiling - above == UInt(1024 - phantomWindow) << 20 else { return false }
        var lead = 0, following = 0, end = above
        for run in runs where run.base >= above && run.base < ceiling {
            guard run.base >= end, run.size > 0, run.size <= ceiling - run.base else { return false }
            end = run.base + run.size
            let size = Int(run.size >> 20)
            if run.base == above { lead = size }
            else { following = max(following, size) }
        }
        return phantomTail(lead: lead, following: following) == phantomLarge
    }

    private static func keys(_ text: String) -> Set<String> {
        let space = CharacterSet.whitespaces.union(.init(charactersIn: "\u{FEFF}"))
        return Set(text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let separator = line.firstIndex(of: "=") else { return nil }
            return line[..<separator].trimmingCharacters(in: space)
        })
    }

    private static func controlsPool(_ key: String) -> Bool {
        // Retry changes the attempt count only. Auto-tune may add it after
        // a failed placement. It must not displace the main or FEX pools.
        if key == "pool-split-retry" { return false }
        return key == "pool" || key.hasPrefix("pool-") || key.hasPrefix("exe-window")
            || key == "env.BCD_WK_EARLY_MIB" || key == "env.MADEIRA_NO_EXE_WINDOW"
    }

    private static func fileKeys(_ url: URL?) -> Set<String>? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        do {
            // FileHandle returns nil at EOF for an empty profile. No keys are
            // specified in that case. Read errors still suppress defaults.
            let data = try file.read(upToCount: 65537) ?? Data()
            guard data.count <= 65536, let text = String(data: data, encoding: .utf8) else { return nil }
            return keys(text)
        } catch { return nil }
    }

    static func permitsDefaults(_ url: URL) -> Bool {
        fileKeys(url)?.contains(where: controlsPool) == false
    }

    static func settings(_ text: String?, steamID: Int?, active: URL?, global: URL?,
                         dockGame: Int? = nil) -> String? {
        if steamID == phantomID, dockGame == phantomID {
            guard let profile = fileKeys(active), let general = fileKeys(global) else { return text }
            let specified = keys(text ?? "").union(profile).union(general)
            // Stock auto-tune and per-game options may already set individual
            // switches. Do not append a second value, even for an empty key.
            // PBZ's voxelization shaders require the specialized vertex entry
            // to be linked as an object library with the geometry stage.
            // PBZ prepares tens of thousands of pipelines before the menu.
            // Keep reloadable stages on disk until the first draw or dispatch.
            // PBZ also leaves the Dock desktop open after Quit. The clean-exit
            // rule waits for both the game process table and the Steam host.
            let defaults = ["env.MADEIRA_KUSER_KEEP_REGS", "env.MADEIRA_ANON_STORE_FLUSH",
                            "env.MADEIRA_VCRT_ARM64_KEY", "env.MADEIRA_X64_IMAGE_NOCOPY",
                            "dxil-gs-object-library", "pso-lazy-libs", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"]
            var lines = defaults.filter { !specified.contains($0) }.map { $0 + " = 1" }
            // A zero GPU duration makes the startup benchmark increase its
            // workload until the GameThread can no longer finish within its budget.
            if !specified.contains("query-timestamps") { lines.append("query-timestamps = 2") }
            if !specified.contains(where: controlsPool) {
                lines.append(poolConfig(phantomMain))
                if !specified.contains("pool-split-retry") { lines.append("pool-split-retry = 1") }
                for key in ["env.MADEIRA_POOL_LOW_IMAGES", "env.MADEIRA_POOL_RECYCLE_IMAGES"]
                    where !specified.contains(key) { lines.append(key + " = 1") }
            }
            guard !lines.isEmpty else { return text }
            return (text.map { $0 + "\n" } ?? "") + lines.joined(separator: "\n")
        }
        guard steamID == 2358720, !keys(text ?? "").contains(where: controlsPool) else { return text }
        let reply = NSMutableDictionary(dictionary: ["query": true])
        NotificationCenter.default.post(name: handoff, object: reply)
        guard reply["default"] as? Bool == true,
              active.map(permitsDefaults) ?? true, global.map(permitsDefaults) ?? true else { return text }
        return (text.map { $0 + "\n" } ?? "") + baseConfig
    }

    // The constructor reserves the 128 MiB executable window and a 16 MiB
    // multiple beside it. 704 + 4 and 736 - 28 both reach the same boundary.
    static func upper(held: Int, extra: Int, top: Int, allowPair: Bool) -> Int? {
        guard held == window else { return nil }
        if top >= main { return main }
        guard allowPair, extra >= prefix, top >= suffix else { return nil }
        return suffix
    }

    /// Consider the narrow first run only after the matching lease was handed
    /// back. The consumer must use the fresh census, never the UI's estimate.
    /// The middle gap is never included in either allocation.
    static func pair(above: UInt, ceiling: UInt, runs: [(base: UInt, size: UInt)]) -> Bool {
        let m = UInt(1) << 20
        guard above < ceiling, ceiling - above >= UInt(main) * m else { return false }
        var head = false, tail = false, end = above
        for run in runs {
            guard (run.base > end || (end == above && run.base == above)), run.base < ceiling, run.size > 0,
                  run.size <= ceiling - run.base else { return false }
            end = run.base + run.size
            if run.size >= UInt(main) * m { return false } // prefer one full run
            if run.base == above {
                head = run.size >= UInt(prefix) * m
            } else if run.base > above + UInt(prefix) * m, run.size >= UInt(suffix) * m {
                tail = true
            }
        }
        return head && tail
    }

    /// The launcher ships in a separate framework. Posting is synchronous,
    /// in-process, and happens once before *any* title takes its pool.
    /// Only a successful release can opt the allocator into the split plan.
    static func handBack() -> (split: Bool, phantomLargeTail: Bool) {
        let receipt = NSMutableDictionary()
        NotificationCenter.default.post(name: handoff, object: receipt)
        return (receipt["split"] as? Bool == true, receipt["phantomLargeTail"] as? Bool == true)
    }
}
