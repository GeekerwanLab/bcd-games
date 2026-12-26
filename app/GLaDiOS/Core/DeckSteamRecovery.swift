// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The chunk downloader has already tried multiple hosts. Only retry a
/// resumable transfer on a transient network loss. A new install pass
/// obtains a fresh content server list and reuses verified chunks.
struct DeckSteamRecovery {
    struct RefreshServers: Error {}
    private var lastCheckpoint: UInt64 = 0
    private var failures = 0
    private var total = 0
    private var refreshes = 0

    var canRefresh: Bool { refreshes < 3 && total < 24 }

    mutating func delay(for error: Error, received: UInt64) -> UInt64? {
        // Re-entering install reports a new zeroed snapshot before the
        // directory request. A second offline error at this point is still
        // the same resumable transfer. Never reset the failure limit here.
        guard received > 0 || lastCheckpoint > 0, total < 24 else { return nil }
        if error is RefreshServers {
            guard canRefresh else { return nil }
            if lastCheckpoint == 0 { lastCheckpoint = received }
            refreshes += 1
            total += 1
            return 2
        }
        guard Self.transient(error) else { return nil }
        if lastCheckpoint == 0 || (received > lastCheckpoint && received - lastCheckpoint >= 64 << 20) {
            lastCheckpoint = received
            failures = 0
        }
        let waits: [UInt64] = [2, 5, 12]
        guard failures < waits.count else { return nil }
        defer { failures += 1; total += 1 }
        return waits[failures]
    }

    static func transient(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        switch url.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed: return true
        default: return false
        }
    }
}

/// One Steam CDN selection, measured over the downloader's existing 30 s
/// reporting windows. Each new selection has to prove its own baseline.
struct DeckSteamPace {
    /// A directory timeout yields just Steam's independent backup. There
    /// may be no high-water mark for that pass, even on a fast connection.
    var backupOnly = false
    private var peak = 0.0
    private var slowWindows = 0
    private var transientFailures = 0
    private var otherFailure = false
    var needsRefresh: Bool { slowWindows >= 2 && !otherFailure }

    mutating func failed(transient: Bool) {
        if transient { transientFailures += 1 } else { otherFailure = true }
    }

    mutating func sample(bytes: Int, completed: Int, seconds: Double) {
        defer { transientFailures = 0; otherFailure = false }
        guard seconds.isFinite, (30...90).contains(seconds), bytes > 0, completed > 0 else {
            slowWindows = 0
            return
        }
        let rate = Double(bytes) / seconds
        peak = max(peak, rate)
        // A slow connection by itself is not a reason to interrupt a
        // download. Avoid restarting on short dips, disk stalls or bad data.
        let stalled = backupOnly && rate < 512 * 1024 && transientFailures >= 3 && transientFailures >= completed
        let degraded = peak >= 6 * 1_048_576 && rate < min(peak / 5, 3 * 1_048_576) &&
            transientFailures >= 4 && Double(transientFailures) >= Double(completed) / 5
        guard !otherFailure, stalled || degraded else {
            slowWindows = 0
            return
        }
        slowWindows += 1
    }
}
