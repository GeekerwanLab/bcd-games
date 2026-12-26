// SPDX-License-Identifier: GPL-3.0-only
// GLaDiOS, 2026-12-22. Foundation-only catalog. It never owns artwork or Steam accounts.
import Foundation

enum DeckScope: String, CaseIterable, Sendable {
    case all, installed, pinned, nativeMac, recentlyPlayed, downloading, needsAttention
    var title: String {
        switch self {
        case .all: "全部游戏"
        case .installed: "已安装"
        case .pinned: "收藏"
        case .nativeMac: "原生Mac游戏"
        case .recentlyPlayed: "最近玩过"
        case .downloading: "下载中"
        case .needsAttention: "需要处理"
        }
    }
}

enum DeckOrder: String, CaseIterable, Sendable {
    case recent, title, hours, added, size
    var title: String {
        switch self {
        case .recent: "最近游玩"
        case .title: "名称"
        case .hours: "游玩时长"
        case .added: "入库时间"
        case .size: "游戏大小"
        }
    }
}

struct DeckQuery: Equatable, Sendable {
    var text = ""
    var scope: DeckScope = .all
    var order: DeckOrder = .recent
    var source: String?
    var collection: String?
    var hide32Bit = false

    var hasFilters: Bool { source != nil || hide32Bit }
    var isRestricted: Bool { hasFilters || !text.isEmpty || collection != nil || scope != .all }

    mutating func clearFilters() {
        source = nil
        hide32Bit = false
    }

    mutating func show(_ scope: DeckScope = .all) {
        self = DeckQuery(scope:scope,order:order)
    }
}

struct DeckRecord: Equatable, Sendable, Identifiable {
    enum Availability: Equatable, Sendable {
        case cloud, queued, ready, update, damaged
        var installed: Bool { self == .ready || self == .update || self == .damaged }
    }
    let id: String
    var title: String
    var aliases: [String] = []
    var source = "steam"
    var availability: Availability = .cloud
    var played: Date?
    var minutes = 0
    var added: Int?
    var bytes: Int64?
    var is32Bit = false
    var hasMacVersion = false
    var conflict = false
}

/// Fold once when a name changes. The query follows the same rules. Separators
/// between aliases prevent a false match spanning the end of one and start of another.
struct DeckName: Sendable {
    private static let locale = Locale(identifier: "zh_Hans_CN")
    let joined: String
    let original: String

    init(_ record: DeckRecord) {
        let names = [record.title] + record.aliases
        original = names.joined(separator: "\u{1f}")
        joined = names.map(Self.fold).joined(separator: "\u{1f}")
    }
    static func fold(_ text: String) -> String {
        let base = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        return String(base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    // A two-byte inverted index only chooses the shortest candidate list.
    // Exact, normalized substring checks below handle collisions, Han text,
    // and multiple aliases. The separator is never part of the user's search.
    static func grams(_ s: String, _ visit: (UInt16) -> Void) {
        var last: UInt16?
        for byte in s.utf8 {
            if byte == 31 { last = nil; continue }
            if let previous = last { visit((previous << 8) | UInt16(byte)) }
            last = UInt16(byte)
        }
    }
}

struct DeckCatalog: Sendable {
    private(set) var records: [DeckRecord] = []
    private(set) var indexByID: [String: Int] = [:]
    private var names: [DeckName] = []
    private var postings: [UInt16: [Int32]] = [:]
    private var sorted: [DeckOrder: [Int]] = [:]
    private var titleRank: [Int] = []
    private(set) var sources: [String] = []
    private(set) var installed = 0
    private(set) var needsAttention = 0
    private(set) var nameBuilds = 0
    private(set) var revision: UInt64 = 0
    private(set) var indexBuilds = 0

    subscript(id: String) -> DeckRecord? {
        indexByID[id].map { records[$0] }
    }

    /// Publication is all-or-nothing, even if a store removed titles mid-refresh.
    /// Percentage ticks that don't change availability never invalidate this catalog.
    @discardableResult
    mutating func update(_ incoming: [DeckRecord]) -> Bool {
        guard incoming != records else { return false }
        var next: [DeckRecord] = []
        var nextMap: [String:Int] = [:]
        var nextNames: [DeckName] = []
        next.reserveCapacity(incoming.count)
        nextNames.reserveCapacity(incoming.count)
        nextMap.reserveCapacity(incoming.count)
        var moved = false
        var renamed = false
        var changedSorts = Set<DeckOrder>()
        for row in incoming where !row.id.isEmpty && nextMap[row.id] == nil {
            let index = next.count
            nextMap[row.id] = index
            next.append(row)
            if let old = indexByID[row.id] {
                let prior = records[old]
                if index != old { moved = true }
                if prior.title == row.title && prior.aliases == row.aliases {
                    nextNames.append(names[old])
                } else {
                    nextNames.append(DeckName(row))
                    renamed = true
                    nameBuilds += 1
                }
                if row.played != prior.played || row.availability.installed != prior.availability.installed {
                    changedSorts.insert(.recent)
                }
                if row.bytes != prior.bytes { changedSorts.insert(.size) }
                if row.added != prior.added { changedSorts.insert(.added) }
                if row.minutes != prior.minutes { changedSorts.insert(.hours) }
            } else {
                moved = true
                nameBuilds += 1
                nextNames.append(DeckName(row))
            }
        }
        guard next != records else { return false }
        moved = moved || next.count != records.count
        records = next
        indexByID = nextMap
        names = nextNames
        if moved || renamed {
            postings.removeAll(keepingCapacity: true)
            for (index, name) in names.enumerated() {
                let tag = Int32(index)
                DeckName.grams(name.joined) { gram in
                    if postings[gram]?.last != tag { postings[gram, default: []].append(tag) }
                }
            }
            indexBuilds += 1
            let order = records.indices.sorted {
                let cmp = records[$0].title.localizedStandardCompare(records[$1].title)
                return cmp == .orderedSame ? records[$0].id < records[$1].id : cmp == .orderedAscending
            }
            sorted = [.title: order]
            titleRank = Array(repeating: 0, count: records.count)
            for (rank,i) in order.enumerated() { titleRank[i] = rank }
        } else {
            for key in changedSorts { sorted[key] = nil }
        }
        sources = Set(records.map(\.source)).sorted()
        installed = records.lazy.filter(\.availability.installed).count
        needsAttention = records.lazy.filter { $0.conflict || $0.availability == .damaged || $0.availability == .update }.count
        revision &+= 1
        return true
    }

    private func before(_ i: Int, _ j: Int, by key: DeckOrder) -> Bool {
        let a = records[i], b = records[j]
        switch key {
        case .recent:
            if a.played != b.played { return (a.played ?? .distantPast) > (b.played ?? .distantPast) }
            if a.availability.installed != b.availability.installed { return a.availability.installed }
        case .size:
            if a.bytes != b.bytes { return (a.bytes ?? -1) > (b.bytes ?? -1) }
        case .hours:
            if a.minutes != b.minutes { return a.minutes > b.minutes }
        case .added:
            if a.added != b.added { return (a.added ?? Int.min) > (b.added ?? Int.min) }
        case .title: break
        }
        return titleRank[i] < titleRank[j]
    }

    private func candidates(_ pieces: [String]) -> [Int]? {
        var shortest: [Int32]?
        for piece in pieces {
            DeckName.grams(piece) { gram in
                let list = postings[gram] ?? []
                if list.count < (shortest?.count ?? .max) { shortest = list }
            }
            if shortest?.isEmpty == true { break }
        }
        return shortest?.map(Int.init)
    }

    mutating func results(_ query: DeckQuery, pinned: Set<String> = [], memberIDs: Set<String>? = nil, limit: Int? = nil) -> [String] {
        let raw = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(whereSeparator: \.isWhitespace).map { DeckName.fold(String($0)) }.filter { !$0.isEmpty }
        let candidates = candidates(parts)
        let order: [Int]
        if let candidates {
            order = candidates
        } else if let ready = sorted[query.order] {
            order = ready
        } else {
            let all = records.indices.sorted { before($0, $1, by: query.order) }
            sorted[query.order] = all
            order = all
        }
        let maxCount = max(0, limit ?? records.count)
        guard maxCount > 0 else { return [] }
        var hits: [Int] = []
        hits.reserveCapacity(min(maxCount, order.count))
        for i in order {
            let row = records[i]
            if let source = query.source, source != row.source { continue }
            if let ids = memberIDs, !ids.contains(row.id) { continue }
            if query.hide32Bit && row.is32Bit { continue }
            switch query.scope {
            case .all: break
            case .installed: if !row.availability.installed { continue }
            case .recentlyPlayed: if row.played == nil { continue }
            case .pinned: if !pinned.contains(row.id) { continue }
            case .nativeMac: if !row.hasMacVersion { continue }
            case .downloading: if row.availability != .queued { continue }
            case .needsAttention: if !row.conflict && row.availability != .damaged && row.availability != .update { continue }
            }
            if !raw.isEmpty {
                if parts.isEmpty {
                    if !names[i].original.localizedCaseInsensitiveContains(raw) { continue }
                } else if !parts.allSatisfy({ names[i].joined.contains($0) }) { continue }
            }
            hits.append(i)
            if candidates == nil && hits.count == maxCount { break }
        }
        if candidates != nil { hits.sort { before($0, $1, by: query.order) } }
        return hits.prefix(maxCount).map { records[$0].id }
    }
}
