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
import os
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

    @Test func undoSendsOnlyWhatDiffersAndEmptyDatesAsEmpty() throws {
        let before = ALListEntry(id: 9, status: .current, progress: 3, score: 7)
        let after = ALListEntry(id: 9, status: .completed, progress: 12, score: 7, completedAt: completedOn)
        let change = AniListClient.EntryChange.turning(after, into: before)
        #expect(change == AniListClient.EntryChange(status: .current, progress: 3, completedAt: ALFuzzyDate()))
        let sent = try JSONEncoder.sorted.encode(GQLValue.date(change.completedAt))
        #expect(String(decoding: sent, as: UTF8.self) == #"{"day":null,"month":null,"year":null}"#)
        #expect(AniListClient.EntryChange.turning(before, into: before).isEmpty)
    }
}

/// AniList with one anime (id 7, 12 episodes): it keeps the entry and changes it as it is told.
private final class FakeEntry: Sendable {
    private let entry: OSAllocatedUnfairLock<ALListEntry?>
    private let log = OSAllocatedUnfairLock(initialState: [String]())
    init(_ entry: ALListEntry?) { self.entry = OSAllocatedUnfairLock(initialState: entry) }

    var now: ALListEntry? { entry.withLock { $0 } }
    /// "save" and "delete", in order.
    var changes: [String] { log.withLock { $0 } }
    /// Changed on the site, or on another device.
    func set(_ change: @Sendable (inout ALListEntry?) -> Void) { entry.withLock { change(&$0) } }

    func serve() { StubAniList.reset { self.answer($0) } }

    private var json: String {
        now.map { String(decoding: try! JSONEncoder().encode($0), as: UTF8.self) } ?? "null"
    }
    private var media: String { #"{"id":7,"title":{"romaji":"Kessoku"},"status":"FINISHED","episodes":12,"mediaListEntry":\#(json)}"# }

    private func answer(_ body: String) -> String {
        let request = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let query = request?["query"] as? String ?? "", sent = request?["variables"] as? [String: Any] ?? [:]
        if query.contains("DeleteMediaListEntry") {
            log.withLock { $0.append("delete") }
            entry.withLock { $0 = nil }
            return #"{"data":{"DeleteMediaListEntry":{"deleted":true}}}"#
        }
        if query.contains("SaveMediaListEntry") {
            log.withLock { $0.append("save") }
            var new = now ?? ALListEntry(id: 70)
            if let status = sent["status"] as? String { new.status = ALListStatus(rawValue: status) }
            if let progress = sent["progress"] as? Int { new.progress = progress }
            if let count = sent["repeat"] as? Int { new.repeat = count }
            if let score = sent["score"] as? Double { new.score = score }
            func date(_ value: Any?) -> ALFuzzyDate? {
                (value as? [String: Any]).map { ALFuzzyDate(year: $0["year"] as? Int, month: $0["month"] as? Int, day: $0["day"] as? Int) }
            }
            if let started = date(sent["startedAt"]) { new.startedAt = started }
            if let completed = date(sent["completedAt"]) { new.completedAt = completed }
            let saved = new
            entry.withLock { $0 = saved }
            return #"{"data":{"SaveMediaListEntry":\#(json)}}"#
        }
        if query.contains("MediaListCollection") {
            let status = now?.status?.rawValue ?? "CURRENT"
            return #"{"data":{"MediaListCollection":{"lists":[{"status":"\#(status)","entries":[{"media":\#(media)}]}]}}}"#
        }
        return #"{"data":{"Media":\#(media)}}"#
    }
}

/// What a page and the menus use, on one catalog.
@MainActor private struct Setup {
    let anilist: FakeEntry
    let catalog = makeCatalog(clock: TestClock())
    let history = WatchHistory(url: nil)
    let undo = UndoManager()
    let edits: ListEdits
    let server: AnimeServer

    init(_ entry: ALListEntry?) {
        anilist = FakeEntry(entry)
        anilist.serve()
        catalog.viewer = ALViewer(id: 5, name: "kita")
        undo.groupsByEvent = false
        let undo = undo
        edits = ListEdits(catalog: catalog, history: history, undoManager: { undo })
        server = AnimeServer(catalog: catalog, history: history, edits: edits)
        server.restore(session: ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site,
                                              userId: "5", userName: "kita"), token: "t")
    }

    /// One change by the user, which is one step to undo.
    func step(_ body: () async throws -> Void) async rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try await body()
    }

    func undoLast() async {
        undo.undo()
        await edits.lastRestore?.value
    }

    /// Marks an episode the way the page does; the question, if there is one, is confirmed.
    /// - Returns: The question.
    @discardableResult
    func mark(_ episode: Int, played: Bool) async throws -> String? {
        let item = MediaItem(id: "al:7:\(episode)", title: "", kind: .episode, episodeNumber: episode)
        let hooks = edits.markingHooks
        let question = hooks.warning(item, played)
        let done = hooks.willMark(item, played)
        defer { done?() }
        try await server.setPlayed(played, itemId: item.id)
        return question
    }
}

private func watching(_ progress: Int, score: Double = 0) -> ALListEntry {
    ALListEntry(id: 70, status: .current, progress: progress, repeat: 0, score: score,
                startedAt: ALFuzzyDate(year: 2022, month: 10, day: 9))
}

/// Shares `StubAniList` with the catalog's tests, so it runs inside their serialized suite.
extension CatalogCacheTests {
    /// The same episode, further along: items with the same id count as equal, and Home left it as it was.
    @MainActor @Test func homeShowsHowFarTheSameEpisodeIsNow() async throws {
        let setup = Setup(ALListEntry(id: 70, status: .current, progress: 0))
        let feed = AnimeHomeFeed()
        setup.history.record("al:7:1", position: 300, duration: 1400)
        await feed.reloadEpisodeRows(server: setup.server)
        #expect(feed.continueWatching.map(\.resumePositionSeconds) == [300])
        setup.history.record("al:7:1", position: 900, duration: 1400)
        await feed.reloadEpisodeRows(server: setup.server)
        #expect(feed.continueWatching.map(\.resumePositionSeconds) == [900])
    }

    /// Home offers what the page does: also a watched episode of a show that is done, or still being watched.
    @MainActor @Test(arguments: [ALListStatus.completed, .current])
    func watchedEpisodesLeftPartwayAreInContinueWatching(status: ALListStatus) async throws {
        let setup = Setup(ALListEntry(id: 70, status: status, progress: 3, updatedAt: Int(Date().timeIntervalSince1970) + 60))
        setup.history.setPlayed(true, "al:7:1")
        setup.history.record("al:7:1", position: 600, duration: 1400)
        setup.history.record("al:7:2", position: 1390, duration: 1400)
        let items = try await setup.server.continueWatching(limit: 5)
        #expect(items.map(\.id) == ["al:7:1"])
        #expect(items.first?.isPlayed == true && items.first?.resumePositionSeconds == 600)
    }

    @MainActor @Test func markingTheWholeShowWatchedLeavesNothingToResume() async throws {
        let setup = Setup(watching(2))
        _ = try await setup.catalog.media(7)
        setup.history.record("al:7:3", position: 600, duration: 1400)
        setup.history.record("al:8:1", position: 600, duration: 1400)
        try await setup.server.setPlayed(true, itemId: "al:7")
        #expect(setup.history.inProgress(limit: 5).map(\.id) == ["al:8:1"])
    }

    @MainActor @Test func undoPutsTheEntryAndResumePointBack() async throws {
        var completed = watching(12, score: 10)
        completed.status = .completed
        completed.completedAt = completedOn
        let setup = Setup(completed)
        _ = try await setup.catalog.media(7)
        setup.history.record("al:7:5", position: 300, duration: 1400)

        var question: String?
        try await setup.step { question = try await setup.mark(5, played: false) }
        #expect(question != nil)
        #expect(setup.anilist.now?.status == .current && setup.anilist.now?.progress == 4)
        #expect(setup.history.entry("al:7:5")?.positionSeconds == 0)
        #expect(setup.undo.undoActionName == "Mark as Unwatched")

        await setup.undoLast()
        #expect(setup.anilist.now == completed)
        #expect(setup.catalog.cached(7)?.mediaListEntry == completed)
        #expect(setup.history.entry("al:7:5")?.positionSeconds == 300)

        setup.undo.redo()
        await setup.edits.lastRestore?.value
        #expect(setup.anilist.now?.status == .current && setup.anilist.now?.progress == 4)
    }

    /// Watched on another device since the page was kept: undoing the rating leaves that alone.
    @MainActor @Test func undoingARatingKeepsProgressMadeElsewhere() async throws {
        let setup = Setup(watching(5))
        _ = try await setup.catalog.media(7)
        setup.anilist.set { $0?.progress = 10 }

        try await setup.step { try await setup.edits.perform("Rating Change", mediaId: 7) { _ in .init(score: 8) } }
        #expect(setup.anilist.now?.score == 8 && setup.anilist.now?.progress == 10)
        // And watched on after rating, too.
        setup.anilist.set { $0?.progress = 11 }
        await setup.undoLast()
        #expect(setup.anilist.now?.score == 0 && setup.anilist.now?.progress == 11)
    }

    @MainActor @Test func aMarkThatChangesNothingCannotBeUndone() async throws {
        let setup = Setup(watching(5))
        _ = try await setup.catalog.media(7)
        setup.anilist.set { $0?.progress = 10 }
        try await setup.step { try await setup.mark(6, played: true) }
        #expect(setup.anilist.changes.isEmpty)
        #expect(setup.undo.undoActionName.isEmpty)
        #expect(setup.catalog.cached(7)?.mediaListEntry?.progress == 10)
    }

    /// An anime nothing is known about yet isn't one that is on no list: undoing must not delete it.
    @MainActor @Test func undoNeverDeletesAnEntryThatWasThere() async throws {
        let setup = Setup(watching(5, score: 9))
        #expect(setup.catalog.cached(7) == nil)
        try await setup.step { try await setup.mark(6, played: true) }
        #expect(setup.anilist.now?.progress == 6)
        await setup.undoLast()
        #expect(setup.anilist.now == watching(5, score: 9))
        #expect(setup.anilist.changes == ["save", "save"])
    }

    @MainActor @Test func undoTakesOffWhatTheChangePutOnTheList() async throws {
        let setup = Setup(nil)
        try await setup.step {
            try await setup.edits.perform("Status Change", mediaId: 7) { ListProgress.afterPicking(.planning, for: $0) }
        }
        #expect(setup.anilist.now?.status == .planning)
        await setup.undoLast()
        #expect(setup.anilist.now == nil)
    }

    /// Two changes made and undone without waiting: each undoes its own.
    @MainActor @Test func overlappingChangesUndoOneByOne() async throws {
        let setup = Setup(watching(5))
        _ = try await setup.catalog.media(7)
        StubAniList.state.withLock { $0.delay = 0.03 }
        let edits = setup.edits
        async let first: Void = edits.perform("Status Change", mediaId: 7) { ListProgress.afterPicking(.completed, for: $0) }
        async let second: Void = edits.perform("Rating Change", mediaId: 7) { _ in .init(score: 8) }
        // Both register in this one group; the second's step then only holds the rating.
        setup.undo.beginUndoGrouping()
        _ = try await (first, second)
        setup.undo.endUndoGrouping()
        #expect(setup.anilist.now?.status == .completed && setup.anilist.now?.score == 8)

        await setup.undoLast()   // both, one after the other
        #expect(setup.anilist.now?.status == .current && setup.anilist.now?.progress == 5 && setup.anilist.now?.score == 0)
        #expect(AppState.shared.errorMessage == nil)
    }

    @MainActor @Test func undoLeavesAValueThatChangedSince() async throws {
        let setup = Setup(watching(6))
        _ = try await setup.catalog.media(7)
        try await setup.step { try await setup.mark(3, played: false) }
        #expect(setup.anilist.now?.progress == 2)
        setup.anilist.set { $0?.progress = 9 }
        await setup.undoLast()
        #expect(setup.anilist.now?.progress == 9)
        #expect(AppState.shared.errorMessage != nil)
        AppState.shared.errorMessage = nil
    }

    @MainActor @Test func anUndoThatCannotReachAniListStays() async throws {
        let setup = Setup(watching(6))
        _ = try await setup.catalog.media(7)
        try await setup.step { try await setup.mark(6, played: false) }
        StubAniList.state.withLock { $0.status = 400; $0.body = { _ in "" } }
        // The step comes back in a group of its own.
        setup.undo.groupsByEvent = true
        await setup.undoLast()
        #expect(setup.anilist.now?.progress == 5)
        #expect(AppState.shared.errorMessage != nil)
        AppState.shared.errorMessage = nil
        setup.anilist.serve()
        #expect(setup.undo.canUndo)
        await setup.undoLast()
        #expect(setup.anilist.now?.progress == 6)
    }

    /// The page showed 5 watched, AniList has 10: unmarking the 5th would undo six, which nobody asked about.
    @MainActor @Test func unmarkingIsRefusedWhenThePageWasBehind() async throws {
        let setup = Setup(watching(5))
        _ = try await setup.catalog.media(7)
        setup.anilist.set { $0?.progress = 10 }
        setup.history.setPlayed(true, "al:7:5")
        await #expect(throws: ListChangeRefused.changedElsewhere) { try await setup.mark(5, played: false) }
        #expect(setup.anilist.changes.isEmpty)
        #expect(setup.history.entry("al:7:5")?.isPlayed == true)
        #expect(setup.catalog.cached(7)?.mediaListEntry?.progress == 10)   // the page shows it now
        AppState.shared.errorMessage = nil

        // Asked again with what AniList has, it goes through.
        var question: String?
        try await setup.step { question = try await setup.mark(5, played: false) }
        #expect(question != nil)
        #expect(setup.anilist.now?.progress == 4)
    }

    /// An "unwatched" that waited to be sent loses to a change made since, and still goes otherwise.
    @MainActor @Test func aWaitingUnmarkLosesToANewerChange() async throws {
        var entry = watching(12)
        entry.updatedAt = 1_000_000
        let setup = Setup(entry)
        await #expect(throws: ListChangeRefused.superseded) {
            try await setup.server.setPlayed(false, itemId: "al:7:5", waitingSince: Date(timeIntervalSince1970: 999_000))
        }
        #expect(setup.anilist.changes.isEmpty)
        try await setup.server.setPlayed(false, itemId: "al:7:5", waitingSince: Date(timeIntervalSince1970: 1_001_000))
        #expect(setup.anilist.now?.progress == 4)
    }

    @MainActor @Test func watchingCannotLowerAnEntry() async throws {
        let setup = Setup(watching(3))
        _ = try await setup.catalog.media(7)
        setup.anilist.set { $0?.progress = 8 }   // the kept copy says 3
        await #expect(throws: ListChangeRefused.takesAway) {
            try await setup.catalog.edit(7, by: .watching) { _ in .change(.init(progress: 4)) }
        }
        #expect(setup.anilist.now?.progress == 8)
        try await setup.server.setPlayed(true, itemId: "al:7:4")
        #expect(setup.anilist.changes.isEmpty)
    }

    /// Lists asked for before a change and answered after it don't bring the old state back.
    @MainActor @Test func aLateListAnswerDoesNotUndoAChange() async throws {
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let anilist = FakeEntry(watching(5))
        anilist.serve()
        StubAniList.state.withLock { $0.delay = 0.5 }
        let late = Task { try await catalog.lists() }
        for _ in 0..<200 where StubAniList.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(StubAniList.count == 1)
        StubAniList.state.withLock { $0.delay = 0 }
        clock.advance(1)
        try await catalog.edit(7, by: .user) { _ in .change(.init(status: .completed, progress: 12)) }

        let lists = try await late.value
        #expect(lists[.current]?.isEmpty != false)
        #expect(lists[.completed]?.first?.mediaListEntry?.progress == 12)
        #expect(catalog.cachedLists()?[.completed]?.first?.mediaListEntry?.progress == 12)
        #expect(catalog.cached(7)?.mediaListEntry?.status == .completed)
    }

    @MainActor @Test func anEditFromBeforeSwitchingAccountsStaysOutOfTheNewOne() async throws {
        let anilist = FakeEntry(watching(5))
        anilist.serve()
        // The account is switched before the answer comes, also when other tests hold up the main thread.
        StubAniList.state.withLock { $0.delay = 1 }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let edit = Task { try await catalog.edit(7, by: .user) { _ in .change(.init(progress: 6)) } }
        for _ in 0..<200 where StubAniList.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        catalog.viewer = ALViewer(id: 6, name: "ryo")
        await #expect(throws: ListChangeRefused.accountChanged) { try await edit.value }
        #expect(anilist.changes.isEmpty && catalog.cached(7) == nil)
    }
}
