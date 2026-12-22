//
//  CacheBehaviorTests.swift
//  BocchiPlayerTests
//
//  What kept answers do while the app is used: they show the newest list state, nobody waits for one that
//  is only being renewed, and an open page hears of what came in after it.
//

import Foundation
import KitaCore
import Testing
import os
@testable import BocchiPlayer

private let kessoku = #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"media":[{"id":7,"title":{"romaji":"Kessoku"}}],"airingSchedules":[{"id":1,"episode":3,"airingAt":1800000000,"media":{"id":7,"title":{"romaji":"Kessoku"}}}]}}}"#

extension CatalogCacheTests {
    private func signedIn(_ clock: TestClock, folder: URL? = nil) -> AnimeCatalog {
        let catalog = makeCatalog(clock: clock, folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        return catalog
    }

    /// Added from Home's Trending row: the mark appeared, and went away again when Home read its kept rows.
    @Test func keptSearchesShowTheNewestListState() async throws {
        StubAniList.reset { _ in kessoku }
        let clock = TestClock()
        let catalog = signedIn(clock)
        let search = ALSearch(sort: ["TRENDING_DESC"])
        #expect(try await catalog.search(search).media.first?.mediaListEntry == nil)
        clock.advance(60)
        catalog.update(7) { $0.mediaListEntry = ALListEntry(id: 70, status: .current, progress: 1) }

        #expect(try await catalog.search(search).media.first?.mediaListEntry?.status == .current)
        #expect(catalog.cachedSearch(search)?.first?.mediaListEntry?.status == .current)
        #expect(StubAniList.count == 1)
        // Taken off again.
        clock.advance(60)
        catalog.update(7) { $0.mediaListEntry = nil }
        #expect(catalog.cachedSearch(search)?.first?.mediaListEntry == nil)
    }

    @Test func aKeptScheduleShowsTheNewestListState() async throws {
        StubAniList.reset { _ in kessoku }
        let clock = TestClock()
        let catalog = signedIn(clock)
        let from = clock.now, to = clock.now.addingTimeInterval(7 * 86_400)
        #expect(try await catalog.schedule(from: from, to: to).first?.media.mediaListEntry == nil)
        clock.advance(60)
        catalog.update(7) { $0.mediaListEntry = ALListEntry(id: 70, status: .planning, progress: 0) }
        #expect(try await catalog.schedule(from: from, to: to).first?.media.mediaListEntry?.status == .planning)
        #expect(StubAniList.count == 1)
    }

    /// Home at the next launch is made of kept answers; its cards still open filled pages.
    @Test func keptAnswersFillPagesAfterARelaunch() async throws {
        StubAniList.reset { _ in kessoku }
        let clock = TestClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let search = ALSearch(sort: ["TRENDING_DESC"])
        _ = try await signedIn(clock, folder: folder).search(search)
        for _ in 0..<50 where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        let relaunched = signedIn(clock, folder: folder)
        #expect(relaunched.cachedSearch(search)?.count == 1)
        #expect(relaunched.inMemory(7)?.title.romaji == "Kessoku")
    }
}

extension AniZipFallbackTests {
    private struct Clock: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { value.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    }

    private var asked: Int { StubAniZip.asked.withLock { $0.count } }

    private func waitForRequests(_ count: Int) async throws {
        for _ in 0..<150 where asked < count { try await Task.sleep(for: .milliseconds(20)) }
        #expect(asked == count)
    }

    /// A day-old copy was waited on: up to a minute, when ani.zip hung.
    @Test func anOldCopyComesAtOnceAndIsRenewedInTheBackground() async throws {
        let clock = Clock()
        let zip = client(aniDB: 19859, now: { clock.now })
        _ = await zip.data(anilistId: 206814, malId: 63367)
        #expect(asked == 2)
        clock.advance(BocchiConstants.Cache.aniZip + 3600)
        StubAniZip.delay.withLock { $0 = 0.5 }
        defer { StubAniZip.delay.withLock { $0 = 0 } }
        let start = ContinuousClock.now
        #expect(await zip.data(anilistId: 206814, malId: 63367) != nil)
        #expect(ContinuousClock.now - start < .milliseconds(300))
        try await waitForRequests(4)
        // Renewed: nothing more to ask.
        try await Task.sleep(for: .milliseconds(700))
        _ = await zip.data(anilistId: 206814, malId: 63367)
        #expect(asked == 4)
    }

    @Test func havingNothingIsRememberedForAWhile() async throws {
        let clock = Clock()
        let zip = client(aniDB: nil, now: { clock.now })
        #expect(await zip.data(anilistId: 40404, malId: 40404) == nil)
        #expect(asked == 2)
        clock.advance(30 * 60)
        #expect(await zip.data(anilistId: 40404, malId: 40404) == nil)
        #expect(try await zip.answer(anilistId: 40404, malId: 40404) == nil)
        #expect(asked == 2)
        clock.advance(3600)
        #expect(await zip.data(anilistId: 40404, malId: 40404) == nil)
        try await waitForRequests(4)
    }

    /// An outage isn't "has nothing": it is asked again the next time.
    @Test func anOutageIsNotRemembered() async throws {
        let zip = client(aniDB: nil)
        #expect(await zip.data(anilistId: 50300, malId: nil) == nil)
        #expect(await zip.data(anilistId: 50300, malId: nil) == nil)
        #expect(asked == 2)
    }

    /// View ▸ Refresh on an anime's page.
    @Test func refreshingAsksAgainHoweverYoungTheCopy() async {
        let zip = client(aniDB: 19859)
        _ = await zip.data(anilistId: 206814, malId: 63367)
        _ = await zip.data(anilistId: 206814, malId: 63367, policy: .refresh)
        #expect(asked == 4)
    }

    /// A page that went on without ani.zip hears of its answer; nobody hears of one that was waited for,
    /// or that brings nothing new.
    @Test func anOpenPageHearsOfALateAnswer() async throws {
        let clock = Clock(), told = OSAllocatedUnfairLock(initialState: [Int]())
        let zip = client(aniDB: 19859, now: { clock.now }, changed: { id in told.withLock { $0.append(id) } })
        StubAniZip.delay.withLock { $0 = 0.3 }
        defer { StubAniZip.delay.withLock { $0 = 0 } }
        #expect(await zip.data(anilistId: 206814, malId: 63367, waitingAtMost: .milliseconds(50)) == nil)
        #expect(zip.inMemory(anilistId: 206814) == nil)
        for _ in 0..<100 where told.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(told.withLock { $0 } == [206814])
        #expect(asked == 2)

        clock.advance(BocchiConstants.Cache.aniZip * 2)
        #expect(await zip.data(anilistId: 206814, malId: 63367, waitingAtMost: .seconds(5)) != nil)
        try await waitForRequests(4)
        try await Task.sleep(for: .milliseconds(500))
        #expect(told.withLock { $0.count } == 1)
    }

    @Test func callersAtOnceShareOneAnswer() async throws {
        StubAniZip.delay.withLock { $0 = 0.2 }
        defer { StubAniZip.delay.withLock { $0 = 0 } }
        let zip = client(aniDB: 19859)
        async let page = zip.data(anilistId: 206814, malId: 63367)
        async let row = zip.data(anilistId: 206814, malId: 63367)
        let answers = await [page, row]
        #expect(answers.allSatisfy { $0?.episode(7) != nil })
        #expect(asked == 2)
    }
}

/// TMDB, answering from the test.
private final class StubTMDB: URLProtocol {
    struct State { var count = 0; var name = "One"; var seasonHangs = false }
    nonisolated(unsafe) static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (name, seasonHangs) = Self.state.withLock { $0.count += 1; return ($0.name, $0.seasonHangs) }
        if seasonHangs, request.url?.path().contains("/season/") == true {
            nonisolated(unsafe) let this = self
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                this.client?.urlProtocol(this, didFailWithError: URLError(.timedOut))
            }
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":1,"name":"\#(name)"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct TMDBCacheTests {
    private func client(_ clock: TestClock) -> TMDBClient {
        StubTMDB.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubTMDB.self]
        return TMDBClient(token: "a.b", session: URLSession(configuration: config), folder: nil, now: { clock.now })
    }

    private var asked: Int { StubTMDB.state.withLock { $0.count } }

    /// TMDB lets its answers be cached for hours: the app asked again, and macOS answered with the old one.
    @Test func macOSKeepsNoAnswersOfItsOwn() {
        #expect(TMDBClient.shared.session.configuration.urlCache == nil)
        #expect(AniZipClient.shared.session.configuration.urlCache == nil)
    }

    @Test func refreshingAsksAgain() async {
        let tmdb = client(TestClock())
        _ = await tmdb.show(1)
        _ = await tmdb.show(1)
        #expect(asked == 1)
        _ = await tmdb.show(1, .init(policy: .refresh))
        #expect(asked == 2)
    }

    /// The old copy is shown at once, and the page hears of the new one, if there is anything new.
    @Test func anOldCopyIsRenewedAndTheNewsPassedOn() async throws {
        let clock = TestClock(), tmdb = client(clock), told = OSAllocatedUnfairLock(initialState: 0)
        let use = TMDBClient.Use(prefersKept: true) { told.withLock { $0 += 1 } }
        #expect(await tmdb.show(1, use)?.name == "One")

        clock.advance(BocchiConstants.Cache.tmdb + 60)
        #expect(await tmdb.show(1, use)?.name == "One")
        for _ in 0..<100 where asked < 2 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(told.withLock { $0 } == 0)

        clock.advance(BocchiConstants.Cache.tmdb + 60)
        StubTMDB.state.withLock { $0.name = "Two" }
        #expect(await tmdb.show(1, use)?.name == "One")
        for _ in 0..<100 where told.withLock({ $0 == 0 }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(told.withLock { $0 } == 1)
        #expect(await tmdb.show(1, use)?.name == "Two")
        #expect(asked == 3)
    }

    /// TMDB answers for the series but hangs for the season. The page goes on without it and hears once of
    /// what did come; as it asks again then, a second notice would have it ask forever.
    @Test func aSeasonThatNeverComesDoesNotReloadThePageForever() async throws {
        let tmdb = client(TestClock()), told = OSAllocatedUnfairLock(initialState: 0)
        StubTMDB.state.withLock { $0.seasonHangs = true }
        let page = { @Sendable in
            await TMDBMetadata.details(for: makeMedia(), mappings: nil, client: tmdb,
                                       placement: { _ in TMDBPlacement(tvID: 1, season: 1, episodeOffset: 0, movieID: nil) },
                                       waitingAtMost: .milliseconds(100), changed: { _ in told.withLock { $0 += 1 } })
        }
        _ = await page()
        try await Task.sleep(for: .milliseconds(500))
        let first = told.withLock { $0 }
        #expect(first <= 1)
        // What is kept is shown when the wait is over, and it was no news.
        #expect(await page()?.show?.name == "One")
        try await Task.sleep(for: .milliseconds(500))
        #expect(told.withLock { $0 } == first)
    }
}

@Suite struct ShownFromCacheTests {
    private func episode(_ number: Int, still: String?) -> MediaItem {
        var item = MediaItem(id: "al:7:\(number)", title: "", kind: .episode, seriesId: "al:7", episodeNumber: number)
        item.artwork = [.thumb: still ?? "https://a.test/banner.jpg", .backdrop: "https://a.test/banner.jpg", .poster: "https://a.test/cover.jpg"]
        return item
    }

    /// Thirteen copies of one banner were kept for a show without episode pictures.
    @Test func episodesShareTheirAnimesArtwork() {
        let server = AnimeServer(catalog: makeCatalog(clock: TestClock()), history: WatchHistory(url: nil))
        let one = server.artworkSource(for: episode(1, still: nil), kind: .thumb)
        #expect(one == server.artworkSource(for: episode(2, still: nil), kind: .thumb))
        #expect(one == ArtworkSource(ownerId: "al:7", kind: .backdrop, tag: "https://a.test/banner.jpg"))
        #expect(server.artworkSource(for: episode(1, still: nil), kind: .poster).ownerId == "al:7")
        // Its own picture stays its own.
        let still = server.artworkSource(for: episode(3, still: "https://a.test/3.jpg"), kind: .thumb)
        #expect(still == ArtworkSource(ownerId: "al:7:3", kind: .thumb, tag: "https://a.test/3.jpg"))
        // Without a banner, the cover stands in.
        var bare = episode(4, still: nil)
        bare.artwork = [.poster: "https://a.test/cover.jpg"]
        #expect(server.artworkSource(for: bare, kind: .thumb) == ArtworkSource(ownerId: "al:7", kind: .poster, tag: "https://a.test/cover.jpg"))
    }

    /// The answer said "in 5 hours" four hours ago.
    @Test func theCountdownGoesByWhenTheEpisodeAirs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func label(_ seconds: Int) -> String? {
            AnimePosterCard.airingLabel(ALNextAiring(episode: 12, airingAt: 1_800_000_000 + seconds, timeUntilAiring: 5 * 3600), now: now)
        }
        #expect(label(3700) == "Ep 12 in 1h")
        #expect(label(3 * 86_400) == "Ep 12 in 3d")
        #expect(label(30) == "Ep 12 in 1m")
        #expect(label(-60) == nil)
        #expect(AnimePosterCard.airingLabel(nil, now: now) == nil)
    }
}
