//
//  SeasonTests.swift
//  BocchiPlayerTests
//
//  Telling one season of a show from the others: its name, its own banner from Kitsu, its own description.
//

import CoreGraphics
import Foundation
import ImageIO
import KitaCore
import Testing
import os
@testable import BocchiPlayer

@Suite struct SeasonNameTests {
    @Test(arguments: [
        ("Re:ZERO -Starting Life in Another World- Season 4", "Re:ZERO -Starting Life in Another World-", "Season 4"),
        ("Demon Slayer: Kimetsu no Yaiba Entertainment District Arc", "Demon Slayer: Kimetsu no Yaiba", "Entertainment District Arc"),
        ("HAIKYU!! TO THE TOP Part 2", "Haikyu!!", "TO THE TOP Part 2"),
        ("Assassination Classroom Second Season", "Assassination Classroom", "Season 2"),
        ("HAIKYU!! 2nd Season", "Haikyu!!", "Season 2"),
        ("Mob Psycho 100 II", "Mob Psycho 100", "Season 2"),
        ("KONOSUBA -God's blessing on this wonderful world! 2", "KONOSUBA – God’s blessing on this wonderful world!", "Season 2"),
        ("Code Geass: Lelouch of the Rebellion R2", "Code Geass: Lelouch of the Rebellion", "R2"),
        ("Tokyo Ghoul √A", "Tokyo Ghoul", "√A"),
        ("Solo Leveling Season 2 -Arise from the Shadow-", "Solo Leveling", "Season 2: Arise from the Shadow"),
        ("Ranma1/2 (2024) Season 3", "Ranma1/2", "Season 3"),
    ])
    func theTitleSaysWhichSeason(title: String, show: String, name: String) {
        #expect(SeasonName.of([title], show: show, number: 9) == name)
    }

    /// Titles that don't tell go by the TV season.
    @Test func otherwiseTheTVSeason() {
        #expect(SeasonName.of(["Kaguya-sama: Love is War?"], show: "Kaguya-sama: Love Is War", number: 2) == "Season 2")
        #expect(SeasonName.of(["OSHI NO KO", "[Oshi no Ko]"], show: "Oshi no Ko", number: 1) == "Season 1")
        // The first season's Japanese title has a subtitle.
        #expect(SeasonName.of(["Gate", "Gate: Jieitai Kanochi nite, Kaku Tatakaeri"], show: "Gate", number: 1) == "Season 1")
        // Not every "K…" is a season of "K".
        #expect(SeasonName.of(["Kakegurui"], show: "K", number: 1) == "Season 1")
        #expect(SeasonName.of(["Bleach"], show: "Bleach", number: nil) == nil)
    }

    /// A show of one season has none; a number in its title is part of its name.
    @Test func aShowOfOneSeasonHasNone() {
        #expect(SeasonName.of(["Zom 100: Bucket List of the Dead"], show: nil, number: 1) == nil)
        #expect(SeasonName.of(["Kaiju No. 8"], show: nil, number: 1) == nil)
        // TMDB doesn't have it yet.
        #expect(SeasonName.of(["Tensei Shitara Ken Deshita 3rd Season"], show: nil, number: nil) == "Season 3")
    }
}

/// Kitsu, answering from the test.
private final class StubKitsu: URLProtocol {
    struct State { var asked = 0; var banner: String? = "https://media.kitsu.app/1.png"; var width = 1920; var fails = false }
    nonisolated(unsafe) static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let isPicture = request.url?.host() == "media.kitsu.app"
        let state = Self.state.withLock { if !isPicture { $0.asked += 1 }; return $0 }
        let cover = state.banner.map { #"{"original":"\#($0)"}"# } ?? "null"
        let body = isPicture ? Self.picture(width: state.width)
            : Data(#"{"data":[],"included":[{"id":"9","type":"anime","attributes":{"coverImage":\#(cover)}}]}"#.utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: state.fails ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func picture(width: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        CGImageDestinationFinalize(file)
        return data as Data
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct KitsuTests {
    private let clock = TestClock()

    private func client(folder: URL? = nil) -> KitsuClient {
        StubKitsu.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubKitsu.self]
        return KitsuClient(session: URLSession(configuration: config), folder: folder, now: { [clock] in clock.now })
    }

    private var asked: Int { StubKitsu.state.withLock { $0.asked } }

    @Test func aBannerIsKept() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kitsu-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await client(folder: folder).banner(malID: 1) == "https://media.kitsu.app/1.png")
        // The next launch.
        let kitsu = client(folder: folder)
        #expect(await kitsu.banner(malID: 1) == "https://media.kitsu.app/1.png")
        #expect(asked == 0)
        await kitsu.clearCache()
        #expect(await kitsu.banner(malID: 1, .init(keptOnly: true)) == nil)
        #expect(await kitsu.banner(malID: 1) != nil)
        #expect(asked == 1)
    }

    @Test func aSmallBannerIsNone() async {
        let kitsu = client()
        StubKitsu.state.withLock { $0.width = 800 }
        #expect(await kitsu.banner(malID: 1) == nil)
    }

    /// A new season's banner comes later: asked for again the next day, not on every visit.
    @Test func aMissingBannerIsAskedForAgain() async {
        let kitsu = client()
        StubKitsu.state.withLock { $0.banner = nil }
        #expect(await kitsu.banner(malID: 1) == nil)
        #expect(await kitsu.banner(malID: 1) == nil)
        #expect(asked == 1)
        StubKitsu.state.withLock { $0.banner = "https://media.kitsu.app/2.png" }
        clock.advance(BocchiConstants.Cache.kitsuMissing + 60)
        #expect(await kitsu.banner(malID: 1, .init(prefersKept: true)) == "https://media.kitsu.app/2.png")
    }

    /// Down, it holds up one page and not every one after it, and what was kept still shows.
    @Test func whenKitsuIsDownPagesDoNotWaitForIt() async {
        let kitsu = client()
        #expect(await kitsu.banner(malID: 1) != nil)
        StubKitsu.state.withLock { $0.fails = true }
        clock.advance(BocchiConstants.Cache.kitsu + 60)
        #expect(await kitsu.banner(malID: 2) == nil)
        #expect(await kitsu.banner(malID: 3) == nil)
        #expect(await kitsu.banner(malID: 1) != nil)
        #expect(asked == 2)
        // That was no answer: asked again once the pause is over.
        StubKitsu.state.withLock { $0.fails = false }
        clock.advance(BocchiConstants.Cache.kitsuPause + 1)
        #expect(await kitsu.banner(malID: 2) != nil)
    }
}

@Suite struct SeasonDetailsTests {
    /// TMDB with everything in season 1, as it has Re:Zero.
    private func details(isShared: Bool, offset: Int, banner: String? = nil) throws -> TMDBDetails {
        var details = try TMDBTests.details()
        details.isShared = isShared
        details.episodeOffset = offset
        details.tvdbSeason = 4
        details.seasonBanner = banner
        return details
    }

    private func media(_ description: String?) -> ALMedia {
        var media = makeMedia(id: 142838, episodes: 2)
        media.title = ALTitle(romaji: "SPY×FAMILY 4", english: "SPY x FAMILY Season 4")
        media.description = description
        return media
    }

    private static let long = String(repeating: "Subaru searches for a way to save Rem. ", count: 4)

    @Test func aSeasonShowsItsOwnBannerAndSaysWhichItIs() throws {
        let tmdb = try details(isShared: true, offset: 12, banner: "https://media.kitsu.app/1.jpg")
        let item = AniListMapper.item(media(nil), language: .english, tmdb: tmdb)
        #expect(item.artwork[.backdrop] == "https://media.kitsu.app/1.jpg" && item.artwork[.logo] == "tmdb:logo:/logo-en.png")
        #expect(item.seasonName == "Season 4")
        let episodes = AniListMapper.episodes(media(nil), zip: nil, tmdb: tmdb, language: .english, history: .init(entries: [:]))
        // A number would make it S04E01 in lists, and the players' and sources' numbering isn't by it.
        #expect(episodes.first?.seasonName == "Season 4" && episodes.first?.seasonNumber == nil)
        #expect(episodes.first?.artwork[.thumb] == "tmdb:still:/e13.jpg")
        // Kitsu has none: the show's.
        #expect(try details(isShared: true, offset: 12).backdropToken == "tmdb:backdrop:/textless.jpg")
    }

    @Test func aniListsDescriptionComesFirst() throws {
        let later = try details(isShared: true, offset: 12), first = try details(isShared: true, offset: 0)
        #expect(AniListMapper.overview(media(Self.long), tmdb: later) == Self.long.trimmingCharacters(in: .whitespaces))
        // It says nothing: TMDB's of the same season, never that of the show's beginning.
        let short = "The fourth season of SPY×FAMILY.<br><br>(Source: \(Self.long))"
        #expect(AniListMapper.overview(media(short), tmdb: first) == "Season one.")
        #expect(AniListMapper.overview(media("The fourth season."), tmdb: later) == "The fourth season.")
        // Any is better than none.
        #expect(AniListMapper.overview(media(nil), tmdb: later) == "Season one.")
    }

    /// Only one season of several, and a series TMDB doesn't have, need a banner of their own.
    @Test func kitsuIsAskedOnlyForSeasons() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingRequests.self]
        let client = TMDBClient(token: "a.b", session: URLSession(configuration: config), folder: nil)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        func banner(_ media: ALMedia, _ place: TMDBPlacement?) async -> String? {
            await TMDBMetadata.details(for: media, mappings: nil, client: client, placement: { _ in place },
                                       banner: { _, _ in asked.withLock { $0 += 1 }; return "https://k/1.jpg" }, changed: { _ in })?.backdropToken
        }
        #expect(await banner(makeMedia(), TMDBPlacement(tvID: 1, season: 1, episodeOffset: 0, movieID: nil)) == nil)
        #expect(await banner(makeMedia(format: "MOVIE"), TMDBPlacement(tvID: nil, season: nil, episodeOffset: 0, movieID: 5)) == nil)
        #expect(asked.withLock { $0 } == 0)
        #expect(await banner(makeMedia(), TMDBPlacement(tvID: 1, season: 1, episodeOffset: 0, movieID: nil, isShared: true)) == "https://k/1.jpg")
        #expect(await banner(makeMedia(), nil) == "https://k/1.jpg")
    }
}

private final class FailingRequests: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
