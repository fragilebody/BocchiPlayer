//
//  ResolverTests.swift
//  BocchiPlayerTests
//

import Foundation
import Testing
import TorrentKit
@testable import BocchiPlayer

private func result(_ title: String, hash: String, seeders: Int, type: String? = nil, accuracy: String? = nil,
                    size: Int64 = 1, date: Date? = nil) -> TorrentResult {
    TorrentResult(title: title, link: "", hash: hash, seeders: seeders, size: size, date: date, accuracy: accuracy, type: type)
}

private let japanese = SourcePreferences(resolution: "1080", audioLanguage: "jpn", releaseGroups: [], autoSelect: true)

@Suite struct TorrentRankerTests {
    @Test func duplicatesMergeKeepingTheMoreAccurate() {
        let merged = TorrentRanker.dedupe([
            result("low", hash: "AA", seeders: 5, accuracy: "low"),
            result("high", hash: "aa", seeders: 3, accuracy: "high", size: 100),
            result("fake", hash: "bb", seeders: 40_000),
        ])
        #expect(merged.count == 2)
        #expect(merged[0].title == "high")
        #expect(merged[0].seeders == 5)
        #expect(merged[1].seeders == 0)
    }

    @Test func hashesComeFromMagnetsWhenMissing() {
        let magnet = "magnet:?xt=urn:btih:\(String(repeating: "C", count: 40))&dn=x"
        let merged = TorrentRanker.dedupe([TorrentResult(title: "x", link: magnet, hash: "", seeders: 1)])
        #expect(merged.first?.hash == String(repeating: "c", count: 40))
        // Base32 info-hashes too.
        #expect(TorrentRanker.infoHash(fromMagnet: "magnet:?xt=urn:btih:\(String(repeating: "A", count: 32))") == String(repeating: "0", count: 40))
    }

    @Test func aMadeMagnetEscapesTheTitle() {
        let hash = String(repeating: "c", count: 40)
        let result = TorrentResult(title: "Show & Friends + 1 = #2 ぼっち", link: "https://host.test/x.torrent", hash: hash, seeders: 1)
        let magnet = TorrentRanker.magnet(for: result, trackers: ["udp://t.test:1337/announce"])
        let parts = magnet.dropFirst("magnet:?".count).split(separator: "&")
        #expect(parts.count == 3)
        #expect(parts[0] == "xt=urn:btih:\(hash)")
        #expect(parts[1].dropFirst(3).removingPercentEncoding == "Show & Friends + 1 = #2 ぼっち")
        #expect(parts[2] == "tr=udp%3A%2F%2Ft.test%3A1337%2Fannounce")
    }

    @Test func theBestFollowsTheSourcesAndTheGroup() {
        let results = [
            result("[Big] Show - 05 (1080p)", hash: "1", seeders: 300),
            result("[Marked] Show - 05 (1080p)", hash: "2", seeders: 50, type: "best"),
            result("[SubsPlease] Show - 05 (1080p)", hash: "3", seeders: 20, type: "alt"),
        ]
        #expect(TorrentRanker.ranked(results, preferences: japanese).first?.hash == "2")
        var groups = japanese
        groups.releaseGroups = ["subsplease"]
        #expect(TorrentRanker.ranked(results, preferences: groups).first?.hash == "3")
    }

    @Test func dubbedAudioIsPreferredWhenAskedFor() {
        let results = [
            result("[A] Show - 05 (1080p)", hash: "1", seeders: 300),
            result("[B] Show - 05 (1080p) [Dual Audio]", hash: "2", seeders: 30),
            result("[C] Show - 05 (1080p) [English Dub]", hash: "3", seeders: 12),
        ]
        var english = japanese
        english.audioLanguage = "eng"
        #expect(TorrentRanker.ranked(results, preferences: english).first?.hash == "3")
    }

    @Test func theOrderOfTheSourcesDecidesBetweenGoodTorrents() {
        func found(_ title: String, _ hash: String, _ seeders: Int, _ source: String) -> TorrentResult {
            TorrentResult(title: title, link: "", hash: hash, seeders: seeders, sourceId: source)
        }
        let results = [
            found("[A] Show - 05 (1080p)", "many", 900, "nyaa"),
            found("[B] Show (BD 1920x1080)", "sea", 20, "seadex"),
            found("[C] Show", "unnamed", 15, "seadex"),
            found("[D] Show - 05 (720p)", "small", 400, "seadex"),
            found("[E] Show - 05 (1080p)", "weak", 3, "seadex"),
            found("[F] Show - 05 (1080p)", "dead", 0, "seadex"),
        ]
        func order(_ sources: [String]) -> [String] {
            TorrentRanker.sorted(TorrentRanker.ranked(results, preferences: japanese, sources: sources), by: .best).map(\.hash)
        }
        #expect(order(["seadex", "nyaa"]) == ["sea", "unnamed", "many", "small", "weak"])
        #expect(order(["nyaa", "seadex"]) == ["many", "sea", "unnamed", "small", "weak"])
    }

    @Test func aBatchKeepsItsMarkAsTheBest() {
        var batch = result("[A] Show (1080p)", hash: "aa", seeders: 20, type: "batch")
        batch.isBestBatch = true
        let merged = TorrentRanker.dedupe([result("[A] Show (1080p)", hash: "aa", seeders: 5, type: "batch", accuracy: "high"), batch,
                                           result("[B] Show (1080p)", hash: "bb", seeders: 90)])
        #expect(merged.first?.isBatch == true && merged.first?.mark == 2)
        #expect(TorrentRanker.ranked(merged, preferences: japanese).first?.hash == "aa")
    }

    @MainActor @Test func sourcesFollowTheUsersOrder() {
        #expect(TorrentSources.sorted(["a", "b", "c", "new"], by: ["c", "gone", "a"]) { $0 } == ["c", "a", "b", "new"])
    }

    @MainActor @Test func thePickersSortAndTheSourcesOrderAreRemembered() throws {
        let defaults = try #require(UserDefaults(suiteName: "com.fragilebody.BocchiPlayer.tests.sources"))
        let keys = ["torrentSort", "torrentSourceOrder"]
        keys.forEach(defaults.removeObject)
        defer { keys.forEach(defaults.removeObject) }
        let first = BocchiSettings(defaults: defaults)
        #expect(first.torrentSort == .best && first.torrentSourceOrder.isEmpty)
        first.torrentSort = .smallest
        first.torrentSourceOrder = ["seanime:seadex", "nyaa"]
        let second = BocchiSettings(defaults: defaults)
        #expect(second.torrentSort == .smallest && second.torrentSourceOrder == ["seanime:seadex", "nyaa"])
    }

    @Test func sortingHidesDeadTorrents() {
        let old = Date(timeIntervalSince1970: 0), new = Date()
        let results = [result("a", hash: "1", seeders: 0), result("b", hash: "2", seeders: 5, size: 10, date: old),
                       result("c", hash: "3", seeders: 9, type: "batch", size: 5, date: new)]
        #expect(TorrentRanker.sorted(results, by: .seeders).map(\.hash) == ["3", "2"])
        #expect(TorrentRanker.sorted(results, by: .smallest).map(\.hash) == ["3", "2"])
        #expect(TorrentRanker.sorted(results, by: .oldest).map(\.hash) == ["2", "3"])
    }
}

@Suite struct EpisodeFileMapperTests {
    private func files(_ names: [String], folder: String = "[Group] Show (Batch)") -> [TorrentFile] {
        names.enumerated().map { TorrentFile(index: $0.offset, path: "\(folder)/\($0.element)", size: 1_000_000 + Int64($0.offset), progress: 0) }
    }

    @Test func aBatchFileIsFoundByItsEpisode() {
        let batch = files((1...12).map { String(format: "[Group] Show - %02d (1080p) [ABCD1234].mkv", $0) } + ["[Group] Show - NCOP1 (1080p).mkv"])
        let file = EpisodeFileMapper.file(for: 7, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: batch, torrentName: nil)
        #expect(file?.index == 6)
    }

    @Test func absoluteNumberingIsUnderstood() {
        let season2 = files((25...36).map { "[Group] Show - \($0) [1080p].mkv" })
        let file = EpisodeFileMapper.file(for: 3, absolute: 27, season: 2, episodeCount: 12, zeroEpisode: false, files: season2, torrentName: nil)
        #expect(file?.path.contains(" 27 ") == true)
    }

    @Test func seasonEpisodeNamesWork() {
        let names = files(["Show.S02E01.1080p.WEB.mkv", "Show.S02E02.1080p.WEB.mkv", "Show.S02E03.1080p.WEB.mkv"], folder: "Show S02")
        #expect(EpisodeFileMapper.file(for: 2, absolute: 14, season: 2, episodeCount: 3, zeroEpisode: false, files: names, torrentName: nil)?.index == 1)
    }

    @Test func aSingleFileTorrentPlaysAsTheEpisode() {
        let one = files(["[SubsPlease] Show - 05 (1080p) [X].mkv"], folder: "")
        #expect(EpisodeFileMapper.file(for: 5, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: one, torrentName: nil) != nil)
        #expect(EpisodeFileMapper.file(for: 6, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: one, torrentName: nil) == nil)
    }

    /// A torrent played before, whose one file's name has no number, can't be taken for another episode.
    @Test func anUnnumberedFileIsNotReusedForOtherEpisodes() {
        let one = files(["[Group] Show [1080p].mkv"], folder: "")
        #expect(EpisodeFileMapper.file(for: 6, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: one, torrentName: nil) != nil)
        #expect(EpisodeFileMapper.file(for: 6, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: one,
                                       torrentName: nil, numbered: true) == nil)
        let numbered = files(["[SubsPlease] Show - 06 (1080p) [X].mkv"], folder: "")
        #expect(EpisodeFileMapper.file(for: 6, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: numbered,
                                       torrentName: nil, numbered: true) != nil)
    }

    @Test func aMissingEpisodeIsNotGuessed() {
        let batch = files((1...6).map { "[G] Show - 0\($0) [1080p].mkv" })
        #expect(EpisodeFileMapper.file(for: 9, absolute: nil, season: nil, episodeCount: 12, zeroEpisode: false, files: batch, torrentName: nil) == nil)
    }

    @Test func extrasAreSkipped() {
        let batch = files(["[G] Show - 01 [1080p].mkv", "Extras/[G] Show - NCED [1080p].mkv", "[G] Show - 02 [1080p].mkv"])
        let names = EpisodeFileMapper.candidates(batch, torrentName: nil).map(\.path)
        #expect(names.count == 2)
        #expect(!names.contains { $0.contains("NCED") })
    }
}

@Suite struct TorrentQueryBuilderTests {
    @Test func titlesGetTheirVariants() {
        var media = makeMedia()
        media.title = ALTitle(romaji: "Shingeki no Kyojin Season 3", english: "Attack on Titan Season 3", native: nil, userPreferred: nil)
        media.synonyms = ["AoT", "Kyojin's 3rd Season"]
        let titles = TorrentQueryBuilder.titles(media)
        #expect(titles.contains("Shingeki no Kyojin S3"))
        #expect(titles.contains("Attack on Titan S3"))
        #expect(titles.contains("Kyojins 3rd Season"))
        #expect(titles.contains("Kyojins S3"))
        #expect(!titles.contains("AoT"))
        #expect(Set(titles).count == titles.count)
    }

    @Test func episodesMatchAniDBByAirDate() throws {
        var media = makeMedia(episodes: 12)
        media.airingSchedule = ALAiringConnection(nodes: [ALAiring(episode: 2, airingAt: 1_700_604_800)])
        let json = """
        {"episodeCount": 13, "specialCount": 1, "episodes": {
          "1": {"episodeNumber": 1, "anidbEid": 101, "airDateUtc": "2023-11-14T15:00:00Z"},
          "2": {"episodeNumber": 2, "anidbEid": 102, "airDateUtc": "2023-11-18T15:00:00Z"},
          "3": {"episodeNumber": 3, "anidbEid": 103, "airDateUtc": "2023-11-21T22:00:00Z"},
          "S1": {"episodeNumber": 1, "anidbEid": 900}}}
        """
        let zip = try JSONDecoder().decode(AniZipData.self, from: Data(json.utf8))
        // AniList's episode 2 aired 2023-11-21: AniDB's third.
        #expect(TorrentQueryBuilder.aniDBEpisode(media: media, episode: 2, zip: zip)?.anidbEid == 103)
    }

    @Test func batchesAreAskedForFinishedShowsOnly() {
        #expect(TorrentQueryBuilder.wantsBatch(makeMedia(status: "FINISHED", episodes: 12)))
        #expect(!TorrentQueryBuilder.wantsBatch(makeMedia(status: "RELEASING", episodes: 12)))
        #expect(!TorrentQueryBuilder.wantsBatch(makeMedia(format: "MOVIE", episodes: 1)))
        #expect(TorrentQueryBuilder.isMovie(makeMedia(format: "MOVIE", episodes: 1)))
    }
}
