import Foundation

/// A minute of foreground download status, sampled from events already
/// produced by the downloader. No database, second connection or timer.
struct DeckBandwidth: Equatable, Sendable {
    private(set) var history: [Double] = []
    private(set) var last: Int?
    private(set) var peak: Double = 0
    private(set) var live: Double = 0

    // A partially downloaded file must not round up to "100.0%".
    static func displayedFraction(done: Int64, total: Int64) -> Double {
        guard total > 0, done > 0 else { return 0 }
        guard done < total else { return 1 }
        return min(0.999, Double(done) / Double(total))
    }

    static func format(_ rate: Double) -> String {
        guard rate.isFinite, rate >= 0 else { return "—" }
        let (base,unit) = rate < 1_048_576 ? (1024.0,"KiB/s") : (1_048_576.0,"MiB/s")
        return String(format:"%.1f %@",locale: Locale(identifier:"zh_Hans_CN"),rate/base,unit)
    }

    mutating func push(_ value: Double, at second: Int) {
        guard value.isFinite && value >= 0 else { return }
        if let last {
            if second < last { return }
            if second == last {
                if !history.isEmpty { history[history.count-1] = value }
                peak = max(peak,value)
                live = value
                return
            }
            let (elapsed,overflow) = second.subtractingReportingOverflow(last)
            if overflow || elapsed >= 60 { history.removeAll() }
            else if elapsed > 1 { history.append(contentsOf:repeatElement(0,count:elapsed-1)) }
        }
        last = second
        history.append(value)
        if history.count>60 { history.removeFirst(history.count-60) }
        peak = max(peak,value)
        live = value
    }
}
