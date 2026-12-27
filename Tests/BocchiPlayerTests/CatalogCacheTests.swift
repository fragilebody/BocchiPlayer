//
//  CatalogCacheTests.swift
//  BocchiPlayerTests
//
//  AnimeCatalog's caching: kept answers are used while young, shared while being fetched, used
//  when AniList fails, and patched by the user's own changes.
//

import Foundation
import Testing
import os
@testable import BocchiPlayer

/// Answers AniList requests from the test, counting them.
final class StubAniList: URLProtocol {
    struct State {
        var count = 0
        var status = 200
        var delay: Double = 0
        var body: (String) -> String = { _ in "{}" }
    }
    nonisolated(unsafe) static let state = OSAllocatedUnfairLock(initialState: State())

    static var count: Int { state.withLock { $0.count } }

    static func reset(_ body: @escaping (String) -> String) {
        state.withLock { $0 = State(body: body) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let query = request.httpBodyStream.map(Self.read) ?? request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let (status, body, delay) = Self.state.withLock { s -> (Int, String, Double) in
            s.count += 1
            return (s.status, s.body(query), s.delay)
        }
        let respond = {
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond) } else { respond() }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> String {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A clock the test moves.
final class TestClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

private let pageAnswer = #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"media":[{"id":1,"title":{"romaji":"Bocchi"}}]}}}"#
private func listsAnswer(_ status: String) -> String {
    #"{"data":{"MediaListCollection":{"lists":[{"status":"\#(status)","entries":[{"media":{"id":7,"title":{"romaji":"Kessoku"},"mediaListEntry":{"id":70,"status":"\#(status)","progress":1}}}]}]}}}"#
}

/// Anime 7's page, on the given list with `progress`, or on none.
private func mediaAnswer(_ status: String? = nil, progress: Int = 0) -> String {
    let entry = status.map { #"{"id":70,"status":"\#($0)","progress":\#(progress)}"# } ?? "null"
    return #"{"data":{"Media":{"id":7,"title":{"romaji":"Kessoku"},"studios":{"nodes":[{"name":"CloverWorks"}]},"mediaListEntry":\#(entry)}}}"#
}

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
}

/// Disk writes are queued: waits until every file is there.
private func waitForFiles(_ names: String..., in folder: URL) async throws {
    for _ in 0..<100 where !names.allSatisfy({ FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
        try await Task.sleep(for: .milliseconds(20))
    }
}

func makeCatalog(clock: TestClock, folder: URL? = nil) -> AnimeCatalog {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubAniList.self]
    let client = AniListClient(session: URLSession(configuration: config),
                               limiter: AniListRateLimiter(capacity: 1000, window: .seconds(1), spacing: .zero))
    let folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
    return AnimeCatalog(client: client, aniZip: AniZipClient(session: URLSession(configuration: config), folder: nil),
                        folder: folder, now: { clock.now })
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct CatalogCacheTests {
    @Test func aSearchIsAskedOnceWhileItIsYoung() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        let search = ALSearch(sort: ["TRENDING_DESC"])
        _ = try await catalog.search(search)
        clock.advance(BocchiConstants.Cache.browse - 60)
        let again = try await catalog.search(search)
        #expect(again.media.first?.id == 1)
        #expect(StubAniList.count == 1)

        clock.advance(120)
        _ = try await catalog.search(search)
        #expect(StubAniList.count == 2)
    }

    /// The grid asks once per end reached, also while the first page is still being fetched.
    @Test @MainActor func moreAskedForWhileLoadingComesAfterwards() async throws {
        StubAniList.reset { query in
            let isSecond = query.replacingOccurrences(of: " ", with: "").contains(#""page":2"#)
            return #"{"data":{"Page":{"pageInfo":{"hasNextPage":\#(!isSecond)},"media":[{"id":\#(isSecond ? 2 : 1),"title":{"romaji":"Bocchi"}}]}}}"#
        }
        StubAniList.state.withLock { $0.delay = 0.2 }
        let model = AnimeSearchModel(catalog: makeCatalog(clock: TestClock()))
        let run = Task { await model.run(ALSearch(sort: ["SCORE_DESC"])) }
        while !model.isLoading { await Task.yield() }
        model.loadMore()
        await run.value
        #expect(model.results.map(\.id) == [1, 2])
        #expect(!model.isLoading)
    }

    /// Search come back to keeps its results only while asking again would find the same.
    @Test @MainActor func aSearchComeBackToIsAskedAgainWhenItMayHaveChanged() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        let model = AnimeSearchModel(catalog: catalog)
        let mine = ALSearch(sort: ["SCORE_DESC"]), other = ALSearch(sort: ["TRENDING_DESC"])
        #expect(!model.shows(mine))
        await model.run(mine)
        #expect(model.shows(mine) && !model.shows(other))

        // Another account's list entries.
        catalog.viewer = ALViewer(id: 5, name: "kita")
        #expect(!model.shows(mine))
        await model.run(mine)
        #expect(model.shows(mine))
        clock.advance(BocchiConstants.Cache.browse + 1)
        #expect(!model.shows(mine))
        await model.run(mine)
        #expect(model.shows(mine))

        // Given up while on its way: neither its answer nor its failure takes the place of what is asked for now.
        for status in [200, 400] {
            StubAniList.state.withLock { $0.delay = 0.3; $0.status = status }
            let abandoned = Task { await model.run(ALSearch(sort: ["TITLE_\(status)"])) }
            while !model.isLoading { await Task.yield() }
            #expect(!model.shows(mine))
            await model.run(mine)
            await abandoned.value
            #expect(model.shows(mine))
        }
    }

    @Test func refreshAlwaysAsks() async throws {
        StubAniList.reset { _ in pageAnswer }
        let catalog = makeCatalog(clock: TestClock())
        let search = ALSearch(sort: ["POPULARITY_DESC"])
        _ = try await catalog.search(search)
        _ = try await catalog.search(search, policy: .refresh)
        #expect(StubAniList.count == 2)
    }

    @Test func callersAtOnceShareOneRequest() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        StubAniList.state.withLock { $0.delay = 0.3 }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        async let a = catalog.lists()
        async let b = catalog.lists()
        let (first, second) = try await (a, b)
        #expect(first[.current]?.first?.id == 7)
        #expect(second[.current]?.first?.id == 7)
        #expect(StubAniList.count == 1)
    }

    @Test func aFailureFallsBackToTheKeptAnswer() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        let search = ALSearch(sort: ["SCORE_DESC"])
        _ = try await catalog.search(search)
        clock.advance(BocchiConstants.Cache.browse * 2)
        StubAniList.state.withLock { $0.status = 400; $0.body = { _ in "" } }
        let kept = try await catalog.search(search)
        #expect(kept.media.first?.id == 1)
        #expect(StubAniList.count == 2)
    }

    @Test func keptAnswersSurviveARelaunch() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        let search = ALSearch(sort: ["FAVOURITES_DESC"])
        _ = try await makeCatalog(clock: clock, folder: folder).search(search)
        // Disk writes are queued; wait for the file.
        for _ in 0..<50 where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        let relaunched = makeCatalog(clock: clock, folder: folder)
        _ = try await relaunched.search(search)
        #expect(StubAniList.count == 1)
    }

    @Test func aFileFromBeforeDatesReadsAsOld() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = #"{"PLANNING":[{"id":3,"title":{"romaji":"Old"}}]}"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("lists-5.json"))
        let catalog = makeCatalog(clock: TestClock(), folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        #expect(catalog.cachedLists()?[.planning]?.first?.id == 3)
        let lists = try await catalog.lists()
        #expect(lists[.current]?.first?.id == 7)
        #expect(StubAniList.count == 1)
    }

    @Test func aSavedChangeMovesTheEntryBetweenKeptLists() async throws {
        StubAniList.reset { query in
            query.contains("SaveMediaListEntry")
                ? #"{"data":{"SaveMediaListEntry":{"id":70,"status":"COMPLETED","progress":12}}}"#
                : query.contains("MediaListCollection") ? listsAnswer("CURRENT") : mediaAnswer("CURRENT", progress: 1)
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.lists()
        try await catalog.edit(7, by: .user) { _ in .change(AniListClient.EntryChange(status: .completed, progress: 12)) }
        let kept = try #require(catalog.cachedLists())
        #expect(kept[.current]?.isEmpty == true)
        #expect(kept[.completed]?.first?.mediaListEntry?.progress == 12)
        // Still young: no second lists request.
        _ = try await catalog.lists()
        #expect(StubAniList.count == 3)   // the lists, then the entry and its change
    }

    /// The last episode is out and AniList has no date for another: Next Up lacked it.
    @Test func listsKnowTheLastEpisodeWithoutADateForTheNext() async throws {
        let ago = Int(Date().timeIntervalSince1970) - 3600
        func entry(_ id: Int, _ rest: String) -> String { #"{"media":{"id":\#(id),"title":{"romaji":"Kessoku"},\#(rest)}}"# }
        let watched = [entry(7, #""status":"RELEASING""#), entry(8, #""status":"RELEASING","episodes":208"#), entry(9, #""status":"FINISHED","episodes":12"#),
                       entry(10, #""status":"RELEASING","nextAiringEpisode":{"episode":4,"airingAt":\#(ago + 7200)}"#)]
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        StubAniList.reset { query in
            asked.withLock { $0.append(query) }
            return query.contains("airingSchedules")
                ? #"{"data":{"a7":{"airingSchedules":[{"episode":12,"airingAt":\#(ago)}]},"a8":{"airingSchedules":[{"episode":160,"airingAt":\#(ago)}]}}}"#
                : #"{"data":{"MediaListCollection":{"lists":[{"status":"CURRENT","entries":[\#(watched.joined(separator: ","))]}, {"status":"PLANNING","entries":[\#(entry(11, #""status":"RELEASING""#))]}]}}}"#
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 1, name: "Bocchi")
        let lists = try await catalog.lists()
        #expect(lists[.current]?.map(\.playableEpisodeCount) == [12, 160, 12, 3])
        #expect(asked.withLock { $0.count } == 2)
        #expect(asked.withLock { $0.last }.map { $0.contains("a7:") && $0.contains("a8:") && !$0.contains("a9:") && !$0.contains("a10:") && !$0.contains("a11:") } == true)
    }

    /// The lists are a few hours old.
    @Test func anEpisodeThatCameOutSinceCounts() {
        let now = Int(Date().timeIntervalSince1970)
        #expect(makeMedia(status: "RELEASING", episodes: nil, next: ALNextAiring(episode: 12, airingAt: now - 60)).playableEpisodeCount == 12)
        #expect(makeMedia(status: "RELEASING", episodes: nil, next: ALNextAiring(episode: 12, airingAt: now + 60)).playableEpisodeCount == 11)
    }

    @Test func aPageIsAskedAgainOnceItsEpisodeHasAired() async throws {
        let clock = TestClock()
        let airs = Int(clock.now.timeIntervalSince1970) + 600
        StubAniList.reset { _ in #"{"data":{"Media":{"id":9,"title":{"romaji":"Airing"},"nextAiringEpisode":{"episode":4,"airingAt":\#(airs)}}}}"# }
        let catalog = makeCatalog(clock: clock)
        _ = try await catalog.media(9)
        _ = try await catalog.media(9)
        #expect(StubAniList.count == 1)
        clock.advance(700)
        _ = try await catalog.media(9)
        #expect(StubAniList.count == 2)
    }

    // MARK: - Whose list state, and which answer's

    @Test func aGuestsPageIsNotUsedAfterSigningIn() async throws {
        StubAniList.reset { _ in mediaAnswer() }
        let folder = temporaryFolder()
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock, folder: folder)
        #expect(try await catalog.media(7).mediaListEntry == nil)
        try await waitForFiles("media-0-7.json", in: folder)

        StubAniList.state.withLock { $0.body = { _ in mediaAnswer("COMPLETED", progress: 12) } }
        catalog.viewer = ALViewer(id: 5, name: "kita")
        #expect(catalog.cached(7) == nil)
        #expect(try await catalog.media(7).mediaListEntry?.progress == 12)

        try await waitForFiles("media-5-7.json", in: folder)
        let relaunched = makeCatalog(clock: clock, folder: folder)
        relaunched.viewer = ALViewer(id: 5, name: "kita")
        #expect(relaunched.cached(7)?.mediaListEntry?.status == .completed)
    }

    @Test func anAnswerFromBeforeSigningInIsDropped() async throws {
        StubAniList.reset { _ in mediaAnswer() }
        StubAniList.state.withLock { $0.delay = 0.3 }
        let folder = temporaryFolder()
        let catalog = makeCatalog(clock: TestClock(), folder: folder)
        let late = Task { try await catalog.media(7) }
        for _ in 0..<100 where StubAniList.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        catalog.viewer = ALViewer(id: 5, name: "kita")
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(catalog.cached(7) == nil)
    }

    @Test func pagesKeptWithoutTheirAccountAreRemoved() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = ["media-7.json", "schedule-499375-499543.json", "media-5-7.json", "schedule-5-499375-499543.json", "lists-5.json"]
        for name in names { try Data("{}".utf8).write(to: folder.appendingPathComponent(name)) }
        _ = makeCatalog(clock: TestClock(), folder: folder)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == Set(names.suffix(3)))
    }

    @Test func newerListsUpdateAnOlderPage() async throws {
        StubAniList.reset { query in
            query.contains("MediaListCollection") ? listsAnswer("CURRENT") : mediaAnswer("PLANNING")
        }
        let folder = temporaryFolder()
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock, folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.media(7)
        clock.advance(60)
        _ = try await catalog.lists()
        let page = try await catalog.media(7)
        #expect(page.mediaListEntry?.status == .current)
        #expect(page.studios?.nodes?.first?.name == "CloverWorks")

        // After a relaunch both come from disk, the page still as it was kept.
        try await waitForFiles("media-5-7.json", "lists-5.json", in: folder)
        let relaunched = makeCatalog(clock: clock, folder: folder)
        relaunched.viewer = ALViewer(id: 5, name: "kita")
        #expect(relaunched.cached(7)?.mediaListEntry?.status == .current)
        #expect(try await relaunched.media(7).studios?.nodes?.first?.name == "CloverWorks")
        #expect(StubAniList.count == 2)
    }

    @Test func olderListsLeaveANewerPageAlone() async throws {
        StubAniList.reset { query in
            query.contains("MediaListCollection") ? listsAnswer("CURRENT") : mediaAnswer("COMPLETED", progress: 12)
        }
        let folder = temporaryFolder()
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock, folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.lists()
        clock.advance(60)
        #expect(try await catalog.media(7).mediaListEntry?.status == .completed)

        try await waitForFiles("media-5-7.json", "lists-5.json", in: folder)
        let relaunched = makeCatalog(clock: clock, folder: folder)
        relaunched.viewer = ALViewer(id: 5, name: "kita")
        #expect(relaunched.cached(7)?.mediaListEntry?.status == .completed)
    }

    @Test func aPageIsAskedAgainWhenTheListsNoLongerHaveIt() async throws {
        StubAniList.reset { query in
            query.contains("MediaListCollection") ? #"{"data":{"MediaListCollection":{"lists":[]}}}"# : mediaAnswer("CURRENT", progress: 3)
        }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.media(7)
        clock.advance(60)
        _ = try await catalog.lists()
        clock.advance(60)
        StubAniList.state.withLock { $0.body = { _ in mediaAnswer() } }
        #expect(try await catalog.media(7).mediaListEntry == nil)
        #expect(StubAniList.count == 3)
        // Its new page is newer than the lists: not asked again.
        _ = try await catalog.media(7)
        #expect(StubAniList.count == 3)
    }

    @Test func aSavedChangeOutlivesARelaunch() async throws {
        StubAniList.reset { query in
            if query.contains("SaveMediaListEntry") { return #"{"data":{"SaveMediaListEntry":{"id":70,"status":"COMPLETED","progress":12}}}"# }
            return query.contains("MediaListCollection") ? listsAnswer("CURRENT") : mediaAnswer("CURRENT", progress: 1)
        }
        let folder = temporaryFolder()
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock, folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.media(7)
        clock.advance(60)
        _ = try await catalog.lists()
        try await catalog.edit(7, by: .user) { _ in .change(AniListClient.EntryChange(status: .completed, progress: 12)) }
        func relaunch() -> AnimeCatalog {
            let catalog = makeCatalog(clock: clock, folder: folder)
            catalog.viewer = ALViewer(id: 5, name: "kita")
            return catalog
        }
        // Written in the background, which can take a while when the Mac is busy.
        var relaunched = relaunch()
        for _ in 0..<100 where relaunched.cached(7)?.mediaListEntry?.progress != 12 {
            try await Task.sleep(for: .milliseconds(50))
            relaunched = relaunch()
        }
        #expect(relaunched.cached(7)?.mediaListEntry?.progress == 12)
        #expect(relaunched.cached(7)?.studios?.nodes?.first?.name == "CloverWorks")
    }

    @Test func theAccountIsKnownAtLaunchAndForgottenOnSigningOut() async throws {
        let folder = temporaryFolder()
        let clock = TestClock()
        let picture = "https://example.com/kita.png"
        let catalog = makeCatalog(clock: clock, folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita", avatar: .init(large: picture))
        // Signing in hands the session to the server, which knows only the id and name.
        catalog.restoreViewer(id: 5, name: "kita")
        #expect(catalog.viewer?.avatar?.large == picture)
        // Clearing the cache isn't signing out.
        catalog.clearCache()
        try await waitForFiles("viewer-5.json", in: folder)

        let relaunched = makeCatalog(clock: clock, folder: folder)
        relaunched.restoreViewer(id: 5, name: "kita")
        #expect(relaunched.viewer?.avatar?.large == picture)

        relaunched.forgetAccount()
        #expect(relaunched.viewer == nil)
        relaunched.restoreViewer(id: 5, name: "kita")
        #expect(relaunched.viewer?.avatar == nil)
    }

    // MARK: - The sidebar's lists (here for the shared AniList stub)

    @Test @MainActor func watchlistCountsFollowAStatusChange() async throws {
        StubAniList.reset { query in
            query.contains("SaveMediaListEntry")
                ? #"{"data":{"SaveMediaListEntry":{"id":70,"status":"COMPLETED","progress":12}}}"#
                : query.contains("MediaListCollection") ? listsAnswer("CURRENT") : mediaAnswer("CURRENT", progress: 1)
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        #expect(model.counts.isEmpty)

        await model.load(refreshToken: 0)
        #expect(model.counts[.current] == 1)
        #expect(!model.isLoading)

        try await catalog.edit(7, by: .user) { _ in .change(AniListClient.EntryChange(status: .completed, progress: 12)) }
        model.applyKept()
        #expect(model.counts[.current] == 0)
        #expect(model.counts[.completed] == 1)
        #expect(model.lists[.completed]?.first?.id == 7)
    }

    @Test @MainActor func watchlistAsksAgainOnlyWhenRefreshed() async throws {
        StubAniList.reset { _ in listsAnswer("PLANNING") }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        await model.load(refreshToken: 0)
        await model.load(refreshToken: 0)
        #expect(StubAniList.count == 1)
        await model.load(refreshToken: 1)
        #expect(StubAniList.count == 2)
    }

    @Test @MainActor func watchlistIsEmptiedOnSigningOut() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        await model.load(refreshToken: 0)
        #expect(model.counts[.current] == 1)

        catalog.viewer = nil
        await model.load(refreshToken: 0)
        #expect(model.lists.isEmpty)
        #expect(model.counts.isEmpty)
    }
}
