// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// Display-only metadata. The launch path still matches the actual executable.
/// Keep filesystem work off the first library frame and out of gameplay.
@MainActor final class DeckSteamBadges {
    struct Query: Hashable, Sendable {
        let id: String
        let appID: Int
        let folder: String
        let profile: String
        let installed: Bool
    }
    struct Flags: Equatable, Sendable {
        let recommended: Bool
        let autoTuned: Bool
    }

    private var cache: [Query: Flags] = [:]
    private var active: [Query] = []
    private var worker: Task<Void, Never>?
    private var revision = 0
    private var again = false

    func cached(_ query: Query) -> Flags? { cache[query] }

    func pause() {
        revision &+= 1
        worker?.cancel()
        worker = nil
        active = []
        cache = [:]
        again = false
    }

    func refresh(_ queries: [Query], publish: @escaping @MainActor ([String: Flags]) -> Void) {
        guard !queries.isEmpty else { pause(); return }
        if worker != nil, active == queries {
            // Settings may have changed without an install change. Coalesce
            // refreshes without repeatedly cancelling the same library walk.
            again = true
            return
        }
        worker?.cancel()
        revision &+= 1
        let ticket = revision
        active = queries
        again = false
        worker = Task.detached(priority: .utility) { [weak self] in
            guard let result = Self.resolve(queries), !Task.isCancelled else { return }
            await self?.finish(result, ticket: ticket, publish: publish)
        }
    }

    private func finish(_ result: [Query: Flags], ticket: Int,
                        publish: @escaping @MainActor ([String: Flags]) -> Void) {
        guard revision == ticket else { return }
        worker = nil
        var changes: [String: Flags] = [:]
        for (query, flags) in result {
            let previous = cache[query] ?? Flags(recommended: false, autoTuned: false)
            if flags != previous { changes[query.id] = flags }
        }
        cache = result
        if again { refresh(active, publish: publish) }
        if !changes.isEmpty { publish(changes) }
    }

    private nonisolated static func resolve(_ queries: [Query]) -> [Query: Flags]? {
        guard !Task.isCancelled else { return nil }
        let list = GameRecommendations.active
        // GameProfile.directory creates the folder. Look it up once, even
        // for a large library with very few saved tuning results.
        let names = AutoTune.enabled ? GameProfile.directory.flatMap {
            try? FileManager.default.contentsOfDirectory(atPath: $0.path)
        }.map(Set.init) : nil
        var result: [Query: Flags] = [:]
        result.reserveCapacity(queries.count)
        for query in queries {
            guard !Task.isCancelled else { return nil }
            let recommended = list.match(windowsPath: query.folder, steamAppID: query.appID,
                                         fileExists: { query.installed && GameRecommendations.driveFileExists($0) },
                                         programsIn: query.installed ? GameRecommendations.drivePrograms : nil) != nil
            let available = names?.contains(GameProfile.stem(query.profile) + ".autotune.json") ?? true
            let tuned = available && AutoTune.enabled && AutoTune.isOn(query.profile)
                && AutoTune.state(query.profile).status == "found"
            result[query] = Flags(recommended: recommended, autoTuned: tuned)
        }
        return result
    }
}
#endif
