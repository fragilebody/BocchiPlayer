//
//  TallPicturesTests.swift
//  BocchiPlayerTests
//
//  Which tall picture an anime gets on an iPhone, and that a failing service doesn't pass for "none".
//

import Foundation
import KitaCore
import os
import Testing
@testable import BocchiPlayer

@Suite(.serialized, .timeLimit(.minutes(1))) struct TallPicturesTests {
    private let clock = TestClock()
    private let only = TMDBPlacement(tvID: 7, season: 1, episodeOffset: 0, movieID: nil)
    private let newest = TMDBPlacement(tvID: 7, season: 2, episodeOffset: 0, movieID: nil, isShared: true, hasOlderSeason: true)
    private let older = TMDBPlacement(tvID: 7, season: 1, episodeOffset: 0, movieID: nil, isShared: true, hasNewerSeason: true)
    private let season = "/3/tv/7/season/2/images", show = "/3/tv/7/images"

    private func pictures(_ placed: TMDBPlacement?, _ answers: [String: String], backdrop: String? = nil) -> TallPictures {
        StubPictures.state.withLock { $0 = .init(answers: answers) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPictures.self]
        let session = URLSession(configuration: config), now = { @Sendable [clock] in clock.now }
        return TallPictures(tmdb: TMDBClient(token: "a.b", session: session, folder: nil, now: now), session: session, folder: nil,
                            placement: { _ in placed }, backdrop: { _, _, _ in backdrop }, now: now)
    }

    private func media(link: String? = nil, sequel: String? = nil, format: String = "TV") -> ALMedia {
        var media = makeMedia(id: 5, status: "FINISHED", episodes: 12)
        media.format = format
        media.relations = ALRelations(edges: sequel.map {
            [ALRelationEdge(relationType: "SEQUEL", node: ALMediaSummary(id: 6, format: "TV", status: $0))]
        } ?? [])
        media.externalLinks = link.map { [ALExternalLink(site: "Crunchyroll", url: "https://www.crunchyroll.com/series/\($0)/x")] }
        return media
    }

    private func posters(_ language: String?..., name: String) -> String {
        let all = language.enumerated().map { #"{"file_path":"/\#(name)\#($0.offset).jpg","iso_639_1":\#($0.element.map { "\"\($0)\"" } ?? "null")}"# }
        return #"{"posters":[\#(all.joined(separator: ","))]}"#
    }

    private func tmdb(_ name: String) -> String { "https://image.tmdb.org/t/p/w1280/\(name).jpg" }
    private let keyart = "/keyart/GT00383999-backdrop_tall"

    @Test func crunchyrollsGoesFirstForTheNewestSeason() async {
        let answers = [season: posters(nil, name: "season"), keyart: ""]
        let picture = TallPictures.crunchyroll("GT00383999", width: TallPictures.width)
        #expect(await pictures(newest, answers).address(for: media(link: "GT00383999")) == picture)
        #expect(await pictures(only, answers).address(for: media(link: "GT00383999")) == picture)
        // AniList's link lacks the id; our server knew it.
        let wide = "https://imgsrv.crunchyroll.com/cdn-cgi/image/width=2560/keyart/GT00383999-backdrop_wide"
        #expect(await pictures(newest, answers, backdrop: wide).address(for: media()) == picture)
        #expect(await pictures(newest, answers, backdrop: "https://x.nflxso.net/a.jpg").address(for: media()) == tmdb("season0"))
    }

    /// Crunchyroll's is mostly of the newest.
    @Test func anOlderSeasonHasTMDBs() async {
        let first = "/3/tv/7/season/1/images"
        let answers = [first: posters("en", nil, name: "first"), show: posters(nil, name: "show"), keyart: ""]
        #expect(await pictures(older, answers).address(for: media(link: "GT00383999", sequel: "FINISHED")) == tmdb("first1"))
        #expect(await pictures(older, [first: posters("en", name: "first"), show: posters(nil, name: "show")]).address(for: media(sequel: "FINISHED")) == tmdb("show0"))
    }

    /// A card doesn't know that the season after it is only announced.
    @Test func thePageDoesNotTakeTheCardsGuess() async {
        let between = TMDBPlacement(tvID: 7, season: 2, episodeOffset: 0, movieID: nil, isShared: true, hasNewerSeason: true, hasOlderSeason: true)
        let pictures = pictures(between, [season: posters(nil, name: "season"), keyart: ""])
        var card = media()
        card.relations = nil
        #expect(await pictures.address(for: card) == tmdb("season0"))
        let picture = TallPictures.crunchyroll("GT00383999", width: TallPictures.width)
        #expect(await pictures.address(for: media(link: "GT00383999", sequel: "NOT_YET_RELEASED")) == picture)
        // And the card has it from then on.
        #expect(await pictures.address(for: card) == picture)
    }

    /// What a page shows first stays, so it waits for the sequels where they matter.
    @Test func aCardOfOneOfSeveralSeasonsIsNotSettled() async {
        var card = media()
        card.relations = nil
        #expect(await pictures(only, [:]).isSettled(for: card))
        #expect(await !pictures(newest, [:]).isSettled(for: card))
        #expect(await !pictures(nil, [:]).isSettled(for: card))
        #expect(await pictures(newest, [:]).isSettled(for: media()))
    }

    @Test func aFilmHasItsOwnNotItsShows() async {
        let film = TMDBPlacement(tvID: nil, season: nil, episodeOffset: 0, movieID: 9)
        let pictures = pictures(film, ["/3/movie/9/images": posters(nil, name: "film"), keyart: ""])
        #expect(await pictures.address(for: media(link: "GT00383999", format: "MOVIE")) == tmdb("film0"))
    }

    @Test func withoutOneTheWidePictureIsUsed() async {
        let pictures = pictures(newest, [season: posters("en", name: "season"), show: posters(name: "show")])
        #expect(pictures.inMemory(5) == nil)
        #expect(await pictures.address(for: media()) == nil)
        #expect(pictures.inMemory(5) == .some(nil))
    }

    /// TMDB being down is asked again after the pause, not after a day.
    @Test func aFailureIsNotTakenForNone() async {
        let pictures = pictures(newest, [:])
        #expect(await pictures.address(for: media()) == nil)
        #expect(pictures.inMemory(5) == nil)
        StubPictures.state.withLock { $0.answers = [show: posters(nil, name: "show")] }
        clock.advance(BocchiConstants.Cache.picturePause + 1)
        #expect(await pictures.address(for: media()) == tmdb("show0"))
    }

    /// The show's may be another season's: the season's own is looked for again after a day.
    @Test func theShowsStandsInForTheSeasons() async {
        let pictures = pictures(newest, [show: posters(nil, name: "show")])
        #expect(await pictures.address(for: media()) == tmdb("show0"))
        StubPictures.state.withLock { $0.answers[season] = posters(nil, name: "season") }
        #expect(await pictures.address(for: media()) == tmdb("show0"))
        clock.advance(BocchiConstants.Cache.backdropMissing + 60)
        // The old one comes at once, the new one the next time.
        #expect(await pictures.address(for: media()) == tmdb("show0"))
        while await pictures.address(for: media()) != tmdb("season0") { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

/// Answers by path, or by the end of it; 404 for everything else.
private final class StubPictures: URLProtocol {
    struct State { var answers: [String: String] = [:] }
    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path() ?? ""
        let body = Self.state.withLock { $0.answers.first { path.hasSuffix($0.key) }?.value }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
