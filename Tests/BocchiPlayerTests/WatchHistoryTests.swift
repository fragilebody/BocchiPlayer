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

    // MARK: - History page

    @Test func onlyPlayingMakesHistory() throws {
        let history = WatchHistory(url: nil)
        history.record("al:1:1", position: 29, duration: 1400)
        history.setPlayed(true, "al:1:2")
        #expect(history.viewings.isEmpty)

        history.record("al:1:1", position: 40, duration: 1400)
        let played = try #require(history.viewings.first)
        #expect(played.id == "al:1:1")
        // Marking, clearing and a stop at the start change the entry, not when it was played.
        history.setPlayed(true, "al:1:1")
        history.setPlayed(false, "al:1:1")
        history.record("al:1:1", position: 5, duration: 1400)
        history.clearPosition("al:1:1")
        #expect(history.viewings.map(\.at) == [played.at])
        #expect(try #require(history.entry("al:1:1")).updatedAt > played.at)

        history.record("al:1:3", position: 1390, duration: 1400)
        #expect(history.viewings.map(\.id) == ["al:1:3", "al:1:1"])
        history.record("al:1:1", position: 60, duration: 1400)
        #expect(history.viewings.map(\.id) == ["al:1:1", "al:1:3"])
    }

    @Test func aFileFromBeforeIsConvertedOnce() throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url) }
        func old(_ position: Double, _ duration: Double, _ played: Bool, _ date: Double) -> String {
            #"{"positionSeconds":\#(position),"durationSeconds":\#(duration),"isPlayed":\#(played),"updatedAt":\#(date)}"#
        }
        let json = """
        {"al:1:1": \(old(0, 1400, true, 100)), "al:1:2": \(old(300, 1400, false, 200)),
         "al:1:3": \(old(0, 0, true, 300)), "al:1:4": \(old(5, 1400, false, 400))}
        """
        try Data(json.utf8).write(to: url)

        let history = WatchHistory(url: url)
        // Not the one only marked, nor the one opened for a moment.
        #expect(history.viewings.map(\.id) == ["al:1:2", "al:1:1"])
        #expect(history.viewings.last?.at == Date(timeIntervalSinceReferenceDate: 100))
        history.setPlayed(true, "al:1:4")
        history.flush()
        #expect(WatchHistory(url: url).viewings.map(\.id) == ["al:1:2", "al:1:1"])
    }

    @Test func removingFromHistoryKeepsEverythingElse() throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = WatchHistory(url: url)
        history.record("al:1:1", position: 1390, duration: 1400)
        history.record("al:1:2", position: 300, duration: 1400)
        history.record("al:1:3", position: 300, duration: 1400)
        history.hideViewings(["al:1:2"])
        #expect(history.viewings.map(\.id) == ["al:1:3", "al:1:1"])
        history.hideViewings()
        history.flush()

        let reopened = WatchHistory(url: url)
        #expect(reopened.viewings.isEmpty)
        #expect(reopened.entry("al:1:1")?.isPlayed == true)
        #expect(Set(reopened.inProgress(limit: 5).map(\.id)) == ["al:1:2", "al:1:3"])
        reopened.record("al:1:2", position: 400, duration: 1400)
        #expect(reopened.viewings.map(\.id) == ["al:1:2"])
    }

    @Test func undoingAMarkLeavesHistoryAsItIs() {
        let history = WatchHistory(url: nil)
        history.record("al:1:1", position: 300, duration: 1400)
        let before = history.entries(of: 1)
        history.setPlayed(true, "al:1:1")
        let after = history.entries(of: 1)
        history.hideViewings(["al:1:1"])
        history.replace(after, with: before)
        #expect(history.entry("al:1:1")?.positionSeconds == 300)
        #expect(history.entry("al:1:1")?.isPlayed == false)
        #expect(history.viewings.isEmpty)
    }
}

@MainActor
@Suite struct HistoryPageTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func at(year: Int = 2026, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func row(_ id: Int, _ date: Date, position: Double = 0, played: Bool = true, title: ALTitle? = nil) -> HistoryRow {
        HistoryRow(id: "al:\(id):1", media: ALMedia(id: id, title: title ?? ALTitle(romaji: "Anime \(id)")), episode: 1,
                   entry: WatchHistory.Entry(positionSeconds: position, durationSeconds: 1440, isPlayed: played, updatedAt: date), date: date)
    }

    @Test func daysAreSplitAtMidnightAndMonthsNamed() {
        let rows = [row(1, at(12, 21, 0, 5)), row(2, at(12, 20, 23, 55)), row(3, at(12, 20, 1)), row(4, at(12, 5, 12)),
                    row(5, at(11, 30, 12)), row(6, at(11, 2, 12)), row(7, at(year: 2025, 11, 2, 12))]
        let days = HistoryDay.grouped(rows, now: at(12, 21, 18), calendar: calendar)
        #expect(days.map { $0.rows.map(\.media.id) } == [[1], [2, 3], [4], [5], [6], [7]])
        #expect(days.map(\.name) == ["Today", "Yesterday", nil, nil, nil, nil])
        #expect(days.map { $0.monthTitle != nil } == [false, false, false, true, false, true])
        #expect(days.last?.monthTitle?.contains("2025") == true)
        #expect(days[3].monthTitle?.contains("2026") == false)
    }

    @Test func theFilterLooksInEveryTitle() {
        let rows = [row(1, at(12, 21, 5), title: ALTitle(romaji: "Sousou no Frieren", english: "Frieren: Beyond Journey's End")),
                    row(2, at(12, 20, 5))]
        func ids(_ filter: String) -> [Int] {
            HistoryDay.grouped(rows, matching: filter, now: at(12, 21, 18), calendar: calendar).flatMap { $0.rows.map(\.media.id) }
        }
        #expect(ids("beyond") == [1])
        #expect(ids(" SOUSOU ") == [1])
        #expect(ids("nothing").isEmpty)
        #expect(ids(" ") == [1, 2])
    }

    @Test func aRowSaysWhatIsLeft() {
        let started = row(1, at(12, 21, 5), position: 720, played: false)
        #expect(started.detail.hasSuffix("12m left"))
        #expect(started.progress == 0.5)
        // Finished, then opened again for a moment.
        let reopened = row(1, at(12, 21, 5), position: 58)
        #expect(reopened.detail.hasSuffix("Watched"))
        #expect(reopened.progress == nil && reopened.canResume)
        // Being rewatched.
        var rewatch = reopened
        rewatch.media.mediaListEntry = ALListEntry(id: 1, status: .completed, updatedAt: Int(at(12, 1, 5).timeIntervalSince1970))
        #expect(rewatch.detail.hasSuffix("23m left"))
    }
}
