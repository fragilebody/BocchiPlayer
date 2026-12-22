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
        for path in ["holiday-video.mp4", "IMG_4032.MOV", "Birthday 2024.mp4", "Screen Recording 2026-12-01 at 10.32.11.mov", "Family/holiday.mp4"] {
            #expect(!FileName(path: path).isRelease, "\(path)")
        }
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
            m.relations = ALRelations(edges: sequel.map { [ALRelationEdge(relationType: "SEQUEL", node: ALMediaSummary(id: $0, title: ALTitle(romaji: "")))] } ?? [])
            media[id] = m
            if let tv, let episodes {
                let list = (0..<episodes).map { i in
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

    private func match(_ path: String, _ world: World, finds: [Int], mediaId: Int? = nil, followed: [ALMedia] = []) async throws -> FileIdentifier.Match? {
        let name = FileName(path: path)
        return try await world.identifier(finds: finds).matches([name], mediaId: mediaId, followed: .init(followed))[name]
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

    /// The torrent was for it, or the user chose it.
    @Test func aKnownAnimeIsNotLookedUp() async throws {
        #expect(try await match("05.mkv", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: 5))
        #expect(try await match("some video.mp4", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: nil))
        #expect(try await match("Show - NCOP1 [1080p].mkv", apothecary, finds: [], mediaId: 1) == .init(mediaId: 1, episode: nil))
        // Chosen for one season, counted from the first.
        #expect(try await match("[ASW] Kusuriya no Hitorigoto - 57 [1080p].mkv", apothecary, finds: [], mediaId: 3) == .init(mediaId: 3, episode: 9))
    }
}
