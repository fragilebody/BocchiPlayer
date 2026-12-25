//
//  AniListTests.swift
//  BocchiPlayerTests
//

import Foundation
import Testing
import KitaCore
@testable import BocchiPlayer

func makeMedia(id: Int = 1, format: String = "TV", status: String = "FINISHED", episodes: Int? = 12,
               entry: ALListEntry? = nil, next: ALNextAiring? = nil) -> ALMedia {
    ALMedia(id: id, idMal: 100 + id,
            title: ALTitle(romaji: "Bocchi the Rock!", english: "BOCCHI THE ROCK!", native: "ぼっち・ざ・ろっく！", userPreferred: "Bocchi the Rock!"),
            format: format, status: status, episodes: episodes, duration: 24, nextAiringEpisode: next, mediaListEntry: entry)
}

private func entry(_ status: ALListStatus?, progress: Int, repeatCount: Int = 0, started: Bool = true) -> ALListEntry {
    ALListEntry(id: 9, status: status, progress: progress, repeat: repeatCount,
                startedAt: started ? ALFuzzyDate(year: 2026, month: 1, day: 1) : nil)
}

@Suite struct ListProgressTests {
    @Test func watchingTheNextEpisodeMovesProgressForward() {
        let change = ListProgress.afterWatching(episode: 4, of: makeMedia(entry: entry(.current, progress: 3)))
        #expect(change?.status == .current)
        #expect(change?.progress == 4)
        #expect(change?.startedAt == nil)
    }

    @Test func anEarlierEpisodeChangesNothing() {
        #expect(ListProgress.afterWatching(episode: 2, of: makeMedia(entry: entry(.current, progress: 5))) == nil)
        #expect(ListProgress.afterWatching(episode: 5, of: makeMedia(entry: entry(.current, progress: 5))) == nil)
    }

    @Test func theLastEpisodeCompletes() {
        let change = ListProgress.afterWatching(episode: 12, of: makeMedia(entry: entry(.current, progress: 11)))
        #expect(change?.status == .completed)
        #expect(change?.progress == 12)
        #expect(change?.completedAt != nil)
    }

    @Test func finishingARewatchCountsOnceMore() {
        let change = ListProgress.afterWatching(episode: 12, of: makeMedia(entry: entry(.repeating, progress: 11, repeatCount: 2)))
        #expect(change?.status == .completed)
        #expect(change?.repeatCount == 3)
    }

    @Test func anUnreleasedShowIsNotCompletedEarly() {
        let upcoming = makeMedia(status: "NOT_YET_RELEASED", episodes: 12, entry: entry(.current, progress: 11))
        #expect(ListProgress.afterWatching(episode: 12, of: upcoming)?.status == .current)
    }

    @Test func aNewEntryStartsToday() {
        let change = ListProgress.afterWatching(episode: 1, of: makeMedia(entry: nil))
        #expect(change?.status == .current)
        #expect(change?.startedAt != nil)
    }

    @Test func anEpisodePastTheEndIsIgnored() {
        #expect(ListProgress.afterWatching(episode: 13, of: makeMedia(entry: entry(.current, progress: 3))) == nil)
    }

    @Test func aMovieCompletesInOne() {
        let change = ListProgress.afterWatching(episode: 1, of: makeMedia(format: "MOVIE", episodes: 1, entry: nil))
        #expect(change?.status == .completed)
    }

    @Test func unwatchingGoesBackToTheEpisodeBefore() {
        #expect(ListProgress.afterUnwatching(episode: 4, of: makeMedia(entry: entry(.current, progress: 6)))?.progress == 3)
        #expect(ListProgress.afterUnwatching(episode: 8, of: makeMedia(entry: entry(.current, progress: 6))) == nil)
        #expect(ListProgress.afterUnwatching(episode: 12, of: makeMedia(entry: entry(.completed, progress: 12)))?.status == .current)
    }
}

@Suite struct AniListMapperTests {
    @Test func idsRoundTrip() {
        #expect(AnimeID("al:21") == .media(21))
        #expect(AnimeID("al:21:1100") == .episode(21, 1100))
        #expect(AnimeID("bt|0|magnet:?xt") == nil)
        #expect(AnimeID.episode(5, 3).string == "al:5:3")
        #expect(DirectTorrentID(DirectTorrentID(magnet: "magnet:?xt=urn:btih:ab|c", fileIndex: 2).id)?.fileIndex == 2)
        #expect(DirectTorrentID(magnet: "magnet:?xt=urn:btih:ab&dn=Big+Buck%20Bunny%2B").title == "Big Buck Bunny+")
    }

    @Test func aSeriesBecomesAnItem() {
        let item = AniListMapper.item(makeMedia(entry: entry(.current, progress: 4)), language: .english)
        #expect(item.id == "al:1")
        #expect(item.kind == .series)
        #expect(item.title == "BOCCHI THE ROCK!")
        #expect(item.unplayedCount == 8)
        #expect(item.providerIDs?["mal"] == "101")
        #expect(item.providerIDs?["anilist"] == "1")
    }

    @Test func onlyAiredEpisodesAreListed() {
        let airing = makeMedia(status: "RELEASING", episodes: 12, entry: entry(.current, progress: 2), next: ALNextAiring(episode: 5))
        let episodes = AniListMapper.episodes(airing, zip: nil, language: .romaji, history: WatchHistory.Snapshot(entries: [:]))
        #expect(episodes.map(\.episodeNumber) == [1, 2, 3, 4])
        #expect(episodes.map(\.isPlayed) == [true, true, false, false])
        #expect(episodes.allSatisfy { $0.seriesId == "al:1" && $0.kind == .episode })
    }

    @Test func episodesCarryTheirTVDBNumbersAndTheSeriesItsTVIDs() throws {
        // ani.zip for a second cour: AniList's episode 1 is TVDB S01E13.
        let zip = try JSONDecoder().decode(AniZipData.self, from: Data(#"""
        {"episodes":{"1":{"episode":"1","episodeNumber":13,"seasonNumber":1},"2":{"episode":"2"}},
         "mappings":{"thetvdb_id":405920,"themoviedb_id":120089,"imdb_id":"tt13706018"}}
        """#.utf8))
        let episodes = AniListMapper.episodes(makeMedia(), zip: zip, language: .romaji, history: WatchHistory.Snapshot(entries: [:]))
        #expect(episodes[0].providerIDs?[SegmentLookupKey.tvdbSeason] == "1")
        #expect(episodes[0].providerIDs?[SegmentLookupKey.tvdbEpisode] == "13")
        #expect(episodes[1].providerIDs?[SegmentLookupKey.tvdbSeason] == nil)
        let series = AniListMapper.item(makeMedia(), language: .romaji, mappings: zip.mappings)
        #expect(series.providerIDs?["tvdb"] == "405920")
        #expect(series.providerIDs?["tmdb"] == "120089")
        #expect(series.providerIDs?["imdb"] == "tt13706018")
        #expect(series.providerIDs?["anilist"] == "1")
    }

    @Test func resumePointsComeFromTheHistory() {
        let history = WatchHistory(url: nil)
        history.record("al:1:2", position: 300, duration: 1400)
        let episodes = AniListMapper.episodes(makeMedia(), zip: nil, language: .romaji, history: history.snapshot)
        #expect(episodes[1].resumePositionSeconds == 300)
        history.record("al:1:2", position: 1300, duration: 1400)
        #expect(history.entry("al:1:2")?.isPlayed == true)
        #expect(history.entry("al:1:2")?.positionSeconds == 0)
    }

    @Test func descriptionsLoseTheirHTML() {
        var m = makeMedia()
        m.description = "Hitori <i>Gotoh</i> is shy.<br><br><br>She plays guitar &amp; more."
        #expect(m.plainDescription == "Hitori Gotoh is shy.\n\nShe plays guitar & more.")
    }

    @Test func streamingTitlesAreCleaned() {
        #expect(AniListMapper.episodeNumber(inStreamingTitle: "Episode 5 - Flowers") == 5)
        #expect(AniListMapper.cleanStreamingTitle("Episode 5 - Flowers") == "Flowers")
    }
}

@Suite struct AniListPlumbingTests {
    @Test func searchVariablesLeaveOutWhatIsUnset() throws {
        var search = ALSearch(search: "frieren", sort: ["SEARCH_MATCH"])
        search.isAdult = false
        let json = try #require(String(data: JSONEncoder.sorted.encode(search.variables), encoding: .utf8))
        #expect(json == #"{"isAdult":false,"search":"frieren","sort":["SEARCH_MATCH"]}"#)
    }

    @Test func theTokenComesFromTheRedirect() {
        let url = URL(string: "bocchiplayer://auth#access_token=abc.def&token_type=Bearer&expires_in=31536000")!
        #expect(AniListAuth.token(from: url) == "abc.def")
        #expect(AniListAuth.token(from: URL(string: "bocchiplayer://auth#error=denied")!) == nil)
    }

    @Test func titleDistanceFindsTheClosest() {
        #expect(TitleDistance.distance("kitten", "sitting") == 3)
        #expect(TitleDistance.best("bocchi the rock", among: ["Bocchi the Rock!", "Kessoku Band"]) == 1)
    }

    @Test func aniZipNullTitlesDecode() throws {
        let json = #"{"episodes":{"1":{"episodeNumber":1,"title":{"en":null,"x-jat":"Inago"},"runtime":24}},"mappings":{"anidb_id":5,"themoviedb_id":"209867"}}"#
        let data = try JSONDecoder().decode(AniZipData.self, from: Data(json.utf8))
        #expect(data.episode(1)?.bestTitle == "Inago")
        #expect(data.mappings?.themoviedb_id?.value == "209867")
    }

    @Test func scoreFormatBoundsNormalizationAndFormatting() {
        #expect(ALScoreFormat.point100.maxValue == 100)
        #expect(ALScoreFormat.point100.step == 1)
        #expect(ALScoreFormat.point100.isSlider == true)
        #expect(ALScoreFormat.point100.normalized(84.6) == 85)
        #expect(ALScoreFormat.point100.normalized(150) == 100)
        #expect(ALScoreFormat.point100.normalized(-5) == 0)
        #expect(ALScoreFormat.point100.formatted(75) == "75")

        #expect(ALScoreFormat.point10Decimal.maxValue == 10)
        #expect(ALScoreFormat.point10Decimal.step == 0.1)
        #expect(ALScoreFormat.point10Decimal.isSlider == true)
        #expect(ALScoreFormat.point10Decimal.normalized(7.54) == 7.5)
        #expect(ALScoreFormat.point10Decimal.formatted(7.5) == "7.5")

        #expect(ALScoreFormat.point10.maxValue == 10)
        #expect(ALScoreFormat.point10.step == 1)
        #expect(ALScoreFormat.point10.isSlider == true)
        #expect(ALScoreFormat.point10.normalized(7.4) == 7)
        #expect(ALScoreFormat.point10.formatted(7) == "7")

        #expect(ALScoreFormat.point5.maxValue == 5)
        #expect(ALScoreFormat.point5.isSlider == false)
        #expect(ALScoreFormat.point5.normalized(6) == 5)
        #expect(ALScoreFormat.point5.formatted(4) == "4/5")

        #expect(ALScoreFormat.point3.maxValue == 3)
        #expect(ALScoreFormat.point3.isSlider == false)
        #expect(ALScoreFormat.point3.normalized(4) == 3)
        #expect(ALScoreFormat.point3.formatted(3) == "")
    }

    @Test func viewerScoreFormatDecodesAndFallsBackSafely() throws {
        let hundred = try JSONDecoder().decode(ALViewer.self, from: Data(#"""
        {"id":1,"name":"bocchi","mediaListOptions":{"scoreFormat":"POINT_100"}}
        """#.utf8))
        #expect(hundred.mediaListOptions?.format == .point100)

        let smiley = try JSONDecoder().decode(ALViewer.self, from: Data(#"""
        {"id":2,"name":"kita","mediaListOptions":{"scoreFormat":"POINT_3"}}
        """#.utf8))
        #expect(smiley.mediaListOptions?.format == .point3)

        let unknown = try JSONDecoder().decode(ALViewer.self, from: Data(#"""
        {"id":3,"name":"ryo","mediaListOptions":{"scoreFormat":"FUTURE_SCALE"}}
        """#.utf8))
        #expect(unknown.mediaListOptions?.format == .point10)
    }

    @Test func rateLimiterSpacesRequests() async throws {
        let limiter = AniListRateLimiter(capacity: 3, window: .seconds(60), spacing: .milliseconds(50))
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<3 { try await limiter.acquire() }
        #expect(clock.now - start >= .milliseconds(100))
    }
}

@Suite struct LaunchFallbackTests {
    @Test func nothingSavedSignsInAsGuest() {
        #expect(AppLaunch.fallback(saved: nil) == .guest)
        #expect(AppLaunch.fallback(saved: AnimeServer.guestSession) == .guest)
    }

    @Test func aSavedAccountIsKept() {
        let account = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: "5", userName: "kita")
        #expect(AppLaunch.fallback(saved: account) == .guestKeepingAccount)
    }
}

@MainActor @Suite struct GuestCheckTests {
    @Test func theOfflineLayerIsLookedThrough() throws {
        let server = AnimeServer()
        server.restore(session: ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: "5", userName: "kita"),
                       token: "t")
        #expect(AppState.isGuest(server) == false)
        let store = try OfflineStore()
        let wrapped = CachingMediaServer(base: server, store: store, gate: ReachabilityGate())
        #expect(AppState.isGuest(wrapped) == false)
        #expect(AppState.isGuest(nil) == true)
    }
}
