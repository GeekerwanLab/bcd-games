import Foundation

/// Canonicalize a log line into a "signature" — strip variable parts
/// (hex addresses, thread IDs, counts, RIP values) so that semantically
/// identical events bucket together for dedup.
///
/// Example transformations:
///   `0024:trace:file:NtWriteFile = SUCCESS (52)`  → `T:trace:file:NtWriteFile = SUCCESS (#)`
///   `[iOS] CompileBlock: RIP=0x140028d46 MaxInst=0`  → `[iOS] CompileBlock: RIP=0x? MaxInst=#`
///   `[mach_exc] UNHANDLED #1234 pc=0x123abc addr=0x10 ...`  → `[mach_exc] UNHANDLED #_ pc=0x? addr=0x? ...`
///   `[CALLRET_OOB #5] UNDERFLOW callret_sp=0x...` → `[CALLRET_OOB #_] UNDERFLOW callret_sp=0x?`
struct LogPattern {
    // Wave 8: precompiled static regexes (avoid recompiling 8 ICU patterns per log line).
    private static let reTimestamp   = try! NSRegularExpression(pattern: #"^\[\d{2}:\d{2}:\d{2}\.\d{3}\]\s*"#)
    private static let reLevelTag    = try! NSRegularExpression(pattern: #"^\[(INFO|OK|ERR|DBG|WARN|FATAL)\]\s*"#)
    private static let reWinePrefix  = try! NSRegularExpression(pattern: #"^[IEDW]\s+[0-9a-fA-F]+\s+"#)
    private static let reThreadID    = try! NSRegularExpression(pattern: #"^[0-9a-fA-F]{4}:"#)
    private static let reHex         = try! NSRegularExpression(pattern: #"0x[0-9a-fA-F]+"#)
    private static let reHashCount   = try! NSRegularExpression(pattern: #"#\d+"#)
    private static let reLargeInt    = try! NSRegularExpression(pattern: #"\b\d{3,}\b"#)
    private static let reWhitespace  = try! NSRegularExpression(pattern: #"\s+"#)

    private static func stripLeading(_ s: inout String, _ regex: NSRegularExpression) {
        let range = NSRange(location: 0, length: s.utf16.count)
        if let m = regex.firstMatch(in: s, options: [], range: range),
           let sr = Range(m.range, in: s) {
            s.removeSubrange(sr)
        }
    }

    private static func replaceAll(_ s: String, _ regex: NSRegularExpression, with template: String) -> String {
        let range = NSRange(location: 0, length: s.utf16.count)
        return regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: template)
    }

    /// Returns (signature, displayLevel) for a raw log line.
    static func canonicalize(_ raw: String) -> (signature: String, level: LogStore.LogEntry.Level) {
        var s = raw

        // Strip leading `[HH:MM:SS.mmm]` timestamp prefix from wine_log_write
        stripLeading(&s, reTimestamp)

        // Detect level marker right after timestamp, like `[INFO]` `[ERR]` etc.
        let level = inferLevel(from: s)

        // Strip top-level `[LEVEL]` if present
        stripLeading(&s, reLevelTag)

        // Strip the `I 24 ` / `E 24 ` / `D 24 ` Wine fixme/err/trace prefix
        // (level letter + thread hex id from wine_log_write/dprintf)
        stripLeading(&s, reWinePrefix)

        // Strip wine thread-id prefix `0024:` (4 hex digits + colon)
        s = replaceAll(s, reThreadID, with: "T:")

        // Replace hex literals with placeholder
        s = replaceAll(s, reHex, with: "0x?")

        // Replace #NNNN count suffixes (e.g. "UNHANDLED #1234", "CALLRET_OOB #5")
        s = replaceAll(s, reHashCount, with: "#_")

        // Replace decimal integers > 2 digits with `#` (preserves small values
        // like "MaxInst=0" but collapses size/byte/count fields)
        s = replaceAll(s, reLargeInt, with: "#")

        // Collapse repeated whitespace
        s = replaceAll(s, reWhitespace, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)

        // Cap signature length for display
        if s.count > 200 {
            s = String(s.prefix(200))
        }

        return (s, level)
    }

    /// Infer log level from raw line content.
    private static func inferLevel(from line: String) -> LogStore.LogEntry.Level {
        let l = line.lowercased()
        if l.contains("fatal") || l.contains("c000001d") || l.contains("c0000005") ||
            l.contains("ntterminateprocess") || l.contains("unhandled") ||
            l.contains("seh:") || l.contains("err:") || line.hasPrefix("E ") {
            return .error
        }
        if l.contains("ok ") || l.contains(" ok)") || l.contains("succeeded") ||
            l.contains("success") || l.contains("present #") || line.contains("🎉") {
            return .success
        }
        if l.contains("warn") || line.hasPrefix("W ") {
            return .info  // shown distinctly via level color anyway
        }
        if line.hasPrefix("D ") || l.contains("debug") || l.contains("trace:") {
            return .debug
        }
        return .info
    }
}
