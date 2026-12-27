//
//  TallPicturesTests.swift
//  BocchiPlayerTests
//
//  Which tall picture an anime gets on an iPhone, and that a failing service doesn't pass for "none".
//

import CoreGraphics
import Foundation
import ImageIO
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

    private func pictures(_ placed: TMDBPlacement?, _ answers: [String: String], backdrop: String? = nil, server: Bool = false) -> TallPictures {
        StubPictures.state.withLock { $0 = .init(answers: answers) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPictures.self]
        let session = URLSession(configuration: config), now = { @Sendable [clock] in clock.now }
        return TallPictures(tmdb: TMDBClient(token: "a.b", session: session, folder: nil, now: now), session: session,
                            server: TallPictureServer(address: server ? URL(string: "https://a.b/bocchi/poster") : nil, session: session), folder: nil,
                            placement: { _ in placed }, backdrop: { _, _, _ in backdrop },
                            look: { Float(String(decoding: $0, as: UTF8.self)).map { [$0] } }, now: now)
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

    /// TMDB has all seasons in one: the poster that looks like the cover is of this season. Here pictures are a number.
    @Test func anOlderSeasonHasThePosterLikeItsCover() async {
        var media = media(link: "GT00383999", sequel: "FINISHED")
        media.coverImage = ALCoverImage(extraLarge: "https://a.b/large/5.jpg", large: "https://a.b/medium/5.jpg")
        let first = "/3/tv/7/season/1/images"
        var answers = [show: posters(nil, nil, "en", name: "show"), first: posters(nil, name: "first"), keyart: "", "/medium/5.jpg": "5",
                       "/w154/show0.jpg": "9", "/w154/show1.jpg": "5.3", "/w154/show2.jpg": "5", "/w154/first0.jpg": "5.5"]
        #expect(await pictures(older, answers).address(for: media) == tmdb("show1"))
        // None is like it: its own cover, not another season's.
        answers["/medium/5.jpg"] = "1"
        #expect(await pictures(older, answers).address(for: media) == "https://a.b/large/5.jpg")
        // The newest has Crunchyroll's, else its own too.
        answers["/medium/5.jpg"] = "9.1"
        media.relations = ALRelations(edges: [])
        #expect(await pictures(newest, answers).address(for: media) == TallPictures.crunchyroll("GT00383999", width: TallPictures.width))
        answers[keyart] = nil
        #expect(await pictures(newest, answers).address(for: media) == tmdb("show0"))
    }

    // MARK: - Our server

    private func reply(_ url: String?, from: String? = "tmdb", compare: Bool = false, isFinal: Bool = true) -> String {
        #"{"url":\#(url.map { "\"\($0)\"" } ?? "null"),"from":\#(from.map { "\"\($0)\"" } ?? "null"),"isFinal":\#(isFinal)\#(compare ? #","compare":true"# : "")}"#
    }

    private var requests: [StubPictures.Sent] { StubPictures.state.withLock { $0.sent } }

    @Test func theServersAnswerIsTheOnlyOneNeeded() async {
        for (placed, media) in [(older, media(sequel: "FINISHED")), (newest, media(link: "GT00383999")), (only, media()),
                                (TMDBPlacement(tvID: nil, season: nil, episodeOffset: 0, movieID: 9), media(format: "MOVIE"))] {
            #expect(await pictures(placed, ["/bocchi/poster": reply(tmdb("known"))], server: true).address(for: media) == tmdb("known"))
            #expect(requests.count == 1)
        }
        // An older season never has Crunchyroll's: it isn't told of it.
        _ = await pictures(older, ["/bocchi/poster": reply(tmdb("known"))], server: true).address(for: media(link: "GT00383999", sequel: "FINISHED"))
        #expect(requests.first?.address == "https://a.b/bocchi/poster?anilist=5&season=older&shared=1&tv=7&tvseason=1")
        _ = await pictures(newest, ["/bocchi/poster": reply(tmdb("known"))], server: true).address(for: media(link: "GT00383999"))
        #expect(requests.first?.address == "https://a.b/bocchi/poster?anilist=5&crunchyroll=GT00383999&season=newest&shared=1&tv=7&tvseason=2")
        // Nothing but a web address becomes a picture.
        #expect(await pictures(only, ["/bocchi/poster": reply("file:///etc/hosts")], server: true).address(for: media()) == nil)
    }

    /// The first app to open a season compares, and says what it found.
    @Test func theServerLearnsWhichPosterItIs() async throws {
        var media = media(sequel: "FINISHED")
        media.coverImage = ALCoverImage(extraLarge: "https://a.b/large/5.jpg", large: "https://a.b/medium/5.jpg")
        var answers = ["/bocchi/poster": reply(nil, from: nil, compare: true), show: posters(nil, nil, name: "show"), "/medium/5.jpg": "5",
                       "/w154/show0.jpg": "9", "/w154/show1.jpg": "5.3"]
        #expect(await pictures(older, answers, server: true).address(for: media) == tmdb("show1"))
        #expect(await told() == #"{"anilist":"5","path":"\/show1.jpg","tv":"7","tvSeason":"1"}"#)
        answers["/medium/5.jpg"] = "1"
        #expect(await pictures(older, answers, server: true).address(for: media) == "https://a.b/large/5.jpg")
        #expect(await told() == #"{"anilist":"5","path":null,"tv":"7","tvSeason":"1"}"#)
        // Nobody compares again.
        answers["/bocchi/poster"] = reply(nil, from: "cover")
        #expect(await pictures(older, answers, server: true).address(for: media) == "https://a.b/large/5.jpg")
        #expect(requests.count == 1)
        // A poster is missing that could have been it: that isn't "none".
        answers["/bocchi/poster"] = reply(nil, from: nil, compare: true)
        answers["/w154/show1.jpg"] = nil
        #expect(await pictures(older, answers, server: true).address(for: media) == "https://a.b/large/5.jpg")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!requests.contains { $0.body != nil })
    }

    private func told() async -> String? {
        for _ in 0..<200 {
            if let body = requests.compactMap(\.body).first {
                // Its order isn't the same each time.
                return (try? JSONSerialization.jsonObject(with: body)).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
                    .map { String(decoding: $0, as: UTF8.self) }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    @Test func withoutTheServerTheAppLooksItself() async {
        let pictures = pictures(newest, [season: posters(nil, name: "season")], server: true)
        #expect(await pictures.address(for: media()) == tmdb("season0"))
    }

    /// Only where the picture that comes has the same artwork, and once that is sure.
    @Test func onlyAnOlderSeasonStartsWithItsCover() async {
        var old = media(sequel: "FINISHED")
        #expect(await !pictures(older, [:]).startsWithCover(old))
        old.coverImage = ALCoverImage(extraLarge: "https://a.b/large/5.jpg")
        #expect(await pictures(older, [:]).startsWithCover(old))
        #expect(await !pictures(only, [:]).startsWithCover(old))
        var card = old
        card.relations = nil
        #expect(await !pictures(older, [:]).startsWithCover(card))
        // The season after it is only announced: it has Crunchyroll's.
        old.relations = media(sequel: "NOT_YET_RELEASED").relations
        #expect(await !pictures(older, [:]).startsWithCover(old))
        old.coverImage?.extraLarge = "https://a.b/large/default.jpg"
        old.relations = media(sequel: "FINISHED").relations
        #expect(await !pictures(older, [:]).startsWithCover(old))
    }

    /// A poster that couldn't be loaded may be the one: looked for again after a day, not a week.
    @Test func aCoverStandsInWhilePostersAreMissing() async {
        var media = media(sequel: "FINISHED")
        media.coverImage = ALCoverImage(extraLarge: "https://a.b/large/5.jpg", large: "https://a.b/medium/5.jpg")
        let pictures = pictures(older, [show: posters(nil, nil, name: "show"), "/medium/5.jpg": "5", "/w154/show0.jpg": "9"])
        #expect(await pictures.address(for: media) == "https://a.b/large/5.jpg")
        StubPictures.state.withLock { $0.answers["/w154/show1.jpg"] = "5" }
        clock.advance(BocchiConstants.Cache.backdropMissing + 60)
        _ = await pictures.address(for: media)
        while await pictures.address(for: media) != tmdb("show1") { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// The real comparison: the same artwork cut and scaled differently, and another.
    @Test func theSameArtworkLooksAlike() throws {
        let one = try #require(SeasonPosters.look(picture(0.9, height: 300))), same = try #require(SeasonPosters.look(picture(0.9, height: 285)))
        let other = try #require(SeasonPosters.look(picture(0.1, height: 300)))
        #expect(SeasonPosters.distance(one, same) < SeasonPosters.limit)
        #expect(SeasonPosters.distance(one, other) > SeasonPosters.limit)
    }

    /// Vision on Swift's own threads stopped for good with this many, and everything else with it.
    @Test func manyPostersDoNotStopEverything() async throws {
        let cover = try picture(0.9, height: 285), other = try picture(0.1, height: 300)
        var pictures = Dictionary(uniqueKeysWithValues: (0..<100).map { ("/w154/\($0).jpg", other) })
        pictures["/w154/70.jpg"] = try picture(0.9, height: 300)
        pictures["/cover.jpg"] = cover
        StubPictures.state.withLock { [pictures] in $0 = .init(pictures: pictures) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPictures.self]
        let posters = SeasonPosters(session: URLSession(configuration: config))
        let all = (0..<100).map { "/\($0).jpg" }
        // The page and its card at once.
        async let card = posters.match("https://a.b/cover.jpg", among: all)
        #expect(try await posters.match("https://a.b/cover.jpg", among: all) == "/70.jpg")
        #expect(try await card == "/70.jpg")
        // Without it, all of them are looked at.
        StubPictures.state.withLock { $0.pictures["/w154/70.jpg"] = other }
        posters.clear()
        #expect(try await posters.match("https://a.b/cover.jpg", among: all) == nil)
    }

    private func picture(_ hue: CGFloat, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 200, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for index in 0..<12 {
            context.setFillColor(CGColor(red: hue, green: CGFloat(index) / 12, blue: 1 - hue, alpha: 1))
            let side = CGFloat(20 + index * 9)
            hue > 0.5 ? context.fillEllipse(in: CGRect(x: CGFloat(index * 15), y: CGFloat(index * 22), width: side, height: side))
                : context.fill(CGRect(x: 0, y: CGFloat(index * 25), width: 200, height: 12))
        }
        let data = NSMutableData()
        let file = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
        CGImageDestinationFinalize(file)
        return data as Data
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
    struct Sent { var address: String; var body: Data? }
    struct State { var answers: [String: String] = [:]; var pictures: [String: Data] = [:]; var sent: [Sent] = [] }
    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path() ?? ""
        let sent = Sent(address: request.url?.absoluteString ?? "", body: request.httpBodyStream.map(Self.read))
        let body = Self.state.withLock { state in
            state.sent.append(sent)
            return state.pictures.first { path.hasSuffix($0.key) }?.value ?? state.answers.first { path.hasSuffix($0.key) }.map { Data($0.value.utf8) }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), part = [UInt8](repeating: 0, count: 1024)
        while case let count = stream.read(&part, maxLength: part.count), count > 0 { data.append(contentsOf: part.prefix(count)) }
        return data
    }
    override func stopLoading() {}
}
