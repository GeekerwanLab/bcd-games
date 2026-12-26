// Local library metadata only. Never upload collection names or mutate storefront tags.
import Foundation

struct DeckCollections: Codable, Sendable, Equatable {
    struct Folder: Codable, Sendable, Equatable, Identifiable {
        let id: String
        var name: String
        var games: Set<String>
    }

    private(set) var favorites = Set<String>()
    private(set) var folders: [Folder] = []

    func members(_ id: String?) -> Set<String>? {
        guard let id else { return nil }
        return folders.first { $0.id == id }?.games ?? []
    }

    func allows(_ title: String, excluding id: String? = nil) -> Bool {
        let clean = Self.clean(title)
        return !clean.isEmpty && clean.count <= 36 &&
            !folders.contains { $0.id != id && $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame }
    }

    @discardableResult
    mutating func create(_ title: String, adding item: String? = nil) -> String? {
        guard allows(title) else { return nil }
        let folder = Folder(id: UUID().uuidString, name: Self.clean(title), games: item.map { [$0] } ?? [])
        folders.append(folder)
        return folder.id
    }

    mutating func rename(_ id: String, to title: String) {
        guard allows(title, excluding: id), let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = Self.clean(title)
    }

    mutating func remove(_ id: String) {
        folders.removeAll { $0.id == id }
    }

    mutating func toggle(_ item: String, in folder: String? = nil) {
        guard !item.isEmpty else { return }
        if let folder {
            guard let index = folders.firstIndex(where: { $0.id == folder }) else { return }
            if folders[index].games.remove(item) == nil { folders[index].games.insert(item) }
        } else if favorites.remove(item) == nil {
            favorites.insert(item)
        }
    }

    private static func clean(_ title: String) -> String {
        title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// A stable lookup table for Steam progress. Download progress can tick several
/// times a second. Only a catalog rebuild is allowed to replace this map.
struct DeckTransferIndex: Sendable {
    /// Store identities in the released engine are namespaced strings.
    /// Never resolve the digits of a local or a non-Steam store identity.
    static func steamID(_ key: String) -> Int? {
        guard key.hasPrefix("steam.") else { return nil }
        let digits = key.dropFirst(6)
        guard (1...10).contains(digits.utf8.count), digits.first != "0",
              digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt32(digits), value > 0 else { return nil }
        return Int(value)
    }
    private var offsets: [Int: Int] = [:]
    private(set) var count = 0
    mutating func rebuild<C: RandomAccessCollection>(_ games: C, steamID: (C.Element) -> Int?)
    where C.Index == Int {
        offsets.removeAll(keepingCapacity: true)
        offsets.reserveCapacity(games.count)
        for i in games.indices {
            if let app = steamID(games[i]), offsets[app] == nil { offsets[app] = i }
        }
        count = games.count
    }
    subscript(_ id: Int) -> Int? { offsets[id] }
}
