//
//  TMDBTests.swift
//  BocchiPlayerTests
//
//  TMDB's answers, and how they are merged with AniList's and ani.zip's: TMDB first, field by field.
//

import Foundation
import Testing
import KitaCore
@testable import BocchiPlayer

@Suite struct TMDBTests {
    /// Shaped like `/3/tv/{id}?append_to_response=images,aggregate_credits`.
    static let showJSON = """
    {"id":120089,"name":"SPY x FAMILY","overview":"Master spy Twilight…","backdrop_path":"/plain.jpg",
     "seasons":[{"season_number":1,"overview":"Season one."}],
     "images":{"backdrops":[{"file_path":"/texted.jpg","iso_639_1":"en","vote_average":9},
                            {"file_path":"/textless.jpg","iso_639_1":null,"vote_average":5}],
               "logos":[{"file_path":"/logo-ja.png","iso_639_1":"ja","vote_average":8},
                        {"file_path":"/logo-en.png","iso_639_1":"en","vote_average":4}]},
     "aggregate_credits":{"cast":[{"id":2,"name":"Atsumi Tanezaki","profile_path":"/a.jpg","order":1,
                                   "roles":[{"character":"Anya Forger"}]},
                                  {"id":1,"name":"Takuya Eguchi","profile_path":null,"order":0,
                                   "roles":[{"character":"Loid Forger"}]}]}}
    """

    /// Shaped like `/3/tv/{id}/season/1`: the second cour starts at episode 13.
    static let seasonJSON = """
    {"season_number":1,"overview":"","episodes":[
      {"episode_number":13,"name":"Project Apple","overview":"A new mission.","still_path":"/e13.jpg","runtime":24,"air_date":"2022-10-01"},
      {"episode_number":14,"name":"Episode 14","overview":"","still_path":null,"runtime":null,"air_date":"2022-10-08"}]}
    """

    static func details() throws -> TMDBDetails {
        let show = try JSONDecoder().decode(TMDBShow.self, from: Data(showJSON.utf8))
        let season = try JSONDecoder().decode(TMDBSeason.self, from: Data(seasonJSON.utf8))
        return TMDBDetails(show: show, season: season, seasonNumber: 1, episodeOffset: 12)
    }

    @Test func picturesPreferTextlessBackdropsAndEnglishLogos() throws {
        let details = try Self.details()
        #expect(details.backdropToken == "tmdb:backdrop:/textless.jpg")
        #expect(details.logoToken == "tmdb:logo:/logo-en.png")
    }

    @Test func castComesInBillingOrderWithCharacters() throws {
        let people = try Self.details().people
        #expect(people.map(\.name) == ["Takuya Eguchi", "Atsumi Tanezaki"])
        #expect(people.first?.role == "Loid Forger")
        #expect(people.first?.imageToken == nil)
        #expect(people.last?.imageToken == "tmdb:profile:/a.jpg")
    }

    /// An empty season description falls back to the series' summary of that season.
    @Test func theDescriptionIsTheSeasonsElseTheSeries() throws {
        #expect(try Self.details().overview == "Season one.")
    }

    @Test func imageSizesFitTheKindAndTheWidthAsked() {
        #expect(TMDBImage.url(token: "tmdb:still:/e.jpg", pixelWidth: 400)?.absoluteString == "https://image.tmdb.org/t/p/original/e.jpg")
        #expect(TMDBImage.url(token: "tmdb:still:/e.jpg", pixelWidth: 200)?.absoluteString == "https://image.tmdb.org/t/p/w300/e.jpg")
        #expect(TMDBImage.url(token: "tmdb:backdrop:/b.jpg", pixelWidth: 1600)?.absoluteString == "https://image.tmdb.org/t/p/original/b.jpg")
        #expect(TMDBImage.url(token: "tmdb:backdrop:/b.jpg", pixelWidth: 800)?.absoluteString == "https://image.tmdb.org/t/p/w1280/b.jpg")
        #expect(TMDBImage.url(token: "https://s4.anilist.co/x.jpg", pixelWidth: 800) == nil)
        // ImageIO can't draw SVG; TMDB renders the same logo as PNG.
        #expect(TMDBImage.token("/l.svg", .logo) == "tmdb:logo:/l.png")
    }

    /// The long Read Access Token goes in the header, the short API Key in the query.
    @Test func eitherCredentialFromTMDBsSettingsWorks() {
        #expect(TMDBClient.isReadAccessToken("eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.c2ln"))
        #expect(!TMDBClient.isReadAccessToken("0123456789abcdef0123456789abcdef"))
    }

    @Test func placeholderEpisodeNamesDontCount() {
        #expect(TMDBEpisode(episode_number: 1, name: "Episode 9").meaningfulName == nil)
        #expect(TMDBEpisode(episode_number: 1, name: "第9話").meaningfulName == nil)
        #expect(TMDBEpisode(episode_number: 1, name: "City Scramble").meaningfulName == "City Scramble")
    }

    /// A season still airing is asked again within hours; one finished weeks ago is kept for days.
    @Test func airingSeasonsAreKeptForLessTime() throws {
        let season = try JSONDecoder().decode(TMDBSeason.self, from: Data(Self.seasonJSON.utf8))
        let lastAired = try #require(TMDBDate.parse("2022-10-08"))
        #expect(TMDBClient.maxAge(of: season, now: lastAired.addingTimeInterval(3 * 24 * 3600)) == BocchiConstants.Cache.tmdbAiringSeason)
        #expect(TMDBClient.maxAge(of: season, now: lastAired.addingTimeInterval(30 * 24 * 3600)) == BocchiConstants.Cache.tmdb)
    }

    /// A kept season without a real name for the episode being asked for (it came out since) is
    /// asked again within minutes, airing or not.
    @Test func aSeasonMissingTheNeededEpisodeIsAskedAgainSoon() throws {
        let season = try JSONDecoder().decode(TMDBSeason.self, from: Data(Self.seasonJSON.utf8))
        let later = try #require(TMDBDate.parse("2022-10-08")).addingTimeInterval(30 * 24 * 3600)
        let named = try #require(season.episodes?.first { $0.meaningfulName != nil }?.episode_number)
        let past = (season.episodes?.map(\.episode_number).max() ?? 0) + 1
        #expect(!TMDBClient.lacks(season, episode: nil))
        #expect(!TMDBClient.lacks(season, episode: named))
        #expect(TMDBClient.lacks(season, episode: past))
        #expect(TMDBClient.maxAge(of: season, now: later, needing: named) == BocchiConstants.Cache.tmdb)
        #expect(TMDBClient.maxAge(of: season, now: later, needing: past) == BocchiConstants.Cache.missingEpisodeRetry)
    }

    /// Episode 1 of the second cour is TMDB's episode 13. TMDB's fields come first; where TMDB has
    /// nothing (a placeholder title, no still or description), ani.zip's and AniList's are used.
    @Test func episodesTakeTMDBFirstThenAniZipThenAniList() throws {
        let media = makeMedia(id: 142838, episodes: 2)
        let zip = AniZipData(episodes: [
            "1": AniZipEpisode(title: ["en": "Ani.zip One"], overview: "ani.zip one", image: "https://zip/1.jpg"),
            "2": AniZipEpisode(title: ["en": "Ani.zip Two"], overview: "ani.zip two", image: "https://zip/2.jpg", runtime: 23),
        ])
        let episodes = AniListMapper.episodes(media, zip: zip, tmdb: try Self.details(), language: .romaji,
                                              history: WatchHistory.Snapshot(entries: [:]))
        #expect(episodes[0].title == "Project Apple")
        #expect(episodes[0].overview == "A new mission.")
        #expect(episodes[0].artwork[.thumb] == "tmdb:still:/e13.jpg")
        #expect(episodes[0].durationSeconds == 24 * 60)
        #expect(episodes[1].title == "Ani.zip Two")
        #expect(episodes[1].overview == "ani.zip two")
        #expect(episodes[1].artwork[.thumb] == "https://zip/2.jpg")
        #expect(episodes[1].durationSeconds == 23 * 60)
    }

    /// The show's title and poster stay AniList's; description, backdrop, logo and cast are TMDB's.
    @Test func theShowKeepsAniListsTitleAndTakesTMDBsPictures() throws {
        let item = AniListMapper.item(makeMedia(id: 142838), language: .romaji, tmdb: try Self.details())
        #expect(item.title == "Bocchi the Rock!")
        #expect(item.overview == "Season one.")
        #expect(item.artwork[.backdrop] == "tmdb:backdrop:/textless.jpg")
        #expect(item.artwork[.logo] == "tmdb:logo:/logo-en.png")
        #expect(item.people?.count == 2)
        #expect(item.providerIDs?["tmdb"] == "120089")
    }

    /// Without TMDB, everything is as before.
    @Test func withoutTMDBNothingChanges() {
        let item = AniListMapper.item(makeMedia(id: 1), language: .romaji)
        #expect(item.artwork[.logo] == nil)
        #expect(item.people?.isEmpty ?? true)
    }
}
