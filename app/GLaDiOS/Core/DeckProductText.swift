// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Only for application guidance kept in catalog comments or cached by a
/// previous build. Do not pass player text, a game name, a path or a config
/// line through this presentation helper. The original files stay intact.
enum DeckProductText {
    private static let label = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./\\-])(?:BCD|iDeck)(?![A-Za-z0-9_-]|\.[A-Za-z0-9])"#)

    static func guidance(_ text: String) -> String {
        guard text.contains("BCD") || text.contains("iDeck") else { return text }
        let source = text.replacingOccurrences(of: "BCD pull request #", with: "upstream pull request #")
        return label.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source),
                                              withTemplate: "GLaDiOS")
    }
}
