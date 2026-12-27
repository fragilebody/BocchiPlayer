//
//  LibraryModelTests.swift
//  BocchiPlayerTests
//
//  The Library over folders of its own, with made-up anime. Nothing is asked online.
//

import Foundation
import Testing
@testable import BocchiPlayer
import KitaCore

@MainActor
@Suite struct LibraryModelTests {
    /// Everything the Library asks of the app.
    @MainActor private final class World {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        var downloads: URL { root.appendingPathComponent("Downloads") }
        var mine: URL { root.appendingPathComponent("Mine") }
        var media: [Int: ALMedia] = [:]
        var torrents: [TorrentManager.Video] = []
        var left: [String: TorrentLibrary.LeftFile] = [:]
        var picked: [(title: String, mediaId: Int)] = []
        var hasPick = false
        var removedTorrents: [String] = []
        var trashed: [String] = []
        var trashFails = false
        var gone: Set<String> = []
        var unfinishedTorrent: Date?
        let history = WatchHistory(url: nil)
        /// Titles AniList was asked for.
        let asked = Asked()
        var model: LibraryModel!

        /// Done while AniList is being asked.
        var whileAsking: (() -> Void)?
        /// Entries AniList refuses.
        var deleted: Set<Int> = []
        /// Entries ani.zip fails on.
        var aniZipFails: Set<Int> = []
        /// Torrents can't be removed: what they leave couldn't be written down.
        var torrentsStay = false

        actor Asked {
            var titles: [String] = []
            var fails = false
            func ask(_ title: String) throws { titles.append(title); if fails { throw URLError(.notConnectedToInternet) } }
            func setFails(_ fails: Bool) { self.fails = fails }
        }

        private func interrupt() {
            let action = whileAsking
            whileAsking = nil
            action?()
        }

        private func entry(_ id: Int) throws -> ALMedia {
            if deleted.contains(id) { throw AniListError.http(status: 404, message: "Not Found.") }
            return try #require(media[id])
        }

        init() throws {
            for folder in [downloads, mine] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            reopen()
        }

        /// The Library as after a relaunch, from its kept file.
        func reopen() {
            let all = { [unowned self] in media }
            let asked = asked
            model = LibraryModel(store: LibraryStore(file: root.appendingPathComponent("library-files.json")), surroundings: .init(
                downloadFolder: { [unowned self] in downloads }, torrents: { [unowned self] in torrents }, leftFiles: { [unowned self] in left },
                pickedTitles: { [unowned self] in picked }, lists: { [] }, media: { all()[$0] }, loadMedia: { _ in [] },
                history: { [unowned self] in history.snapshot },
                identifier: FileIdentifier(search: { [unowned self] title in
                    try await asked.ask(title)
                    await self.interrupt()
                    return await Array(all().values)
                }, media: { [unowned self] id in try await self.entry(id) }, aniZip: { [unowned self] media in
                    if await self.aniZipFails.contains(media.id) { throw AniZipClient.Unavailable(underlying: URLError(.badServerResponse)) }
                    return nil
                }),
                hasPick: { [unowned self] _, _ in hasPick }, removeTorrent: { [unowned self] in
                    if torrentsStay { return false }
                    removedTorrents.append($0)
                    return true
                }, willTrash: { _ in },
                // Never the user's Trash.
                trash: { [unowned self] url in
                    if trashFails { throw CocoaError(.featureUnsupported) }
                    trashed.append(url.lastPathComponent)
                    try FileManager.default.removeItem(at: url)
                }, didTrash: { [unowned self] in gone.formUnion($0) }, unfinishedTorrent: { [unowned self] _, _ in unfinishedTorrent }))
        }

        func add(_ id: Int, _ title: String, episodes: Int = 12) {
            var m = ALMedia(id: id, title: ALTitle(romaji: title))
            m.episodes = episodes
            m.format = "TV"
            m.relations = ALRelations(edges: [])
            media[id] = m
        }

        @discardableResult
        func file(_ path: String, in folder: URL? = nil, size: Int = 1000) throws -> String {
            let url = (folder ?? downloads).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: size).write(to: url)
            return url.path
        }

        func refresh() async {
            await model.scan()
            await model.identify()
        }

        func video(_ path: String, progress: Double, mediaId: Int? = nil, kept: Bool = false, checking: Bool = false) -> TorrentManager.Video {
            TorrentManager.Video(path: path, hash: "abc", index: 0, size: 1000, progress: progress, mediaId: mediaId, isKept: kept,
                                 isChecking: checking, isTorrentDone: progress >= 1, added: Date())
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    /// Names as in a real download folder.
    @Test func aDownloadFolderBecomesItsAnime() async throws {
        let world = try World()
        world.add(206_814, "Dragon Ball Super: Beerus")
        world.add(206_401, "FX Senshi Kurumi-chan")
        world.add(195_516, "Kusuriya no Hitorigoto 3rd Season")
        world.add(211_778, "Sekai Saikyou no Majo, Hajimemashita")
        world.add(186_742, "Toaru Anbu no Item")
        world.add(191_656, "Even the Student Council Has Its Holes")
        world.picked = [("[ASW] Kusuriya no Hitorigoto - 57 [1080p HEVC x265 10Bit][AAC]", 195_516),
                        ("[ASW] Kusuriya no Hitorigoto - 60 [1080p HEVC x265 10Bit][AAC]", 195_516)]
        for name in ["Dragon Ball Super - Beerus - 08", "Dragon Ball Super - Beerus - 11", "FX Senshi Kurumi-chan - 09", "FX Senshi Kurumi-chan - 10",
                     "Kusuriya no Hitorigoto - 57", "Kusuriya no Hitorigoto - 60", "Toaru Anbu no Item - 08"]
            + (1...10).map({ "Sekai Saikyou no Majo, Hajimemashita - \($0 < 10 ? "0" : "")\($0)" }) {
            try world.file("[ASW] \(name) [1080p HEVC][12D6DC94].mkv")
        }
        try world.file("Even.the.Student.Council.Has.Its.Holes.S01E09.1080p.UNCENSORED.ADN.WEB-DL.JPN.AAC2.0.H.264.MSubs-ToonsHub.mkv")
        await world.refresh()
        #expect(world.model.anime.map(\.id) == [186_742, 191_656, 195_516, 206_401, 206_814, 211_778])
        #expect(world.model.anime.map(\.files.count) == [1, 1, 2, 2, 2, 10])
        #expect(world.model.anime.first { $0.id == 206_814 }?.files.map(\.episode) == [8, 11])
        #expect(world.model.unidentified.isEmpty)
        #expect(world.model.anime.allSatisfy { $0.files.allSatisfy { $0.isDownload && $0.quality == "1080p" } })
        // One question a show, and none for the one whose torrents were picked.
        #expect(await world.asked.titles.count == 5)

        // Known from then on.
        world.reopen()
        await world.refresh()
        #expect(world.model.anime.count == 6)
        #expect(await world.asked.titles.count == 5)
    }

    @Test func addedFoldersAndFilesStayWhereTheyAre() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        try world.file("Mushishi/Mushishi - 01 [1080p].mkv", in: world.mine)
        let single = try world.file("Mushishi - 02 [1080p].mkv", in: world.root.appendingPathComponent("Elsewhere"))
        try world.file("notes.txt", in: world.mine)
        try world.file(".hidden/Mushishi - 03 [1080p].mkv", in: world.mine)
        #expect(world.model.add([world.mine, URL(fileURLWithPath: single)]))
        #expect(!world.model.add([world.mine.appendingPathComponent("notes.txt")]))
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.episode) == [1, 2])
        #expect(world.model.anime.first?.files.contains(where: \.isDownload) == false)

        // Another video turns up by itself.
        try world.file("Mushishi/Mushishi - 04 [1080p].mkv", in: world.mine)
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.episode) == [1, 2, 4])
    }

    @Test func removingFromTheListLeavesTheFile() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let path = try world.file("Mushishi - 01 [1080p].mkv", in: world.mine)
        let own = try world.file("Mushishi - 02 [1080p].mkv")
        world.model.add([world.mine])
        await world.refresh()
        // A download can't be taken off the list, only deleted.
        world.model.removeFromLibrary(world.model.anime[0].files)
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.path) == [own])
        #expect(FileManager.default.fileExists(atPath: path))
        // Not back after a relaunch, but when it is added again.
        world.reopen()
        await world.refresh()
        #expect(world.model.anime.first?.files.count == 1)
        world.model.add([URL(fileURLWithPath: path)])
        await world.refresh()
        #expect(world.model.anime.first?.files.count == 2)
        world.model.removeFolder(world.mine.path)
        await world.refresh()
        #expect(world.model.folders.isEmpty)
        // It was also added by itself.
        #expect(world.model.anime.first?.files.count == 2)
    }

    @Test func unfinishedDownloadsAreLeftOut() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let streamed = try world.file("Mushishi - 01 [1080p].mkv"), kept = try world.file("Mushishi - 02 [1080p].mkv")
        let abandoned = try world.file("Mushishi - 03 [1080p].mkv")
        world.torrents = [world.video(streamed, progress: 0.5, mediaId: 1), world.video(kept, progress: 0.4, mediaId: 1, kept: true)]
        world.left = [abandoned: .init(mediaId: 1, isComplete: false)]
        await world.refresh()
        // What a removed torrent left unfinished can't be played, but it can be deleted.
        #expect(world.model.anime.first?.files.map(\.path) == [kept, abandoned])
        #expect(world.model.anime.first?.files.map(\.isDownloading) == [true, false])
        #expect(world.model.anime.first?.files.map(\.isIncomplete) == [false, true])
        #expect(world.model.anime.first?.nextFile([:])?.path == kept)
        #expect(world.model.source(for: "al:1:3", isOffline: true) == nil)
        #expect(world.model.trashable(world.model.anime[0].files).map(\.path) == [abandoned])
        #expect(world.model.progress == [kept: 0.4])
        #expect(world.model.source(for: "al:1:2", isOffline: true) == nil)

        // While its files are checked at launch, a finished one isn't taken for unfinished.
        world.torrents = [world.video(streamed, progress: 1, mediaId: 1)]
        await world.refresh()
        world.torrents = [world.video(streamed, progress: 0, mediaId: 1, checking: true)]
        await world.refresh()
        #expect(world.model.source(for: "al:1:1", isOffline: false)?.sourceId == "abc:0")
    }

    @Test func aMissingDriveIsNotADeletedFile() async throws {
        let world = try World()
        let gone = "/Volumes/No Such Drive \(UUID().uuidString)/Anime"
        let known = [gone + "/Mushishi - 01.mkv": LibraryRecord(root: gone, size: 5, added: .now, match: .init(mediaId: 1, episode: 1))]
        let request = LibraryScanner.Request(folders: [gone, world.mine.path], files: [], skipped: [], known: known, namesKnown: [])
        let result = await LibraryScanner.scan(request)
        #expect(result.records == known)
        #expect(result.unreachable == Set(known.keys))

        let deleted = [world.mine.path + "/Mushishi - 01.mkv": LibraryRecord(root: world.mine.path, size: 5, added: .now)]
        let second = await LibraryScanner.scan(.init(folders: [world.mine.path], files: [], skipped: [], known: deleted, namesKnown: []))
        #expect(second.records.isEmpty)
    }

    @Test func aChoiceGoesForTheWholeShow() async throws {
        let world = try World()
        world.add(1, "Something Else Entirely")
        let paths = try ["My Rip - 01.mkv", "My Rip - 02.mkv"].map { try world.file($0, in: world.mine) }
        world.model.add([world.mine])
        await world.refresh()
        #expect(world.model.unidentified.count == 2)
        // Tried a moment ago: not asked again.
        let asked = await world.asked.titles.count
        await world.refresh()
        #expect(await world.asked.titles.count == asked)

        world.model.choose(1, for: world.model.unidentified[0])
        await world.model.identify()
        #expect(world.model.anime.first?.files.map(\.path) == paths)
        #expect(world.model.anime.first?.files.map(\.episode) == [1, 2])
        // Also for the ones that come later.
        try world.file("My Rip - 03.mkv", in: world.mine)
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.episode) == [1, 2, 3])
        world.model.choose(nil, for: world.model.anime[0].files[0])
        await world.refresh()
        #expect(world.model.anime.isEmpty && world.model.unidentified.count == 3)
    }

    /// Titles are looked up seconds apart, and the user doesn't wait for that.
    @Test func aChoiceMadeMeanwhileWins() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        world.add(2, "Something Else Entirely")
        let path = try world.file("Mushishi - 01 [1080p].mkv")
        await world.model.scan()
        world.whileAsking = { world.model.choose(2, for: world.model.unidentified[0]) }
        await world.model.identify()
        #expect(world.model.anime.map(\.id) == [2])

        // Also over a lookup that finds nothing, and "none of these" over one that does.
        try world.file("Unheard Of - 01 [1080p].mkv")
        await world.model.scan()
        world.whileAsking = { world.model.choose(1, for: world.model.unidentified[0]) }
        await world.model.identify()
        #expect(world.model.anime.map(\.id) == [1, 2])
        world.model.choose(nil, for: world.model.anime[1].files[0])
        #expect(world.model.unidentified.map(\.path) == [path])
        await world.refresh()
        #expect(world.model.unidentified.map(\.path) == [path])
    }

    @Test func aChoiceMadeDuringAScanStays() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        world.add(2, "Something Else Entirely")
        for n in 1...300 { try world.file("Mushishi - \(n) [1080p].mkv", size: 1) }
        await world.refresh()
        #expect(world.model.anime.map(\.id) == [1])
        let scan = Task { await world.model.scan() }
        await Task.yield()
        world.model.choose(2, for: world.model.anime[0].files[0])
        #expect(world.model.anime.isEmpty)
        await scan.value
        #expect(world.model.anime.isEmpty)
        await world.model.identify()
        #expect(world.model.anime.map(\.id) == [2])
    }

    /// An entry AniList deleted holds up nothing else.
    @Test func aRefusedEntryIsPassedOver() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let gone = try world.file("Gone Show - 01 [1080p].mkv")
        try world.file("Mushishi - 01 [1080p].mkv")
        world.torrents = [world.video(gone, progress: 1, mediaId: 99)]
        world.deleted = [99]
        await world.refresh()
        #expect(world.model.anime.map(\.id) == [1])
        #expect(world.model.unidentified.map(\.path) == [gone])
    }

    /// ani.zip may fail for one anime only.
    @Test func anAnimeAniZipFailsOnHoldsUpNoOther() async throws {
        let world = try World()
        for (id, title) in [(1, "Alpha Show"), (2, "Mushishi"), (3, "Other Show")] { world.add(id, title) }
        for title in ["Alpha Show", "Mushishi", "Other Show"] { try world.file("\(title) - 01 [1080p].mkv") }
        world.aniZipFails = [1]
        await world.refresh()
        #expect(world.model.anime.map(\.id) == [2, 3])
        // Not taken for "not found", so the next round asks again.
        world.aniZipFails = []
        await world.model.identify()
        #expect(world.model.anime.map(\.id) == [1, 2, 3])
    }

    @Test func offlineItIsTriedAgainLater() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        try world.file("Mushishi - 01 [1080p].mkv")
        await world.asked.setFails(true)
        await world.refresh()
        #expect(world.model.unidentified.count == 1)
        await world.asked.setFails(false)
        await world.refresh()
        #expect(world.model.anime.first?.files.count == 1)
    }

    /// A private video's name is never sent anywhere.
    @Test func privateVideosAreNotLookedUp() async throws {
        let world = try World()
        try world.file("holiday 2024.mp4", in: world.mine)
        try world.file("IMG_4032.MOV", in: world.mine)
        world.model.add([world.mine])
        await world.refresh()
        #expect(world.model.unidentified.count == 2)
        #expect(await world.asked.titles.isEmpty)
    }

    /// What a torrent has, or left, outside the download folder: it was moved in Settings since.
    @Test func removingAFileElsewhereIsRemembered() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let old = world.root.appendingPathComponent("Old Downloads")
        let shared = try world.file("Mushishi - 01 [1080p].mkv", in: old), left = try world.file("Mushishi - 02 [1080p].mkv", in: old)
        world.torrents = [world.video(shared, progress: 1, mediaId: 1)]
        world.left = [left: .init(mediaId: 1, isComplete: true)]
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.path) == [shared, left])
        world.model.removeFromLibrary(world.model.anime[0].files)
        await world.refresh()
        #expect(world.model.anime.isEmpty)
        world.model.add([URL(fileURLWithPath: left)])
        await world.refresh()
        #expect(world.model.anime.first?.files.map(\.path) == [left])
        world.model.removeFromLibrary(world.model.anime[0].files)
        await world.refresh()
        #expect(world.model.anime.isEmpty)
    }

    // MARK: - Deleting

    /// The download folder can be one the user keeps videos in.
    @Test func whatTheUserAddedIsNeverTrashed() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let download = try world.file("Mushishi - 01 [1080p].mkv"), own = try world.file("Mine/Mushishi - 02 [1080p].mkv")
        let single = try world.file("Mushishi - 03 [1080p].mkv")
        // The download folder itself, or one around it, says nothing about what the user added.
        world.model.add([world.downloads.appendingPathComponent("Mine"), URL(fileURLWithPath: single), world.downloads, world.root])
        await world.refresh()
        let files = world.model.anime[0].files
        #expect(Set(files.map(\.path)) == [download, own, single])
        #expect(world.model.trashable(files).map(\.path) == [download])
        _ = world.model.moveToTrash(files)
        #expect(world.trashed == ["Mushishi - 01 [1080p].mkv"])
        world.model.removeFromLibrary(world.model.anime[0].files)
        await world.refresh()
        #expect(world.model.anime.isEmpty && FileManager.default.fileExists(atPath: own) && FileManager.default.fileExists(atPath: single))
    }

    @Test func onlyDownloadsGoToTheTrash() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let download = try world.file("Mushishi - 01 [1080p].mkv")
        let own = try world.file("Mushishi - 02 [1080p].mkv", in: world.mine)
        world.model.add([world.mine])
        await world.refresh()
        let files = world.model.anime[0].files
        #expect(world.model.trashable(files).map(\.path) == [download])
        #expect(world.model.moveToTrash(files).failed.isEmpty)
        #expect(world.trashed == ["Mushishi - 01 [1080p].mkv"])
        #expect(FileManager.default.fileExists(atPath: own))
        #expect(world.model.anime[0].files.map(\.path) == [own])
        // Downloaded again, it is listed again.
        try world.file("Mushishi - 01 [1080p].mkv")
        await world.refresh()
        #expect(world.model.anime[0].files.count == 2)
    }

    @Test func linksOutOfTheDownloadFolderAreRefused() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let own = try world.file("Mushishi - 02 [1080p].mkv", in: world.mine)
        let inside = try world.file("Mushishi - 01 [1080p].mkv")
        let manager = FileManager.default
        try manager.createSymbolicLink(at: world.downloads.appendingPathComponent("linked"), withDestinationURL: world.mine)
        try manager.createSymbolicLink(at: world.downloads.appendingPathComponent("Mushishi - 05 [1080p].mkv"), withDestinationURL: URL(fileURLWithPath: own))
        func isInside(_ path: String) -> Bool { LibraryModel.isReallyInside(URL(fileURLWithPath: path), world.downloads) }
        #expect(isInside(inside))
        #expect(!isInside(own))
        #expect(!isInside(world.downloads.path + "/linked/Mushishi - 02 [1080p].mkv"))
        #expect(!isInside(world.downloads.path + "/Mushishi - 05 [1080p].mkv"))
        #expect(!isInside(world.downloads.path + "/../Mine/Mushishi - 02 [1080p].mkv"))
        #expect(!isInside(world.downloads.path) && !isInside(world.mine.path))
        #expect(!LibraryModel.isReallyInside(URL(fileURLWithPath: own), URL(fileURLWithPath: "/")))

        // Were such a path listed all the same, it would stay.
        var file = LibraryFile(path: world.downloads.path + "/linked/Mushishi - 02 [1080p].mkv", size: 1, added: .now, isDownload: true,
                               isConnected: true, isDownloading: false)
        file.mediaId = 1
        #expect(world.model.moveToTrash([file]).failed == [file])
        #expect(manager.fileExists(atPath: own) && world.trashed.isEmpty)
        await world.refresh()
        #expect(world.model.anime[0].files.map(\.path) == [inside])
    }

    @Test func aFinishedTorrentGoesWithItsFileButNotAnUnfinishedOne() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let path = try world.file("Mushishi - 01 [1080p].mkv")
        var video = world.video(path, progress: 1, mediaId: 1)
        video.isTorrentDone = false
        world.torrents = [video]
        await world.refresh()
        #expect(world.model.trashable(world.model.anime[0].files).isEmpty)
        #expect(world.model.moveToTrash(world.model.anime[0].files).failed.isEmpty)
        #expect(world.removedTorrents.isEmpty && world.trashed.isEmpty)
        world.torrents = [world.video(path, progress: 1, mediaId: 1)]
        await world.refresh()
        #expect(world.model.hasTorrent(world.model.anime[0].files))
        // It would download the file again.
        world.torrentsStay = true
        #expect(world.model.moveToTrash(world.model.anime[0].files).failed.map(\.path) == [path])
        #expect(world.trashed.isEmpty && FileManager.default.fileExists(atPath: path))
        world.torrentsStay = false
        _ = world.model.moveToTrash(world.model.anime[0].files)
        #expect(world.removedTorrents == ["abc"] && world.trashed.count == 1)
    }

    /// On a drive without a Trash nothing is deleted instead.
    @Test func aFileThatCannotBeMovedStays() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let path = try world.file("Mushishi - 01 [1080p].mkv")
        await world.refresh()
        world.trashFails = true
        let result = world.model.moveToTrash(world.model.anime[0].files)
        #expect(result.failed.map(\.path) == [path] && result.error != nil)
        #expect(FileManager.default.fileExists(atPath: path) && world.model.anime.first?.files.count == 1)
        // Still noted as kept, or the clean-up at launch would delete it.
        #expect(world.gone.isEmpty)
        world.trashFails = false
        _ = world.model.moveToTrash(world.model.anime[0].files)
        #expect(world.gone == [path])
    }

    @Test func watchedEpisodesAreTheWatchedOnes() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        world.media[1]?.mediaListEntry = ALListEntry(id: 1, status: .current, progress: 3)
        for n in 1...6 { try world.file("Mushishi - 0\(n) [1080p].mkv") }
        try world.file("Mushishi - NCOP1 [1080p].mkv")
        world.history.setPlayed(true, "al:1:5")
        // Being watched again.
        world.history.record("al:1:2", position: 300, duration: 1400)
        await world.refresh()
        #expect(world.model.watched(world.model.anime[0].files).map(\.episode) == [1, 3, 5])
    }

    /// It is there what it was on the Mac, though its name says nothing, or something else.
    @Test func aCopyFromTheMacKeepsItsAnime() async throws {
        let world = try World()
        world.add(5, "Another Show")
        let path = try world.file("From Mac/Another Show - 03.mkv")
        // The folders were read before it was adopted.
        await world.refresh()
        world.model.adopt(path, .init(mediaId: 9, episode: 1), size: 1000)
        #expect(world.model.files(for: "al:9:1").map(\.path) == [path])
        await world.refresh()
        #expect(world.model.files(for: "al:9:1").map(\.path) == [path] && world.model.files(for: "al:5:3").isEmpty)
        #expect(world.model.trashable(world.model.files(for: "al:9:1")).count == 1)
    }

    // MARK: - Playing

    @Test func theMacIsAskedLast() async throws {
        let world = try World()
        world.add(1, "Kessoku")
        let path = try world.file("[ASW] Kessoku - 01 [1080p].mkv")
        await world.refresh()
        var asked: [String] = []
        world.model.elsewhere = { id in
            asked.append(id)
            return PlaybackSource(url: URL(string: "bocchiplayer-mac:///x")!, method: .directPlay, sourceId: "mac:x")
        }
        #expect(world.model.source(for: "al:1:1", isOffline: false)?.url.path == path)
        #expect(asked.isEmpty)
        #expect(world.model.source(for: "al:1:2", isOffline: false)?.sourceId == "mac:x")
        // A torrent just picked goes first, and what is only on the Mac isn't on this device.
        world.hasPick = true
        #expect(world.model.source(for: "al:1:2", isOffline: false) == nil)
        #expect(asked == ["al:1:2"])
        #expect(world.model.files(for: "al:1:2").isEmpty)
    }

    @Test func theFilePlaysUnlessSomethingWasPicked() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        let path = try world.file("Mushishi - 01 [1080p].mkv")
        await world.refresh()
        #expect(world.model.source(for: "al:1:1", isOffline: false)?.url.path == path)
        #expect(world.model.source(for: "al:1:2", isOffline: false) == nil)
        world.hasPick = true
        #expect(world.model.source(for: "al:1:1", isOffline: false) == nil)
        #expect(world.model.source(for: "al:1:1", isOffline: true)?.url.path == path)
        world.hasPick = false
        // Another torrent for it was started after the file came.
        world.unfinishedTorrent = Date().addingTimeInterval(60)
        #expect(world.model.source(for: "al:1:1", isOffline: false) == nil)
        world.unfinishedTorrent = .distantPast
        #expect(world.model.source(for: "al:1:1", isOffline: false) != nil)
        try FileManager.default.removeItem(atPath: path)
        #expect(world.model.source(for: "al:1:1", isOffline: false) == nil)
    }

    /// Of two files of an episode, the one double-clicked plays, once.
    @Test func theFileAskedForPlays() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        try world.file("[A] Mushishi - 01 [1080p].mkv")
        try world.file("[B] Mushishi - 01 [720p].mkv")
        await world.refresh()
        let files = world.model.files(for: "al:1:1")
        #expect(files.count == 2)
        world.hasPick = true
        for file in files {
            world.model.playNext(file)
            #expect(world.model.source(for: "al:1:1", isOffline: false)?.url.path == file.path)
        }
        #expect(world.model.source(for: "al:1:1", isOffline: false) == nil)
    }

    @Test func aFilmPlaysByItsOwnPage() async throws {
        let world = try World()
        world.add(1, "Kimi no Na wa", episodes: 1)
        world.media[1]?.format = "MOVIE"
        let path = try world.file("[Group] Kimi no Na wa [BD 1080p].mkv")
        await world.refresh()
        #expect(world.model.source(for: "al:1", isOffline: false)?.url.path == path)
    }

    @Test func aFileByItselfPlays() {
        let file = LocalFileID(path: "/tmp/a|b c.mkv")
        #expect(LocalFileID(file.id) == file)
        #expect(file.item.title == "a|b c.mkv" && file.source.url.path == "/tmp/a|b c.mkv")
        #expect(LocalFileID("al:1:2") == nil)
    }

    @Test func episodesLeftToWatchAreCounted() async throws {
        let world = try World()
        world.add(1, "Mushishi", episodes: 26)
        world.media[1]?.mediaListEntry = ALListEntry(id: 1, status: .current, progress: 2)
        for n in 1...4 { try world.file("Mushishi - 0\(n) [1080p].mkv") }
        world.history.setPlayed(true, "al:1:4")
        await world.refresh()
        #expect(world.model.anime.first?.unwatched == 1)
    }
}

@MainActor
@Suite struct LibraryListTests {
    private func file(_ episode: Int?, _ name: String = "", size: Int64 = 10, added: Double = 0, connected: Bool = true) -> LibraryFile {
        LibraryFile(path: "/l/\(name)\(episode.map(String.init) ?? "extra").mkv", size: size, added: Date(timeIntervalSince1970: added), quality: nil,
                    mediaId: 1, episode: episode, isDownload: true, isConnected: connected, isDownloading: false)
    }

    private func anime(_ id: Int, _ title: String, _ files: [LibraryFile]) -> LibraryAnime {
        LibraryAnime(id: id, media: ALMedia(id: id, title: ALTitle(romaji: title)), files: files, unwatched: 0)
    }

    private func item(_ episode: Int, played: Bool = false, resume: Double = 0, last: Double = 0) -> MediaItem {
        MediaItem(id: "al:1:\(episode)", title: "", kind: .episode, durationSeconds: 1400, resumePositionSeconds: resume, isPlayed: played,
                  lastPlayedDate: Date(timeIntervalSince1970: last))
    }

    @Test func sorting() {
        let list = [anime(1, "B", [file(1, size: 5, added: 9)]), anime(2, "a", [file(1, size: 7, added: 3)]), anime(3, "C", [file(1, size: 7, added: 5)])]
        #expect(LibrarySort.title.sorted(list, language: .romaji).map(\.id) == [2, 1, 3])
        #expect(LibrarySort.added.sorted(list, language: .romaji).map(\.id) == [1, 3, 2])
        #expect(LibrarySort.size.sorted(list, language: .romaji).map(\.id) == [2, 3, 1])
    }

    @Test func theNextEpisode() {
        let files = [file(1), file(2), file(3), file(4), file(nil)]
        let show = anime(1, "A", files)
        #expect(show.nextFile([:])?.episode == 1)
        #expect(show.nextFile([1: item(1, played: true), 2: item(2, played: true), 3: item(3), 4: item(4)])?.episode == 3)
        #expect(show.nextFile([1: item(1), 2: item(2, resume: 300, last: 1), 3: item(3, resume: 300, last: 2), 4: item(4)])?.episode == 3)
        #expect(show.nextFile([1: item(1, played: true), 2: item(2, played: true), 3: item(3, played: true), 4: item(4, played: true)])?.episode == 1)
        #expect(anime(1, "A", [file(1, connected: false)]).nextFile([:]) == nil)
    }

    @Test func aLongListShowsThePartAroundTheNextEpisode() {
        let files = (1...28).map { file($0) }
        #expect(LibraryAnime.window(of: files, around: files[9], count: 12).map(\.episode) == Array(9...20))
        #expect(LibraryAnime.window(of: files, around: files[27], count: 12).map(\.episode) == Array(17...28))
        #expect(LibraryAnime.window(of: files, around: nil, count: 12).map(\.episode) == Array(1...12))
        #expect(LibraryAnime.window(of: Array(files.prefix(12)), around: files[9], count: 12).count == 12)
    }

    /// On disk before AniList says it aired.
    @Test func anUnknownEpisodeGoesOnWhereItWasLeft() {
        let history = WatchHistory(url: nil)
        history.record("al:1:9", position: 300, duration: 1400)
        let item = LibraryActions.standIn(for: 9, of: ALMedia(id: 1, title: ALTitle(romaji: "A")), history: history.snapshot)
        #expect(item.id == "al:1:9" && item.resumePositionSeconds == 300 && item.durationSeconds == 1400 && !item.isPlayed)
        #expect(item.timeLeft == "18m left")
    }

    @Test func whatPlayIsCalled() {
        let show = anime(1, "A", [file(1), file(2)])
        #expect(show.playTitle(file(2), [2: item(2)]) == "Play Episode 2")
        #expect(show.playTitle(file(2), [2: item(2, resume: 300, last: 1)]) == "Resume Episode 2")
        #expect(show.playTitle(file(nil), [:]) == "Play")
    }

    @Test func theQuestionBeforeTheTrash() {
        let one = LibraryActions.TrashQuestion(files: [file(3)], anime: "Mushishi")
        #expect(one.title == "Move episode 3 of Mushishi to the Trash?")
        #expect(one.message.contains("once you empty the Trash") && !one.message.contains("torrents"))
        var other = file(1)
        other.mediaId = 2
        let many = LibraryActions.TrashQuestion(files: [file(1), file(2), other], areWatched: true, hasTorrent: true)
        #expect(many.title == "Move 3 watched episodes to the Trash?")
        #expect(many.message.contains("from 2 anime") && many.message.contains("torrents are removed too"))
        #expect(LibraryActions.TrashQuestion(files: [file(nil, "clip-")]).title == "Move “clip-extra.mkv” to the Trash?")
        // As on iOS, which has no Trash.
        let forGood = LibraryActions.TrashQuestion(files: [file(3)], anime: "Mushishi", isPermanent: true)
        #expect(forGood.title == "Delete episode 3 of Mushishi?")
        #expect(forGood.message.hasSuffix("can't be undone."))
    }

    @Test func aPagesRoute() {
        #expect(LibraryRoute.mediaId(LibraryRoute.item(42).id) == 42)
        #expect(LibraryRoute.mediaId("al:42") == nil)
        #expect(DetailRoute(for: LibraryRoute.item(42)).itemId == "library:42")
    }

    /// The name of a private video isn't searched for unless the user types it.
    @Test func choosingStartsWithTheTitleOfAReleaseOnly() {
        #expect(AnimeFinder.searchText(for: "/Users/me/Videos/birthday 2024.mov") == "")
        #expect(AnimeFinder.searchText(for: "/Users/me/Anime/[Group] Mushishi - 01 [1080p].mkv") == "Mushishi")
    }
}
