//
//  WatchHistoryTests.swift
//  BocchiPlayerTests
//
//  Resume points on disk: playback's frequent records are written now and then, not each time.
//

import Foundation
import Testing
@testable import BocchiPlayer

@Suite struct WatchHistoryTests {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("watch-history-\(UUID().uuidString).json")
    }

    private func positionOnDisk(_ url: URL, _ id: String) -> Double? {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: WatchHistory.Entry].self, from: data) else { return nil }
        return entries[id]?.positionSeconds
    }

    @Test func playbackRecordsWaitForTheIntervalAndFlushWritesThem() async throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = WatchHistory(url: url)

        // The first record goes to disk: nothing has been written yet.
        history.record("al:1:2", position: 100, duration: 1400, saveWithin: 30)
        history.flush()
        #expect(positionOnDisk(url, "al:1:2") == 100)

        // The next one, seconds later, stays in memory.
        history.record("al:1:2", position: 105, duration: 1400, saveWithin: 30)
        try await Task.sleep(for: .milliseconds(200))
        #expect(positionOnDisk(url, "al:1:2") == 100)
        #expect(history.entry("al:1:2")?.positionSeconds == 105)

        // Quitting writes it.
        history.flush()
        #expect(positionOnDisk(url, "al:1:2") == 105)

        // A stop is written at once.
        history.record("al:1:2", position: 200, duration: 1400, saveWithin: 0)
        history.flush()
        #expect(positionOnDisk(url, "al:1:2") == 200)
    }

    @Test func aStopWithoutTheLengthStillMarksThePlayed() {
        let history = WatchHistory(url: nil)
        history.record("al:1:3", position: 1200, duration: 1400)
        // Stopped past 90%, with the player already closed: its duration reads 0.
        history.record("al:1:3", position: 1300, duration: 0)
        #expect(history.entry("al:1:3")?.isPlayed == true)
        #expect(history.entry("al:1:3")?.durationSeconds == 1400)
    }

    @Test func pausedRecordsChangeNothing() {
        let history = WatchHistory(url: nil)
        history.record("al:1:2", position: 300, duration: 1400)
        let first = try? #require(history.entry("al:1:2")).updatedAt
        history.record("al:1:2", position: 300.2, duration: 1400)
        #expect(history.entry("al:1:2")?.updatedAt == first)
        #expect(history.entry("al:1:2")?.positionSeconds == 300)
    }
}
