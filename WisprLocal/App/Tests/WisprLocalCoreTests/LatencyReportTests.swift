import Foundation
import Testing
@testable import WisprLocalCore

@Suite struct LatencyReportTests {
    private func entry(_ date: String, perceived: Double? = nil, total: Double = 0, asr: Double = 0, cleanup: Double = 0,
                       tail: Double? = nil, insert: Double = 0, verdict: String? = nil,
                       changed: Bool? = nil, wait: Double? = nil,
                       outcome: HistoryEntry.Outcome = .inserted) -> HistoryEntry {
        var timings = StageTimings()
        timings.perceivedMs = perceived
        timings.totalMs = total
        timings.asrMs = asr
        timings.cleanupMs = cleanup
        timings.tailMs = tail
        timings.insertMs = insert
        var entry = HistoryEntry(timestamp: ISO8601DateFormatter().date(from: date)!,
                                 raw: "raw marker", final: "final marker",
                                 latencies: timings, outcome: outcome, note: "note marker")
        entry.cleanupVerdict = verdict
        entry.llmChangedWords = changed
        entry.pasteModifierWaitMs = wait
        entry.join = "join marker"
        entry.cleanupCandidate = "candidate marker"
        return entry
    }

    @Test func aggregatesInsertedEntriesByISOWeek() throws {
        let report = LatencyReport(entries: [
            entry("2021-01-04T00:00:00Z", verdict: "legacy-verdict"),
            entry("2021-01-03T23:59:59Z", perceived: 400, asr: 40, cleanup: 400, tail: 300, insert: 1_001,
                  verdict: "llm-projected", changed: true, wait: 101),
            entry("2020-12-31T23:59:59Z", perceived: 100, asr: 10, cleanup: 100, tail: 100, insert: 30,
                  verdict: "llm-projected", changed: false),
            entry("2021-01-01T00:00:00Z", perceived: 200, asr: 20, cleanup: 200, insert: 1_000,
                  verdict: "timeout", wait: 100),
            entry("2021-01-03T12:00:00Z", total: 500, asr: 30, cleanup: 300, insert: 90, verdict: "llm-echo"),
            entry("2021-01-03T12:00:00Z", total: 200, asr: 50, cleanup: 20, insert: 80),
            entry("2021-01-03T12:00:00Z", perceived: 100_000, verdict: "timeout", outcome: .focusChanged)
        ])
        #expect(report.rows.count == 2)
        let first = try #require(report.rows.first)
        #expect(first.year == 2020 && first.week == 53 && first.inserted == 5)
        #expect(first.perceivedP50Ms == 200 && first.perceivedP90Ms == 360)
        #expect(first.asrMedianMs == 30 && first.cleanupMedianMs == 200)
        #expect(first.tailMedianMs == 200 && first.insertMedianMs == 90)
        #expect(first.modelCallShare == 0.8 && first.changedWordsShare == 0.5 && first.timeoutShare == 0.25)
        #expect(first.slowInserts == 1 && first.modifierWaits == 1)

        let second = try #require(report.rows.last)
        #expect(second.year == 2021 && second.week == 1 && second.inserted == 1)
        #expect(second.perceivedP50Ms == nil && second.perceivedP90Ms == nil && second.tailMedianMs == nil)
        #expect(second.asrMedianMs == nil && second.cleanupMedianMs == nil && second.insertMedianMs == nil)
        #expect(second.modelCallShare == 0 && second.changedWordsShare == nil && second.timeoutShare == nil)
        #expect(second.slowInserts == 0 && second.modifierWaits == 0)

        let table = report.render()
        #expect(table.contains("2020-W53") && table.contains("2021-W01") && table.contains("80.0"))
        #expect(!table.contains("marker") && !table.contains("legacy-verdict"))
    }

    @Test func untimedEntriesDoNotLowerStagePercentiles() throws {
        let date = "2026-10-02T10:00:00Z"
        let report = LatencyReport(entries: [
            entry(date),
            entry(date, perceived: 0, tail: 0),
            entry(date, perceived: 250, asr: 80, cleanup: 0, tail: 100, insert: 20),
            entry(date, perceived: 0, total: 350, asr: 120, cleanup: 60, tail: 120, insert: 30),
        ])
        let row = try #require(report.rows.first)
        #expect(row.inserted == 4)
        #expect(row.perceivedP50Ms == 250 && row.perceivedP90Ms == 250)
        #expect(row.asrMedianMs == 100 && row.cleanupMedianMs == 30)
        #expect(row.tailMedianMs == 110 && row.insertMedianMs == 25)
    }

    @Test func emptyReportRendersOnlyHeaders() {
        let report = LatencyReport(entries: [])
        #expect(report.rows.isEmpty)
        #expect(report.render().split(separator: "\n").count == 1)
        #expect(report.render().contains("ISO week"))
    }

    @Test func latencyMetadataRoundTrips() throws {
        var entry = entry("2026-10-02T10:00:00Z", verdict: "llm-projected", changed: false, wait: 123.5)
        entry.build = "42"
        let bytes = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: bytes)
        #expect(decoded == entry)
        #expect(decoded.llmChangedWords == false && decoded.pasteModifierWaitMs == 123.5 && decoded.build == "42")
    }

    @Test func modifierWaitFlagsRoundTripsAndOldLinesDecode() throws {
        var entry = entry("2026-10-02T10:00:00Z", verdict: "llm-projected", changed: false, wait: 150)
        entry.pasteModifierWaitFlags = "start:hid=-;session=fn;monitor=false|end:hid=-;session=fn;monitor=false"
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        #expect(decoded.pasteModifierWaitFlags == entry.pasteModifierWaitFlags)

        // A hand-written line from before the field existed.
        let line = """
        {"id":"00000000-0000-4000-8000-000000000001","timestamp":786362400,"raw":"sample raw","final":"sample final",\
        "engine":"parakeet","cleaner":"rules","audioDuration":2.5,"speechDuration":2.0,\
        "latencies":{"vadMs":5,"asrMs":120,"dictionaryMs":1,"cleanupMs":3,"insertMs":40,"totalMs":300},\
        "outcome":"inserted","pasteModifierWaitMs":1500,"build":"42"}
        """
        let old = try JSONDecoder().decode(HistoryEntry.self, from: Data(line.utf8))
        #expect(old.pasteModifierWaitFlags == nil)
        #expect(old.raw == "sample raw" && old.final == "sample final" && old.outcome == .inserted)
        #expect(old.pasteModifierWaitMs == 1500 && old.build == "42" && old.latencies.asrMs == 120)
    }
}
