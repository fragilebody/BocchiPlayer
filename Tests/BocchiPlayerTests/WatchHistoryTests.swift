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

    @Test func aWatchedEpisodeStartedOverIsInProgressAgain() {
        let history = WatchHistory(url: nil)
        history.record("al:1:4", position: 1350, duration: 1400)
        #expect(history.inProgress(limit: 5).isEmpty)
        history.record("al:1:4", position: 200, duration: 1400)
        #expect(history.inProgress(limit: 5).map(\.id) == ["al:1:4"])
        #expect(history.entry("al:1:4")?.resumeSeconds == 200)

        // Marked watched at 85%, then stopped in the credits: not a new start.
        history.setPlayed(true, "al:1:5")
        history.record("al:1:5", position: 1220, duration: 1400)
        #expect(history.entry("al:1:5")?.resumeSeconds == 0)
    }

    @Test func onlyWhatWasStartedAfterFinishingIsARewatch() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        func at(_ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))! }
        func isRewatch(_ day: Int, _ status: ALListStatus, changed: Int, completed: Int?) -> Bool {
            var media = ALMedia(id: 1, title: ALTitle(romaji: "Bocchi"))
            media.mediaListEntry = ALListEntry(id: 2, status: status, updatedAt: Int(at(changed).timeIntervalSince1970),
                                               completedAt: completed.map { ALFuzzyDate(year: 2026, month: 12, day: $0) })
            return ListProgress.isRewatch(startedAt: at(day), of: media, calendar: calendar)
        }
        #expect(isRewatch(20, .completed, changed: 17, completed: 17))
        #expect(!isRewatch(16, .completed, changed: 17, completed: 17))
        // Rated again after the rewatch began.
        #expect(isRewatch(20, .completed, changed: 21, completed: 17))
        #expect(!isRewatch(17, .completed, changed: 21, completed: 17))
        #expect(!isRewatch(20, .completed, changed: 21, completed: nil))
        #expect(isRewatch(20, .repeating, changed: 21, completed: 17))
        #expect(!isRewatch(20, .current, changed: 17, completed: nil))
    }

    @Test func clearingTheResumePointKeepsWhatIsWatched() {
        let history = WatchHistory(url: nil)
        history.setPlayed(true, "al:1:1")
        history.record("al:1:1", position: 300, duration: 1400)
        history.record("al:1:2", position: 300, duration: 1400)
        history.clearPosition("al:1:1")
        history.clearPosition("al:1:2")
        #expect(history.inProgress(limit: 5).isEmpty)
        #expect(history.entry("al:1:1")?.isPlayed == true)
        #expect(history.entry("al:1:2")?.isPlayed == false)
        #expect(history.entry("al:1:2")?.durationSeconds == 1400)
    }

    @Test func puttingBackLeavesAloneWhatWasPlayedSince() {
        let history = WatchHistory(url: nil)
        history.record("al:1:1", position: 300, duration: 1400)
        history.record("al:1:2", position: 300, duration: 1400)
        let before = history.entries(of: 1)
        history.setPlayed(false, "al:1:1")
        history.setPlayed(false, "al:1:2")
        let after = history.entries(of: 1)
        history.record("al:1:2", position: 700, duration: 1400)
        history.replace(after, with: before)
        #expect(history.entry("al:1:1")?.positionSeconds == 300)
        #expect(history.entry("al:1:2")?.positionSeconds == 700)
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
