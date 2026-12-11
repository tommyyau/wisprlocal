import Foundation

/// Weekly insertion latency from local history. Rows contain only aggregate measurements.
public struct LatencyReport: Sendable {
    public struct Row: Sendable, Equatable {
        public let year: Int
        public let week: Int
        public let inserted: Int
        public let perceivedP50Ms: Double?
        public let perceivedP90Ms: Double?
        public let asrMedianMs: Double?
        public let cleanupMedianMs: Double?
        public let tailMedianMs: Double?
        public let insertMedianMs: Double?
        public let modelCallShare: Double
        public let changedWordsShare: Double?
        public let timeoutShare: Double?
        public let slowInserts: Int
        public let modifierWaits: Int
    }

    public let rows: [Row]

    public init(entries: [HistoryEntry]) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let weeks = Dictionary(grouping: entries.filter { $0.outcome == .inserted }) {
            calendar.dateInterval(of: .weekOfYear, for: $0.timestamp)!.start
        }
        rows = weeks.keys.sorted().map { start in
            let entries = weeks[start]!
            let timings = entries.map(\.latencies)
            let measured = timings.filter { ($0.perceivedMs ?? 0) > 0 || $0.totalMs > 0 }
            let perceived = measured.compactMap(\.perceivedMs).filter { $0 > 0 }.sorted()
            let calls = entries.filter {
                switch $0.cleanupVerdict {
                case "llm-projected", "llm-echo", "timeout": return true
                default: return false
                }
            }
            let changes = calls.compactMap(\.llmChangedWords)
            return Row(
                year: calendar.component(.yearForWeekOfYear, from: start),
                week: calendar.component(.weekOfYear, from: start),
                inserted: entries.count,
                perceivedP50Ms: Self.percentile(perceived, 0.5),
                perceivedP90Ms: Self.percentile(perceived, 0.9),
                asrMedianMs: Self.percentile(measured.map(\.asrMs).sorted(), 0.5),
                cleanupMedianMs: Self.percentile(measured.map(\.cleanupMs).sorted(), 0.5),
                tailMedianMs: Self.percentile(measured.compactMap(\.tailMs).sorted(), 0.5),
                insertMedianMs: Self.percentile(measured.map(\.insertMs).sorted(), 0.5),
                modelCallShare: Double(calls.count) / Double(entries.count),
                changedWordsShare: Self.share(changes.filter { $0 }.count, of: changes.count),
                timeoutShare: Self.share(calls.filter { $0.cleanupVerdict == "timeout" }.count, of: calls.count),
                slowInserts: timings.filter { $0.insertMs > 1_000 }.count,
                modifierWaits: entries.filter { ($0.pasteModifierWaitMs ?? 0) > 100 }.count)
        }
    }

    /// Linear interpolation between adjacent samples at rank (n − 1) × fraction.
    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let rank = Double(sorted.count - 1) * fraction
        let lower = Int(rank), upper = Int(rank.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (rank - Double(lower))
    }

    private static func share(_ count: Int, of total: Int) -> Double? {
        total == 0 ? nil : Double(count) / Double(total)
    }

    public func render() -> String {
        let headers = ["ISO week (UTC)", "Inserted", "Release p50 ms", "Release p90 ms", "ASR p50 ms",
                       "Cleanup p50 ms", "Tail p50 ms", "Insert p50 ms", "Model %", "Changed %", "Timeout %",
                       "Insert >1000 ms", "Modifiers >100 ms"]
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "-" }
        func percent(_ value: Double?) -> String { number(value.map { 100 * $0 }) }
        let cells = [headers] + rows.map { row in
            [String(format: "%04d-W%02d", row.year, row.week), String(row.inserted),
             number(row.perceivedP50Ms), number(row.perceivedP90Ms), number(row.asrMedianMs),
             number(row.cleanupMedianMs), number(row.tailMedianMs), number(row.insertMedianMs),
             percent(row.modelCallShare), percent(row.changedWordsShare), percent(row.timeoutShare),
             String(row.slowInserts), String(row.modifierWaits)]
        }
        let widths = headers.indices.map { column in cells.map { $0[column].count }.max()! }
        return cells.map { row in
            zip(row, widths).map { cell, width in
                String(repeating: " ", count: width - cell.count) + cell
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }
}
