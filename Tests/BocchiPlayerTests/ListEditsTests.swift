//
//  ListEditsTests.swift
//  BocchiPlayerTests
//
//  What each action sends to AniList from each list status, what is asked about first, what is
//  refused, and Undo.
//

import Foundation
import KitaCore
import Testing
@testable import BocchiPlayer

private let completedOn = ALFuzzyDate(year: 2022, month: 12, day: 24)
private let today = Date(timeIntervalSince1970: 1_800_000_000)

private func media(_ status: ALListStatus?, progress: Int = 0) -> ALMedia {
    var entry = status.map { ALListEntry(id: 9, status: $0, progress: progress, repeat: 0, score: 10,
                                         startedAt: ALFuzzyDate(year: 2022, month: 10, day: 9)) }
    if status == .completed { entry?.completedAt = completedOn }
    return makeMedia(entry: entry)
}

@Suite struct ListChangeMatrixTests {
    static let statuses: [ALListStatus?] = [nil] + ALListStatus.allCases

    private func progress(_ status: ALListStatus?) -> Int { status == .completed ? 12 : status == nil ? 0 : 6 }

    /// Whatever the status and the episode, watching never takes anything away.
    @Test(arguments: statuses) func watchingNeverTakesAnythingAway(_ status: ALListStatus?) {
        let anime = media(status, progress: progress(status))
        for episode in 1...12 {
            if let change = ListProgress.afterWatching(episode: episode, of: anime, today: today) {
                #expect(!ListProgress.takesAway(change, from: anime.mediaListEntry), "episode \(episode)")
            }
        }
        if let all = ListProgress.afterWatchingAll(of: anime, today: today) {
            #expect(!ListProgress.takesAway(all, from: anime.mediaListEntry))
            #expect(all.status == .completed && all.progress == 12)
        } else {
            #expect(status == .completed)
        }
    }

    /// Every unmark that loses more than the last episode is asked about, and no other.
    @Test(arguments: statuses) func unwatchingAsksWhenItLosesMore(_ status: ALListStatus?) {
        let watched = progress(status)
        let anime = media(status, progress: watched)
        for episode in 1...12 {
            let change = ListProgress.afterUnwatching(episode: episode, of: anime)
            let warning = ListProgress.unwatchWarning(episode: episode, of: anime, title: "Bocchi")
            #expect((change != nil) == (status != nil && episode <= watched), "episode \(episode)")
            #expect((warning != nil) == (change != nil && (episode < watched || status == .completed)), "episode \(episode)")
            if let change { #expect(change.progress == episode - 1) }
        }
    }

    @Test func theWarningSaysWhatChanges() {
        #expect(ListProgress.unwatchWarning(episode: 5, of: media(.completed, progress: 12), title: "Bocchi")
                == "This sets Bocchi to 4/12 on AniList and moves it from \(ALListStatus.completed.label) to \(ALListStatus.current.label).")
        #expect(ListProgress.unwatchWarning(episode: 2, of: media(.current, progress: 6), title: "Bocchi")
                == "This sets Bocchi to 1/12 on AniList.")
        #expect(ListProgress.unwatchWarning(episode: nil, of: media(.completed, progress: 12), title: "Bocchi")?.contains("0/12") == true)
    }

    @Test(arguments: statuses) func pickingAStatusSendsOnlyThat(_ status: ALListStatus?) {
        let anime = media(status, progress: progress(status))
        for picked in ALListStatus.allCases {
            let change = ListProgress.afterPicking(picked, for: anime, today: today)
            #expect((change == nil) == (picked == status))
            guard let change else { continue }
            #expect(change.status == picked && change.score == nil && change.repeatCount == nil)
            #expect(change.progress == (picked == .completed ? 12 : nil))
        }
    }

    /// Unmarking an episode of a finished show and marking it again: the bug this suite is for.
    @Test func markingAgainDoesNotBringTheShowBack() throws {
        var anime = media(.completed, progress: 12)
        #expect(ListProgress.unwatchWarning(episode: 5, of: anime, title: "Bocchi") != nil)
        let unmarked = try #require(ListProgress.afterUnwatching(episode: 5, of: anime))
        anime.mediaListEntry?.status = unmarked.status
        anime.mediaListEntry?.progress = unmarked.progress
        let marked = try #require(ListProgress.afterWatching(episode: 5, of: anime))
        #expect(marked.status == .current && marked.progress == 5)   // hence the question, and Undo
    }

    @Test func whatTakesSomethingAway() {
        let entry = media(.completed, progress: 12).mediaListEntry
        typealias Change = AniListClient.EntryChange
        #expect(ListProgress.takesAway(Change(progress: 4), from: entry))
        #expect(ListProgress.takesAway(Change(status: .current), from: entry))
        #expect(ListProgress.takesAway(Change(score: 0), from: entry))
        #expect(ListProgress.takesAway(Change(completedAt: .from(today)), from: entry))
        #expect(!ListProgress.takesAway(Change(status: .completed, progress: 12), from: entry))
        #expect(!ListProgress.takesAway(Change(progress: 4), from: nil))
    }

    @Test func undoSendsEmptyDatesAsEmpty() throws {
        let change = AniListClient.EntryChange.restoring(ALListEntry(id: 9, status: .current, progress: 3))
        #expect(change.completedAt == ALFuzzyDate() && change.score == 0 && change.repeatCount == 0)
        let sent = try JSONEncoder.sorted.encode(GQLValue.date(change.completedAt))
        #expect(String(decoding: sent, as: UTF8.self) == #"{"day":null,"month":null,"year":null}"#)
    }
}

/// Shares `StubAniList` with the catalog's tests, so it runs inside their serialized suite.
extension CatalogCacheTests {
    private static func entryJSON(_ status: String, _ progress: Int, done: Bool) -> String {
        let date = done ? #"{"year":2022,"month":12,"day":24}"# : #"{"year":null,"month":null,"day":null}"#
        return #"{"id":70,"status":"\#(status)","progress":\#(progress),"repeat":0,"score":10,"completedAt":\#(date)}"#
    }

    /// Answers like AniList with one entry: a save sets what was sent, a lookup gives it back.
    private static func serve(_ entry: @escaping @Sendable (String) -> String) {
        StubAniList.reset { query in
            if query.contains("SaveMediaListEntry") { return #"{"data":{"SaveMediaListEntry":\#(entry(query))}}"# }
            return #"{"data":{"Media":{"id":7,"title":{"romaji":"Kessoku"},"episodes":12,"mediaListEntry":\#(entry(query))}}}"#
        }
    }

    @MainActor @Test func undoPutsTheEntryAndResumePointBack() async throws {
        let completed = Self.entryJSON("COMPLETED", 12, done: true), lowered = Self.entryJSON("CURRENT", 4, done: false)
        Self.serve { _ in completed }
        let catalog = makeCatalog(clock: TestClock())
        _ = try await catalog.media(7)
        let history = WatchHistory(url: nil)
        history.record("al:7:5", position: 300, duration: 1400)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let edits = ListEdits(catalog: catalog, history: history, undoManager: { undo })

        Self.serve { _ in lowered }
        undo.beginUndoGrouping()
        try await edits.perform("Mark as Unwatched", mediaId: 7) {
            history.setPlayed(false, "al:7:5")
            try await catalog.save(AniListClient.EntryChange(status: .current, progress: 4), mediaId: 7, by: .user)
        }
        undo.endUndoGrouping()
        #expect(catalog.cached(7)?.mediaListEntry?.progress == 4)
        #expect(undo.canUndo && undo.undoActionName == "Mark as Unwatched")

        // AniList still has the lowered entry when asked, and answers the save with what was sent.
        Self.serve { $0.contains("SaveMediaListEntry") && $0.contains("COMPLETED") && $0.contains("2022") ? completed : lowered }
        undo.undo()
        await edits.lastRestore?.value
        let entry = catalog.cached(7)?.mediaListEntry
        #expect(entry?.status == .completed && entry?.progress == 12 && entry?.completedAt?.year == 2022)
        #expect(history.entry("al:7:5")?.positionSeconds == 300)
        #expect(undo.canRedo)
    }

    @MainActor @Test func undoLeavesAnEntryThatChangedSince() async throws {
        let first = Self.entryJSON("CURRENT", 6, done: false), second = Self.entryJSON("CURRENT", 2, done: false)
        Self.serve { _ in first }
        let catalog = makeCatalog(clock: TestClock())
        _ = try await catalog.media(7)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let edits = ListEdits(catalog: catalog, history: WatchHistory(url: nil), undoManager: { undo })
        Self.serve { _ in second }
        undo.beginUndoGrouping()
        try await edits.perform("Mark as Unwatched", mediaId: 7) {
            try await catalog.save(AniListClient.EntryChange(progress: 2), mediaId: 7, by: .user)
        }
        undo.endUndoGrouping()

        let onSite = Self.entryJSON("CURRENT", 9, done: false)
        Self.serve { _ in onSite }
        let asked = StubAniList.count
        undo.undo()
        await edits.lastRestore?.value
        #expect(StubAniList.count == asked + 1)   // looked, and saved nothing
        #expect(catalog.cached(7)?.mediaListEntry?.progress == 9)
        AppState.shared.errorMessage = nil
    }

    @Test func watchingCannotLowerAnEntry() async throws {
        let completed = Self.entryJSON("COMPLETED", 12, done: true)
        Self.serve { _ in completed }
        let catalog = makeCatalog(clock: TestClock())
        _ = try await catalog.media(7)
        let asked = StubAniList.count
        await #expect(throws: ListChangeRefused.self) {
            try await catalog.save(AniListClient.EntryChange(status: .current, progress: 1), mediaId: 7, by: .watching)
        }
        #expect(StubAniList.count == asked)
    }
}
