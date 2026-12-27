//
//  BackdropTests.swift
//  BocchiPlayerTests
//
//  What our server is asked for an anime's backdrop, how long answers are kept, and doing without the server.
//

import Foundation
import KitaCore
import os
import Testing
@testable import BocchiPlayer

@Suite(.serialized, .timeLimit(.minutes(1))) struct BackdropTests {
    private let clock = TestClock()
    private let show = TMDBPlacement(tvID: 7, season: 1, episodeOffset: 0, movieID: nil)
    private let newest = TMDBPlacement(tvID: 7, season: 1, episodeOffset: 12, movieID: nil, isShared: true, hasOlderSeason: true)
    private let older = TMDBPlacement(tvID: 7, season: 2, episodeOffset: 0, movieID: nil, isShared: true, hasNewerSeason: true, hasOlderSeason: true)
    private let first = TMDBPlacement(tvID: 7, season: 1, episodeOffset: 0, movieID: nil, isShared: true, hasNewerSeason: true)

    private func client(folder: URL? = nil) -> BackdropClient {
        StubServer.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubServer.self]
        return BackdropClient(server: "https://backdrops.test/find", session: URLSession(configuration: config), folder: folder,
                              kitsu: { id, _ in "https://media.kitsu.app/\(id).png" }, now: { [clock] in clock.now })
    }

    private var asked: [String] { StubServer.state.withLock { $0.asked } }

    /// An anime's page; a card without `links`.
    private func media(_ links: [String: String]? = [:], status: String = "FINISHED", sequel: String? = nil, format: String = "TV") -> ALMedia {
        var media = makeMedia(id: 5, status: status, episodes: 12)
        media.relations = links == nil ? nil : ALRelations(edges: sequel.map {
            [ALRelationEdge(relationType: "SEQUEL", node: ALMediaSummary(id: 6, format: format, status: $0))]
        } ?? [])
        media.idMal = 9
        media.externalLinks = links?.map { ALExternalLink(site: $0.key, url: $0.value) }
        return media
    }

    @Test func theServerIsToldTheSeasonAndTheIDs() {
        func query(_ media: ALMedia, _ placed: TMDBPlacement?) -> String { BackdropClient.Question(media, placed).query }
        #expect(query(media(), show) == "anilist=5&season=only&mal=9&tv=7")
        #expect(query(media(), newest) == "anilist=5&season=newest&mal=9&tv=7")
        #expect(query(media(sequel: "FINISHED"), older) == "anilist=5&season=older&mal=9&tv=7")
        // So new that the anime id list lacks it.
        #expect(query(media(), nil) == "anilist=5&season=newest&mal=9")
        let links = media(["Crunchyroll": "https://www.crunchyroll.com/series/GRGG9798R/re-zero", "Netflix": "https://www.netflix.com/title/80182123"])
        #expect(query(links, show) == "anilist=5&season=only&mal=9&tv=7&crunchyroll=GRGG9798R&netflix=80182123")
        // The old kind of link has no id.
        #expect(query(media(["Crunchyroll": "http://www.crunchyroll.com/steinsgate", "Twitter": "https://x.com/title/1"]), show) == "anilist=5&season=only&mal=9&tv=7")
    }

    /// The id list has seasons that are only announced, and lacks the newest.
    @Test func theNewestSeasonIsTheLastThatHasBegun() {
        func season(_ media: ALMedia, _ placed: TMDBPlacement?) -> BackdropClient.Question.Season { BackdropClient.Question(media, placed).season }
        #expect(season(media(sequel: "NOT_YET_RELEASED"), older) == .newest)
        #expect(season(media(status: "NOT_YET_RELEASED"), newest) == .older)
        #expect(season(media(sequel: "RELEASING"), newest) == .older)
        #expect(season(media(sequel: "RELEASING"), nil) == .older)
        #expect(season(media(sequel: "RELEASING"), show) == .only)
        // A film is no season, but one may come after it.
        #expect(season(media(sequel: "FINISHED", format: "MOVIE"), newest) == .newest)
        #expect(season(media(sequel: "FINISHED", format: "MOVIE"), first) == .older)
        // A card knows no sequels.
        #expect(season(media(nil), older) == .older && season(media(nil, status: "RELEASING"), older) == .newest)
    }

    /// The user's choice: TMDB's, and our server knows whether that is still the one it had when the season was over.
    @Test func withOneSeasonOutTMDBsGoesFirst() async {
        let backdrops = client()
        #expect(BackdropClient.Question.season(media(sequel: "NOT_YET_RELEASED"), first) == .only)
        #expect(BackdropClient.Question.season(media(status: "RELEASING"), first) == .only)
        #expect(BackdropClient.Question.season(media(sequel: "FINISHED"), first) == .older)
        // None saved: its current one.
        StubServer.state.withLock { $0.url = nil }
        #expect(await backdrops.backdrop(for: media(sequel: "NOT_YET_RELEASED"), placed: first) == nil)
        #expect(asked == ["anilist=5&season=only&mal=9&tv=7&saved=1"])
        // A card can't tell that the next season is only announced, and shows what the page does.
        #expect(await backdrops.backdrop(for: media(nil), placed: first) == nil)
        #expect(asked.count == 1)
        // Asked again after a day, which nothing waits for.
        let saved = "https://image.tmdb.org/t/p/original/a.jpg"
        StubServer.state.withLock { $0.url = saved }
        clock.advance(BocchiConstants.Cache.backdropMissing + 60)
        await confirmation { renewed in
            let (told, tell) = AsyncStream<Void>.makeStream()
            #expect(await backdrops.backdrop(for: media(nil), placed: first, .init(prefersKept: true) { tell.finish() }) == nil)
            for await _ in told {}
            renewed()
        }
        #expect(await backdrops.backdrop(for: media(nil), placed: first) == saved)
        #expect(asked.count == 2 && asked.allSatisfy { $0.hasSuffix("season=only&mal=9&tv=7&saved=1") })
        // The next season has begun.
        _ = await backdrops.backdrop(for: media(sequel: "RELEASING"), placed: first)
        #expect(asked.last == "anilist=5&season=older&mal=9&tv=7")
    }

    @Test func anAnswerIsKept() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backdrops-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await client(folder: folder).backdrop(for: media(), placed: show) == "https://img/1.jpg")
        let next = client(folder: folder)
        #expect(await next.backdrop(for: media(), placed: show, .init(keptOnly: true)) == "https://img/1.jpg")
        // From a list, without links: what the page found.
        #expect(await next.backdrop(for: media(nil), placed: show) == "https://img/1.jpg")
        #expect(asked.isEmpty)
        await next.clearCache()
        #expect(await next.backdrop(for: media(), placed: show) != nil)
        #expect(asked.count == 1)
    }

    /// The page knew that this is the newest season out, the card doesn't.
    @Test func aCardRenewsWhatThePageAsked() async {
        let backdrops = client()
        _ = await backdrops.backdrop(for: media(sequel: "NOT_YET_RELEASED"), placed: older)
        clock.advance(BocchiConstants.Cache.backdrop + 60)
        _ = await backdrops.backdrop(for: media(nil), placed: older)
        #expect(asked.count == 2 && asked.allSatisfy { $0.contains("season=newest") })
    }

    /// A new season makes this one an older one, whose picture is another.
    @Test func anotherQuestionIsAskedAgain() async {
        let backdrops = client()
        #expect(await backdrops.backdrop(for: media(), placed: newest) == "https://img/1.jpg")
        StubServer.state.withLock { $0.url = "https://img/2.jpg" }
        #expect(await backdrops.backdrop(for: media(), placed: newest) == "https://img/1.jpg")
        #expect(await backdrops.backdrop(for: media(sequel: "RELEASING"), placed: older) == "https://img/2.jpg")
    }

    /// The page shows the old one at once and hears of the new one.
    @Test func anOldAnswerIsRenewedBehindThePage() async {
        let backdrops = client()
        _ = await backdrops.backdrop(for: media(), placed: show)
        clock.advance(BocchiConstants.Cache.backdrop + 60)
        StubServer.state.withLock { $0.url = "https://img/2.jpg" }
        await confirmation { renewed in
            let (told, tell) = AsyncStream<Void>.makeStream()
            #expect(await backdrops.backdrop(for: media(), placed: show, .init(prefersKept: true) { tell.finish() }) == "https://img/1.jpg")
            for await _ in told {}
            renewed()
        }
        #expect(await backdrops.backdrop(for: media(), placed: show) == "https://img/2.jpg")
    }

    @Test func aStandInIsKeptOnlyShortly() async {
        let backdrops = client()
        StubServer.state.withLock { $0.isFinal = false }
        _ = await backdrops.backdrop(for: media(), placed: show)
        _ = await backdrops.backdrop(for: media(), placed: show)
        #expect(asked.count == 1)
        clock.advance(BocchiConstants.Cache.backdropStandIn + 60)
        _ = await backdrops.backdrop(for: media(), placed: show)
        #expect(asked.count == 2)
    }

    /// Down, or out of requests for the day: as before there was a server.
    @Test func withoutTheServerSeasonsHaveKitsus() async {
        let backdrops = client()
        StubServer.state.withLock { $0.status = 429 }
        #expect(await backdrops.backdrop(for: media(), placed: show) == nil)
        #expect(await backdrops.backdrop(for: media(), placed: older) == "https://media.kitsu.app/9.png")
        #expect(asked.count == 1)
        StubServer.state.withLock { $0.status = 200; $0.url = nil }
        clock.advance(BocchiConstants.Cache.picturePause + 1)
        // It answered that there is none: Kitsu was asked there.
        #expect(await backdrops.backdrop(for: media(), placed: older) == nil)
    }
}

private final class StubServer: URLProtocol {
    struct State { var url: String? = "https://img/1.jpg"; var isFinal = true; var status = 200; var asked: [String] = [] }
    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let query = request.url?.query() ?? ""
        let state = Self.state.withLock { $0.asked.append(query); return $0 }
        let body = #"{"url":\#(state.url.map { "\"\($0)\"" } ?? "null"),"from":null,"isFinal":\#(state.isFinal)}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: state.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
