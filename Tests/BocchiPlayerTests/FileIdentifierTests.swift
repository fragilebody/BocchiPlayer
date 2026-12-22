//
//  FileIdentifierTests.swift
//  BocchiPlayerTests
//
//  Which anime and episode a file name means. Answers are made up in the shape AniList and ani.zip give.
//

import Foundation
import Testing
@testable import BocchiPlayer

@Suite struct FileNameTests {
    @Test func aReleaseNameIsRead() {
        let name = FileName(path: "[ASW] Kusuriya no Hitorigoto - 57 [1080p HEVC][6A5D08AB].mkv")
        #expect(name.title == "Kusuriya no Hitorigoto" && name.episode == 57 && name.season == nil)
        #expect(name.quality == "1080p" && name.isRelease && name.kind == .episode)
        let web = FileName(path: "Even.the.Student.Council.Has.Its.Holes.S01E09.1080p.UNCENSORED.ADN.WEB-DL.JPN.AAC2.0.H.264.MSubs-ToonsHub.mkv")
        #expect(web.season == 1 && web.episode == 9 && web.isRelease)
    }

    @Test func foldersFillInForShortNames() {
        for path in ["Mushishi/Season 2/S02E05.mkv", "Mushishi/Season 2/05.mkv", "Mushishi/Season 02/Episode 05.mkv"] {
            let name = FileName(path: path)
            #expect(name.title == "Mushishi" && name.season == 2 && name.episode == 5, "\(path)")
        }
        #expect(FileName(path: "[Group] Mushishi [1080p]/05.mkv").quality == "1080p")
        #expect(FileName(path: "05.mkv").show == nil)
    }

    @Test func aYearIsNoEpisode() {
        let name = FileName(path: "Your.Name.2016.1080p.BluRay.x264-GROUP.mkv")
        #expect(name.title == "Your Name" && name.year == 2016 && name.episode == nil)
    }

    @Test func extrasAndSpecialsAreToldApart() {
        #expect(FileName(path: "[Group] Sousou no Frieren - NCOP1 [1080p].mkv").kind == .extra)
        #expect(FileName(path: "Frieren/Extras/01.mkv").kind == .extra)
        #expect(FileName(path: "[Group] Show OVA - 01 [1080p].mkv").kind == .special)
        #expect(FileName(path: "Show/Specials/Show - 01.mkv").kind == .special)
        #expect(FileName(path: "Show/Season 1/Show - 01.mkv").kind == .episode)
    }

    /// Names of private videos are never sent anywhere.
    @Test func privateVideosAreNotReleases() {
        for path in ["Ed birthday party.mp4", "Emma op recovery.mp4", "my cat special.mp4", "Wedding 1080p.mp4", "doctor visit [private].mp4",
                     "Family/01.mkv", "Season 1/Birthday.mp4", "holiday-video.mp4", "IMG_4032.MOV", "Birthday 2024.mp4", "Screen Recording 2026-12-01 at 10.32.11.mov", "Family/holiday.mp4"] {
            #expect(!FileName(path: path).isRelease, "\(path)")
        }
    }

    @Test func releasesAreTold() {
        for path in ["[ASW] Show - 01 [1080p].mp4", "Mushishi - 02.mkv", "Show S02E01 1080p.mp4", "Mushishi/Season 2/05.mkv",
                     "[Group] Mushishi [1080p]/05.mkv", "Your.Name.2016.1080p.BluRay.x264-GROUP.mkv"] {
            #expect(FileName(path: path).isRelease, "\(path)")
        }
    }

    @Test func seasonZeroIsSpecialsAndPartsAreKeptApart() {
        for path in ["Mushishi S00E01 1080p WEB-DL.mkv", "Mushishi/Season 0/Mushishi S00E01.mkv", "Mushishi/Season 00/01.mkv"] {
            #expect(FileName(path: path).kind == .special && FileName(path: path).season == 0, "\(path)")
        }
        let part = FileName(path: "[Group] Show Part 2 - 05 [1080p].mkv")
        #expect(part.part == 2 && part.episode == 5)
        #expect(part.show != FileName(path: "[Group] Show - 05 [1080p].mkv").show)
        #expect(FileName(path: "Show Cour 2/05.mkv").part == 2)
    }

    @Test func filesOfAShowShareIt() {
        let a = FileName(path: "[ASW] Show - 01 [1080p].mkv"), b = FileName(path: "[Other] show - 02 [720p].mkv")
        #expect(a.show != nil && a.show == b.show)
        #expect(FileName(path: "Show S02E01 1080p.mkv").show != a.show)
    }
}

@Suite struct FileIdentifierTests {
    /// AniList and ani.zip, made up. Counts nothing online.
    private struct World {
        var media: [Int: ALMedia] = [:]
        var zips: [Int: AniZipData] = [:]

        mutating func add(_ id: Int, _ romaji: String, english: String? = nil, episodes: Int?, year: Int = 2024, format: String = "TV",
                          sequel: Int? = nil, tv: (season: Int, first: Int, absolute: Int)? = nil) {
            var m = ALMedia(id: id, title: ALTitle(romaji: romaji, english: english))
            m.episodes = episodes
            m.format = format
            m.seasonYear = year
            // Added in order: those that go on in this one come before it.
            let before = media.values.filter { ($0.relations?.edges ?? []).contains { $0.relationType == "SEQUEL" && $0.node.id == id } }.map(\.id)
            m.relations = ALRelations(edges: (sequel.map { [ALRelationEdge(relationType: "SEQUEL", node: ALMediaSummary(id: $0, title: ALTitle(romaji: "")))] } ?? [])
                + before.map { ALRelationEdge(relationType: "PREQUEL", node: ALMediaSummary(id: $0, title: ALTitle(romaji: ""))) })
            media[id] = m
            if let tv {
                let list = (0..<(episodes ?? 12)).map { i in
                    "\"\(i + 1)\":{\"episode\":\"\(i + 1)\",\"seasonNumber\":\(tv.season),\"episodeNumber\":\(tv.first + i),\"absoluteEpisodeNumber\":\(tv.absolute + i)}"
                }
                zips[id] = try? JSONDecoder().decode(AniZipData.self, from: Data("{\"episodes\":{\(list.joined(separator: ","))}}".utf8))
            }
        }

        func identifier(finds: [Int]) -> FileIdentifier {
            let media = media, zips = zips
            return FileIdentifier(search: { _ in finds.compactMap { media[$0] } },
                                  media: { id in try #require(media[id]) }, aniZip: { zips[$0.id] })
        }
    }

    private func match(_ path: String, _ world: World, finds: [Int], mediaId: Int? = nil, isChosen: Bool = false, followed: [ALMedia] = []) async throws -> FileIdentifier.Match? {
        let name = FileName(path: path)
        return try await world.identifier(finds: finds).matches([name], mediaId: mediaId, isChosen: isChosen, followed: .init(followed))[name]
    }

    private var apothecary: World {
        var world = World()
        world.add(1, "Kusuriya no Hitorigoto", english: "The Apothecary Diaries", episodes: 24, year: 2023, sequel: 2, tv: (1, 1, 1))
        world.add(2, "Kusuriya no Hitorigoto 2nd Season", english: "The Apothecary Diaries Season 2", episodes: 24, year: 2025, sequel: 3, tv: (2, 1, 25))
        world.add(3, "Kusuriya no Hitorigoto 3rd Season", english: "The Apothecary Diaries Season 3", episodes: 12, year: 2026, tv: (3, 1, 49))
        return world
    }

    @Test func numberingThatRunsOnFindsItsSeason() async throws {
        let all = [1, 2, 3]
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 57 [1080p HEVC].mkv", apothecary, finds: all) == .init(mediaId: 3, episode: 9))
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 60 [1080p HEVC].mkv", apothecary, finds: all) == .init(mediaId: 3, episode: 12))
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 24 [1080p HEVC].mkv", apothecary, finds: all) == .init(mediaId: 1, episode: 24))
        #expect(try await match("The Apothecary Diaries S03E08 1080p NF WEB-DL.mkv", apothecary, finds: all) == .init(mediaId: 3, episode: 8))
        #expect(try await match("The Apothecary Diaries S04E01 1080p NF WEB-DL.mkv", apothecary, finds: all) == nil)
    }

    @Test func itWorksWithoutTVNumbers() async throws {
        var world = apothecary
        world.zips = [:]
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 57 [1080p].mkv", world, finds: [1, 2, 3]) == .init(mediaId: 3, episode: 9))
        #expect(try await match("The Apothecary Diaries S02E08 1080p.mkv", world, finds: [1]) == .init(mediaId: 2, episode: 8))
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 99 [1080p].mkv", world, finds: [1, 2, 3]) == nil)
    }

    /// Nothing is asked of AniList for a title on the user's lists.
    @Test func theUsersListsComeFirst() async throws {
        let world = apothecary
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 03 [1080p].mkv", world, finds: [], followed: [world.media[1]!]) == .init(mediaId: 1, episode: 3))
        // Not a release, so it is not looked up, but the lists are on this Mac.
        #expect(try await match("Kusuriya no Hitorigoto 03.mp4", world, finds: [], followed: [world.media[1]!]) == .init(mediaId: 1, episode: 3))
        #expect(try await match("Kusuriya no Hitorigoto 03.mp4", world, finds: [1]) == nil)
    }

    @Test func aRemakeIsToldApartByItsYear() async throws {
        var world = World()
        world.add(10, "Ookami to Koushinryou", english: "Spice and Wolf", episodes: 13, year: 2008)
        world.add(11, "Ookami to Koushinryou: MERCHANT MEETS THE WISE WOLF", english: "Spice and Wolf", episodes: 25, year: 2024)
        #expect(try await match("[ASW] Spice and Wolf (2024) - 15 [1080p].mkv", world, finds: [10, 11]) == .init(mediaId: 11, episode: 15))
        #expect(try await match("[ASW] Spice and Wolf - 05 [1080p].mkv", world, finds: [10, 11]) == nil)
        #expect(try await match("[ASW] Spice and Wolf - 05 [1080p].mkv", world, finds: [10, 11], followed: [world.media[11]!]) == .init(mediaId: 11, episode: 5))
    }

    @Test func aFilmIsEpisodeOne() async throws {
        var world = World()
        world.add(20, "Kimi no Na wa.", english: "Your Name.", episodes: 1, year: 2016, format: "MOVIE")
        world.add(21, "Your Name", episodes: 12, year: 2016)
        #expect(try await match("Your.Name.2016.1080p.BluRay.x264-GROUP.mkv", world, finds: [20, 21]) == .init(mediaId: 20, episode: 1))
    }

    @Test func aSimilarTitleIsNotEnough() async throws {
        var world = World()
        world.add(30, "Mob Psycho 100 II", episodes: 13)
        world.add(31, "Mob Psycho Mini", episodes: 6)
        #expect(try await match("[Group] Mob Psycho 100 - 05 [1080p].mkv", world, finds: [30, 31]) == nil)
        world.add(32, "Sekai Saikyou no Majo, Hajimemashita: Watashi dake", episodes: 12)
        #expect(try await match("[Group] Sekai Saikyou no Majo, Hajimemashita - 05 [1080p].mkv", world, finds: [31, 32]) == .init(mediaId: 32, episode: 5))
    }

    /// Its first half is an entry of its own.
    @Test func aSplitSeasonIsToldByItsNumbers() async throws {
        var world = World()
        world.add(1, "Show", episodes: 12, sequel: 2, tv: (1, 1, 1))
        world.add(2, "Show Season 2", episodes: 12, sequel: 3, tv: (2, 1, 13))
        world.add(3, "Show Season 2 Part 2", episodes: nil, tv: (2, 13, 25))
        let all = [1, 2, 3]
        #expect(try await match("Show S02E05 1080p.mkv", world, finds: [], mediaId: 3) == nil)
        #expect(try await match("Show S02E14 1080p.mkv", world, finds: all) == .init(mediaId: 3, episode: 2))
        // Newer than ani.zip's answer.
        #expect(try await match("Show S02E25 1080p.mkv", world, finds: all) == .init(mediaId: 3, episode: 13))
        #expect(try await match("[G] Show S2 Part 2 - 03 [1080p].mkv", world, finds: all) == .init(mediaId: 3, episode: 3))
    }

    @Test func aLaterPartHasToBeNamed() async throws {
        var world = World()
        world.add(1, "Shingeki no Kyojin: The Final Season", episodes: 16, sequel: 2)
        world.add(2, "Shingeki no Kyojin: The Final Season Part 2", episodes: 12)
        let file = "[Group] Shingeki no Kyojin The Final Season Part 2 - 05 [1080p].mkv"
        #expect(try await match(file, world, finds: [1, 2]) == .init(mediaId: 2, episode: 5))
        #expect(try await match(file, world, finds: [1]) == nil)
        #expect(try await match(file, world, finds: [], followed: [world.media[1]!, world.media[2]!]) == .init(mediaId: 2, episode: 5))
        #expect(try await match("[Group] Shingeki no Kyojin The Final Season - 05 [1080p].mkv", world, finds: [1, 2]) == .init(mediaId: 1, episode: 5))
    }

    @Test func aSpecialIsNoEpisodeOfTheSeries() async throws {
        var world = World()
        world.add(1, "Mushishi", episodes: 26, tv: (1, 1, 1))
        for path in ["Mushishi S00E01 1080p WEB-DL.mkv", "Mushishi/Season 0/Mushishi S00E01.mkv", "Mushishi/Specials/Mushishi - 01.mkv", "[G] Mushishi OVA - 01 [1080p].mkv"] {
            #expect(try await match(path, world, finds: [1]) == nil, "\(path)")
            #expect(try await match(path, world, finds: [1], mediaId: 1) == nil, "\(path)")
            // The user's word, but still no episode of the series.
            #expect(try await match(path, world, finds: [1], mediaId: 1, isChosen: true) == .init(mediaId: 1, episode: nil), "\(path)")
        }
        world.add(2, "Mushishi", episodes: 2, format: "OVA")
        #expect(try await match("[G] Mushishi OVA - 01 [1080p].mkv", world, finds: [1, 2]) == .init(mediaId: 2, episode: 1))
        // Which of the TV databases' specials that is, only they know.
        #expect(try await match("Mushishi S00E01 1080p WEB-DL.mkv", world, finds: [1, 2]) == nil)
    }

    /// Many series are only shown online.
    @Test func aSpecialOfAnOnlineSeriesIsNoEpisodeEither() async throws {
        var world = World()
        world.add(1, "Pluto", episodes: 8, format: "ONA")
        #expect(try await match("Pluto/Specials/Pluto - 01 [1080p].mkv", world, finds: [1]) == nil)
        #expect(try await match("Pluto/Specials/Pluto - 01 [1080p].mkv", world, finds: [], mediaId: 1) == nil)
        #expect(try await match("Pluto S00E01 1080p.mkv", world, finds: [], mediaId: 1, isChosen: true) == .init(mediaId: 1, episode: nil))
        #expect(try await match("Pluto S01E01 1080p.mkv", world, finds: [1]) == .init(mediaId: 1, episode: 1))
    }

    /// All of a season's files share the choice, but the entry may be its second half only.
    @Test func aChoiceGivesNoTwoFilesTheSameEpisode() async throws {
        var world = World()
        world.add(2, "Show Season 2", episodes: 12, sequel: 3, tv: (2, 1, 13))
        world.add(3, "Show Season 2 Part 2", episodes: 12, tv: (2, 13, 25))
        #expect(try await match("Show S02E05 1080p.mkv", world, finds: [], mediaId: 3, isChosen: true) == .init(mediaId: 3, episode: nil))
        #expect(try await match("Show S02E17 1080p.mkv", world, finds: [], mediaId: 3, isChosen: true) == .init(mediaId: 3, episode: 5))
        #expect(try await match("[G] Show S2 Part 2 - 05 [1080p].mkv", world, finds: [], mediaId: 3, isChosen: true) == .init(mediaId: 3, episode: 5))
    }

    @Test func aSequelsOwnTitleMeansItsOwnNumbers() async throws {
        var world = World()
        world.add(1, "Show", episodes: 12, sequel: 2, tv: (1, 1, 1))
        world.add(2, "Show New World", episodes: nil, tv: (2, 1, 13))
        world.media[2]?.nextAiringEpisode = try JSONDecoder().decode(ALNextAiring.self, from: Data(#"{"episode":15,"airingAt":1900000000}"#.utf8))
        for number in [12, 13, 14] {
            #expect(try await match("[G] Show New World - \(number) [1080p].mkv", world, finds: [2]) == .init(mediaId: 2, episode: number))
        }
        #expect(try await match("[G] Show - 13 [1080p].mkv", world, finds: [], mediaId: 2) == .init(mediaId: 2, episode: 1))
    }

    @Test func numbersDoNotGoOnFromAFilm() async throws {
        var world = World()
        world.add(1, "Film Thing", episodes: 1, format: "MOVIE", sequel: 2)
        world.add(2, "Film Thing the Series", episodes: 12, tv: (1, 1, 1))
        #expect(try await match("[G] Film Thing - 05 [1080p].mkv", world, finds: [1]) == nil)
    }

    /// While it airs, AniList may not say how many episodes there will be.
    @Test func numbersGoOnIntoASeasonWithoutACount() async throws {
        var world = World()
        world.add(1, "Show", episodes: 12, sequel: 2, tv: (1, 1, 1))
        world.add(2, "Show 2nd Season", episodes: nil, tv: (2, 1, 13))
        #expect(try await match("[G] Show - 15 [1080p].mkv", world, finds: [], mediaId: 2) == .init(mediaId: 2, episode: 3))
        #expect(try await match("[G] Show - 15 [1080p].mkv", world, finds: [1, 2]) == .init(mediaId: 2, episode: 3))
        #expect(try await match("Show S02E04 1080p.mkv", world, finds: [1, 2]) == .init(mediaId: 2, episode: 4))
    }

    /// Without TV numbers, seasons are only counted from the first one.
    @Test func aLaterSeasonIsNotTakenForTheFirst() async throws {
        var world = World()
        world.add(1, "Show", episodes: 12, sequel: 2)
        world.add(2, "Show 2", episodes: 12, sequel: 3)
        world.add(3, "Show 3", episodes: 12)
        #expect(try await match("Show S02E03 1080p.mkv", world, finds: [], mediaId: 2) == nil)
        #expect(try await match("Show S01E03 1080p.mkv", world, finds: [], mediaId: 2) == nil)
        #expect(try await match("Show S02E03 1080p.mkv", world, finds: [1]) == .init(mediaId: 2, episode: 3))
        #expect(try await match("[G] Show - 17 [1080p].mkv", world, finds: [], mediaId: 2) == .init(mediaId: 2, episode: nil))
        // Its second entry is only half a season.
        world.add(2, "Show Part 2", episodes: 12, sequel: 3)
        #expect(try await match("Show S02E03 1080p.mkv", world, finds: [1]) == nil)
    }

    /// A match is kept, so it waits for the numbers it needs.
    @Test func nothingIsMatchedWhileAniZipCannotBeReached() async throws {
        let media = apothecary.media
        let name = FileName(path: "[ASW] Kusuriya no Hitorigoto - 03 [1080p].mkv")
        let identifier = FileIdentifier(search: { _ in Array(media.values) }, media: { try #require(media[$0]) }, aniZip: { _ in throw URLError(.timedOut) })
        await #expect(throws: URLError.self) { try await identifier.matches([name], mediaId: nil, followed: .init()) }
    }

    /// Whichever of its files comes first in the set.
    @Test func aShowIsLookedUpByItsReleases() async throws {
        let names: Set = [FileName(path: "[ASW] Kusuriya no Hitorigoto - 01 [1080p].mkv"), FileName(path: "Kusuriya no Hitorigoto - 02.mp4")]
        #expect(names.count { $0.isRelease } == 1)
        for _ in 0..<20 {
            let found = try await apothecary.identifier(finds: [1]).matches(Set(names.shuffled()), mediaId: nil, followed: .init())
            #expect(found.count == 2)
        }
    }

    /// The torrent was for it, or the user chose it.
    @Test func aKnownAnimeIsNotLookedUp() async throws {
        #expect(try await match("05.mkv", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: 5))
        #expect(try await match("some video.mp4", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: nil))
        #expect(try await match("Show - NCOP1 [1080p].mkv", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: nil))
        // A batch played for one season holds the others too.
        #expect(try await match("Show S01E05 1080p.mkv", apothecary, finds: [], mediaId: 2) == nil)
        #expect(try await match("Show S02E05 1080p.mkv", apothecary, finds: [], mediaId: 2) == .init(mediaId: 2, episode: 5))
        #expect(try await match("Show S01E05 1080p.mkv", apothecary, finds: [], mediaId: 2, isChosen: true) == .init(mediaId: 2, episode: 5))
        // Chosen for one season, counted from the first.
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 57 [1080p].mkv", apothecary, finds: [], mediaId: 3) == .init(mediaId: 3, episode: 9))
    }
}
