// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Per-page copy. The app never reads this resource during launch or gameplay.
/// Only mutate the label fields of temporary views. All writes still use the
/// original option, key, enum value and default from the compatibility engine.
final class DeckOptionGuide {
    struct Catalog: Decodable {
        let groups: [String:String]
        let labels: [String:String]
        let rows: [String:[String]]
    }
    private lazy var catalog: Catalog? = {
        guard let url = Bundle.main.url(forResource:"DeckOptions",withExtension:"plist"),
              let data = try? Data(contentsOf:url,options:.mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(Catalog.self,from:data)
    }()
    private var index: [String:Data] = [:]

    /// Normalize both sides before matching UTF-8. Build the needle only once per
    /// query, and retain the index no longer than the settings page itself.
    static func searchKey(_ text: String) -> Data {
        Data(text.lowercased().precomposedStringWithCanonicalMapping.utf8)
    }

    func category(_ name: String) -> String {
        catalog?.groups[name] ?? name
    }
    func display(_ original: BCDConfigEntry, technical: Bool) -> BCDConfigEntry {
        guard let catalog else { return original }
        var item = original
        if let row = catalog.rows[item.key], row.count == 2 {
            item.title = row[0]
            item.note = technical && !original.note.isEmpty ? original.note : row[1]
        }
        item.choices = item.choices.map {
            BCDSettingsChoice(value:$0.value,label:catalog.labels[$0.label] ?? $0.label)
        }
        return item
    }

    func matches(_ entry: BCDConfigEntry, term: Data) -> Bool {
        guard !term.isEmpty else { return true }
        if let saved = index[entry.key] { return saved.range(of:term) != nil }
        let labels = catalog?.rows[entry.key] ?? []
        let alias = BCDSettingsText.key(entry.key)
        let values = [entry.key,alias,entry.title,entry.note,entry.category,category(entry.category)] + labels
        let combined = Self.searchKey(values.joined(separator:"\n"))
        index[entry.key] = combined
        return combined.range(of:term) != nil
    }
}
