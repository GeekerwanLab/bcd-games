import Foundation
import Observation

/// The store publishes a snapshot on a catalog change. A download has its own
/// progress lane and never needs to sort the library again during a file transfer.
@MainActor @Observable final class DeckItem: Identifiable {
    nonisolated let id: String
    private(set) var game: BCDGame
    init(_ game: BCDGame) {
        self.id = game.id
        self.game = game
    }
    func apply(_ next: BCDGame) {
        if next != game { game = next }
    }
}

extension BCDGame {
    var catalogAvailability: DeckRecord.Availability {
        switch state {
        case .ready: .ready
        case .queued, .downloading, .installing: .queued
        case .notInstalled: .cloud
        case .updateAvailable: .update
        case .broken: .damaged
        }
    }
    var deckSteamID: Int? { store == .steam ? DeckTransferIndex.steamID(id) : nil }
    var deckSource: String { isWindowsDesktop ? "Windows" : (store == .local ? "本地" : store.title) }
    func record(conflicts: Set<String>) -> DeckRecord {
        var aliases = searchAliases
        if let appID = deckSteamID.map(String.init), !aliases.contains(appID) { aliases.append(appID) }
        return DeckRecord(id: id, title: title, aliases: aliases, source: store.rawValue,
                          availability: catalogAvailability, played: lastPlayed, minutes: minutesPlayed,
                          added: added, bytes: size, is32Bit: thirtyTwoBit, hasMacVersion: hasMacVersion,
                          conflict: conflicts.contains(id))
    }
}

@MainActor @Observable final class DeckHub {
    @ObservationIgnored private var index = DeckCatalog()
    @ObservationIgnored private var byID: [String: DeckItem] = [:]
    @ObservationIgnored private var steamIndex = DeckTransferIndex()
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let key = "ideck.collections.v1"
    private(set) var collections: DeckCollections
    private(set) var paused = false
    private(set) var conflicts: Set<String> = []
    private(set) var catalogRevision: UInt64 = 0
    private(set) var total = 0
    private(set) var needsAttention = 0
    private(set) var installed = 0
    private(set) var sources: [BCDStoreFront] = []
    private(set) var carousel: [DeckItem] = []
    private(set) var recent: [DeckItem] = []
    private(set) var ready: [DeckItem] = []
    private(set) var favorites: [DeckItem] = []
    private(set) var results: [DeckItem] = []
    var query = DeckQuery() { didSet { if !paused && query != oldValue { filter() } } }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        collections = preferences.data(forKey: key).flatMap { try? JSONDecoder().decode(DeckCollections.self, from: $0) } ?? DeckCollections()
    }

    func item(_ id: String?) -> DeckItem? {
        guard let id else { return nil }
        return byID[id]
    }

    func indexOfSteam(_ id: Int) -> Int? { steamIndex[id] }

    func progress(_ game: BCDGame) {
        guard !paused else { return }
        byID[game.id]?.apply(game)
    }

    func session(_ running: Bool, games: [BCDGame], differences: [String]) {
        guard running != paused else { return }
        paused = running
        if running {
            // Nothing is rendering the catalog. Drop derived tables, card
            // references and cached query strings, keeping just navigation.
            index = DeckCatalog()
            steamIndex = DeckTransferIndex()
            byID = [:]
            carousel = []
            recent = []
            ready = []
            favorites = []
            results = []
            conflicts = []
        } else {
            load(games, differences: differences)
        }
    }

    func load(_ games: [BCDGame], differences: [String]) {
        guard !paused else { return }
        let pending = Set(differences)
        if conflicts != pending { conflicts = pending }
        var cards: [String: DeckItem] = [:]
        var rows: [DeckRecord] = []
        cards.reserveCapacity(games.count)
        rows.reserveCapacity(games.count)
        for game in games where !game.id.isEmpty && cards[game.id] == nil {
            let card = byID[game.id] ?? DeckItem(game)
            card.apply(game)
            cards[game.id] = card
            rows.append(game.record(conflicts: pending))
        }
        byID = cards
        steamIndex.rebuild(games) { $0.deckSteamID }
        guard index.update(rows) || total != rows.count || rows.isEmpty else { return }
        catalogRevision &+= 1
        total = rows.count
        installed = index.installed
        needsAttention = index.needsAttention
        sources = index.sources.compactMap(BCDStoreFront.init(rawValue:))
        recent = items(.init(scope: .recentlyPlayed), limit: 18)
        ready = items(.init(scope: .installed), limit: 18)
        var seen: Set<String> = []
        let candidates = (ready + recent + items(DeckQuery(), limit: 24))
        carousel = Array(candidates.filter { !$0.game.isWindowsDesktop && seen.insert($0.id).inserted }.prefix(16))
        if carousel.isEmpty { carousel = Array(ready.prefix(1)) }
        refreshFavorites()
        filter()
    }

    private func items(_ q: DeckQuery, limit: Int? = nil) -> [DeckItem] {
        index.results(q, pinned: collections.favorites, memberIDs: collections.members(q.collection),
                      limit: limit).compactMap { byID[$0] }
    }
    private func filter() { results = items(query) }
    private func refreshFavorites() { favorites = items(.init(scope: .pinned), limit: 18) }
    func changeCollections(_ change: (inout DeckCollections) -> Void) {
        var next = collections
        change(&next)
        guard next != collections, let saved = try? JSONEncoder().encode(next) else { return }
        collections = next
        preferences.set(saved, forKey: key)
        if let folder = query.collection, !next.folders.contains(where: { $0.id == folder }) {
            query.collection = nil
        }
        if !paused {
            refreshFavorites()
            if query.scope == .pinned || query.collection != nil { filter() }
        }
    }
}
