//
//  TorrentPreparerTests.swift
//  BocchiPlayerTests
//
//  Joining a torrent before it is chosen, and what makes room for the one that streams. The sessions talk
//  to nobody but each other.
//

import Foundation
import Testing
@testable import BocchiPlayer
@testable import TorrentKit
import KitaCore

@MainActor
@Suite(.serialized) struct TorrentPreparerTests {
    @MainActor private final class Session {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("preparer-\(UUID().uuidString)")
        let downloads: URL
        let library: TorrentLibrary
        let service: TorrentService
        let manager: TorrentManager
        let preparer: TorrentPreparer

        init() throws {
            downloads = root.appendingPathComponent("Downloads")
            let data = root.appendingPathComponent("Data")
            for folder in [downloads, data] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            library = TorrentLibrary(folder: data)
            service = TorrentService(settings: Self.settings, folder: downloads)
            manager = TorrentManager(service: service, library: library, ownFolder: downloads)
            preparer = TorrentPreparer(service: service)
        }

        static var settings: TorrentSettings {
            var settings = TorrentSettings()
            settings.loopbackOnly = true
            settings.extraTrackers = ["udp://127.0.0.1:9/announce"]
            return settings
        }

        func end() {
            service.engine.shutdown()
            try? FileManager.default.removeItem(at: root)
        }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("waited too long")
        }
    }

    static func result(_ hash: String, _ title: String = "Show - 02") -> TorrentResult {
        TorrentResult(title: title, link: "magnet:?xt=urn:btih:\(hash)", hash: hash, seeders: 5)
    }
    private static let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)

    @Test func oneAtATimeAndNoneOfTheUsers() throws {
        let session = try Session()
        defer { session.end() }
        let engine = session.service.engine
        session.preparer.prepare(Self.result(Self.a))
        #expect(session.service.preparedHash == Self.a)
        #expect(engine.torrents.map(\.infoHash) == [Self.a] && session.service.torrents.isEmpty)
        // The Torrents page leaves it out.
        session.manager.restore(keepFiles: true)
        #expect(session.manager.rows.isEmpty)

        // Another turned out better.
        session.preparer.prepare(Self.result(Self.b))
        #expect(engine.torrents.map(\.infoHash) == [Self.b] && session.service.preparedHash == Self.b)
        session.preparer.drop()
        #expect(engine.torrents.isEmpty && session.service.preparedHash == nil)
        session.preparer.drop()

        // Chosen: it stays, as the user's.
        session.preparer.prepare(Self.result(Self.a))
        session.preparer.take(Self.result(Self.a.uppercased()))
        #expect(session.service.preparedHash == nil && session.service.torrents.map(\.infoHash) == [Self.a])
        session.preparer.drop()
        // One that is there already isn't prepared, nor removed.
        session.preparer.prepare(Self.result(Self.a))
        #expect(session.service.preparedHash == nil)
        session.preparer.drop()
        #expect(engine.torrents.map(\.infoHash) == [Self.a])

        // Something else was chosen.
        session.preparer.prepare(Self.result(Self.b))
        session.preparer.take(Self.result(String(repeating: "c", count: 40)))
        #expect(engine.torrents.map(\.infoHash) == [Self.a])
    }

    @Test func theNextEpisodesGoesWhenItIsNotNext() throws {
        let session = try Session()
        defer { session.end() }
        let items = (playing: "al:1:1", next: "al:1:2")
        func prepared(after current: String?, isPlaying: Bool) -> Bool {
            session.preparer.prepare(Self.result(Self.a), between: items)
            session.preparer.check(current: current, isPlaying: isPlaying)
            return session.service.preparedHash != nil
        }
        #expect(prepared(after: "al:1:1", isPlaying: true))
        #expect(prepared(after: "al:1:2", isPlaying: false)) // its torrent is being chosen
        #expect(!prepared(after: "al:1:2", isPlaying: true)) // from something else
        #expect(!prepared(after: "al:7:1", isPlaying: false))
        #expect(!prepared(after: nil, isPlaying: false))
        // The picker's own isn't touched, also when it goes on with the next episode's.
        session.preparer.prepare(Self.result(Self.a), between: items)
        session.preparer.prepare(Self.result(Self.a))
        session.preparer.check(current: nil, isPlaying: false)
        #expect(session.service.preparedHash == Self.a)
    }

    /// However it comes to play or to be kept, one that was prepared is the user's from then on.
    @Test func aPreparedOneThatIsUsedStays() async throws {
        let session = try Session()
        defer { session.end() }
        let items = (playing: "al:1:1", next: "al:1:2")
        let video = session.root.appendingPathComponent("Show - 02.mkv")
        try Data(repeating: 7, count: 300_000).write(to: video)
        let torrent = try TorrentEngine.makeTorrent(for: video, pieceSize: 16_384)
        let seeder = TorrentEngine(settings: Session.settings)
        defer { seeder.shutdown() }
        let seeding = try seeder.add(.torrentFile(torrent), savePath: session.root)
        try await session.wait { seeding.status.state == .seeding }

        // The next episode's plays as the torrent the anime played from before: nobody picks it.
        session.preparer.prepare(Self.result(seeding.infoHash), between: items)
        let handle = try #require(session.service.engine.torrent(infoHash: seeding.infoHash))
        handle.connectPeer(host: "127.0.0.1", port: seeder.listenPort)
        try await session.wait { handle.hasMetadata }
        #expect(session.service.torrents.isEmpty)
        _ = try await session.service.playbackSource(for: handle, file: try #require(handle.files.first))
        session.preparer.check(current: items.next, isPlaying: true)
        #expect(session.service.torrents == [handle])

        // "Keep on Disk", before its file list is there.
        session.preparer.prepare(Self.result(Self.a), between: items)
        let kept = try session.service.add(.magnet("magnet:?xt=urn:btih:\(Self.a)"))
        session.preparer.check(current: "al:7:1", isPlaying: true)
        #expect(Set(session.service.torrents.map(\.infoHash)) == [handle.infoHash, kept.infoHash])
    }

    /// A second picker takes the place of the first one, and of what that had prepared.
    @Test func aReplacedPickerLeavesNothingBehind() async throws {
        let session = try Session()
        defer { session.end() }
        let request = try SeanimeTorrentTests.request(), found = Self.result(Self.a)
        let sources = [SeanimeTorrentTests.FakeSource(id: "a", name: "A", answer: .success([found]))]
        let search = SourceSearch(sources, request) { $0 }
        await search.untilComplete()
        let presenter = TorrentPickerPresenter(preparer: session.preparer)
        let first = Task { try await presenter.pick(media: request.media, episode: 3, search: search, autoplay: true) }
        try await session.wait { presenter.request != nil }
        session.preparer.prepare(found)
        let firstID = presenter.request?.id
        let second = Task { try await presenter.pick(media: request.media, episode: 3, search: search, autoplay: false) }
        try await session.wait { presenter.request?.id != firstID && presenter.request != nil }
        #expect(session.service.preparedHash == nil && session.service.engine.torrents.isEmpty)
        await #expect(throws: CancellationError.self) { try await first.value }
        // One that is chosen goes on.
        session.preparer.prepare(found)
        presenter.finish(found)
        #expect(try await second.value == found && session.service.preparedHash == Self.a)
    }

    /// SwiftUI empties `request` before it says that the sheet is gone: playback would wait forever.
    @Test func aPickerPulledDownIsCancelled() async throws {
        let session = try Session()
        defer { session.end() }
        let request = try SeanimeTorrentTests.request(), found = Self.result(Self.a)
        let search = SourceSearch([SeanimeTorrentTests.FakeSource(id: "a", name: "A", answer: .success([found]))], request) { $0 }
        await search.untilComplete()
        let presenter = TorrentPickerPresenter(preparer: session.preparer)
        let pick = Task { try await presenter.pick(media: request.media, episode: 3, search: search, autoplay: true) }
        try await session.wait { presenter.request != nil }
        session.preparer.prepare(found)
        // Told late about one closed before.
        presenter.sheetClosed()
        #expect(presenter.request != nil)
        presenter.request = nil
        presenter.sheetClosed()
        await #expect(throws: CancellationError.self) { try await pick.value }
        #expect(session.service.preparedHash == nil)
    }

    // MARK: - Another torrent instead

    /// What a torrent gave up on said doesn't show over the next one, for the same episode too.
    @Test func theLastTorrentsStatusEndsWhenAnotherIsPrepared() async throws {
        let session = try Session()
        defer { session.end() }
        let video = session.root.appendingPathComponent("Show - 02.mkv")
        try Data(repeating: 7, count: 300_000).write(to: video)
        let handle = try session.service.engine.add(.torrentFile(TorrentEngine.makeTorrent(for: video, pieceSize: 16_384)), savePath: session.downloads)
        try await session.wait { handle.hasMetadata }
        let playback = PlaybackManager.shared
        defer { playback.preparationMessage = nil }
        let attempt = BufferingStatus.Attempt(generation: playback.openGeneration)
        BufferingStatus.begin(attempt)
        BufferingStatus.watch(handle, file: try #require(handle.files.first))
        try await session.wait { playback.preparationMessage?.contains("0 peers") == true }

        playback.preparationAction = .init(title: "Try Another Torrent") {}
        // An attempt the user has left changes nothing any more.
        let left = BufferingStatus.Attempt(generation: playback.openGeneration - 1)
        #expect(attempt.isCurrent && !left.isCurrent)
        BufferingStatus.begin(left)
        #expect(playback.preparationAction != nil)
        BufferingStatus.begin(attempt)
        #expect(playback.preparationAction == nil)
        playback.preparationMessage = "Finding peers…"
        try await Task.sleep(for: .milliseconds(700))
        #expect(playback.preparationMessage == "Finding peers…")
    }

    /// Its other episodes come from another torrent, until the app quits. What it has all of still plays.
    @Test func oneThatGaveNothingIsNotTakenAgain() async throws {
        let session = try Session()
        defer { session.end() }
        let request = try SeanimeTorrentTests.request()
        // Two batches the anime played from, without anyone to download them from.
        var hashes: [String] = []
        for name in ["Dead", "Other"] {
            let folder = session.root.appendingPathComponent("Made/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for episode in ["03", "04"] { try Data((name + episode).utf8).write(to: folder.appendingPathComponent("[Group] Bocchi - \(episode).mkv")) }
            let handle = try session.service.add(.torrentFile(TorrentEngine.makeTorrent(for: folder, pieceSize: 16_384)))
            try await session.wait { handle.hasMetadata && handle.status.state == .downloading }
            hashes.append(handle.infoHash)
        }
        let file = session.root.appendingPathComponent("chosen.json")
        let chosen = hashes.map { SourceResolver.ChosenTorrent(hash: $0, magnet: "", title: $0, isBatch: true) }
        try JSONEncoder().encode(["130003": chosen]).write(to: file)
        func resolver() -> SourceResolver { SourceResolver(torrents: session.service, sources: { [] }, file: file) }
        let first = resolver()
        #expect(first.unfinishedTorrent(for: request.media, episode: 4, zip: nil) == hashes[0])
        first.giveUp(hashes[0])
        #expect(first.unfinishedTorrent(for: request.media, episode: 4, zip: nil) == hashes[1])
        // One kept on disk may well go on tomorrow.
        #expect(resolver().unfinishedTorrent(for: request.media, episode: 4, zip: nil) == hashes[0])

        // Paused before it looked at what is on disk, it doesn't stand in the way of a file that is there.
        session.service.engine.suspend()
        let folder = session.downloads.appendingPathComponent("Unchecked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let episode = folder.appendingPathComponent("[Group] Bocchi - 04.mkv")
        try Data(repeating: 7, count: 40_000).write(to: episode)
        let torrent = try TorrentEngine.makeTorrent(for: folder, pieceSize: 16_384)
        // Not what the torrent has, which only the check finds out.
        try Data(repeating: 8, count: 40_000).write(to: episode)
        let unchecked = try session.service.add(.torrentFile(torrent))
        unchecked.pause()
        try await session.wait { unchecked.status.isPaused && unchecked.status.isUnchecked }
        let only = session.root.appendingPathComponent("unchecked.json")
        try JSONEncoder().encode(["130003": [SourceResolver.ChosenTorrent(hash: unchecked.infoHash, magnet: "", title: "Unchecked", isBatch: true)]]).write(to: only)
        let later = SourceResolver(torrents: session.service, sources: { [] }, file: only)
        #expect(later.unfinishedTorrent(for: request.media, episode: 4, zip: nil) == nil)
        session.service.engine.resume()
        unchecked.resume()
        try await session.wait { !unchecked.status.isUnchecked }
        #expect(later.unfinishedTorrent(for: request.media, episode: 4, zip: nil) == unchecked.infoHash)

        // However many seeders it claims to have. Alone, it is still offered.
        var dead = Self.result(Self.a, "Batch"), alive = Self.result(Self.b, "Other")
        (dead.seeders, alive.seeders) = (500, 2)
        let sources = [SeanimeTorrentTests.FakeSource(id: "a", name: "A", answer: .success([dead, alive]))]
        let search = SourceSearch(sources, request, avoiding: [Self.a]) { $0 }
        await search.untilComplete()
        #expect(search.results.map(\.hash) == [Self.b, Self.a] && search.best?.hash == Self.b)
        search.avoiding = []
        #expect(search.best?.hash == Self.a)
        #expect(TorrentRanker.ranked([dead], preferences: request.preferences, avoiding: [Self.a]).count == 1)
    }

    /// The user closed the player, or went on to something else, while an episode was being looked for: its
    /// picker doesn't open over what plays now, nor does it take what was picked for the newer attempt.
    @Test func anAttemptTheUserLeftOpensNothing() async throws {
        let session = try Session()
        defer { session.end() }
        final class NoNetwork: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
            override func stopLoading() {}
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetwork.self]
        let zip = AniZipClient(session: URLSession(configuration: config), folder: nil, aniDBID: { _ in nil })
        let request = try SeanimeTorrentTests.request(), found = Self.result(Self.a), playback = PlaybackManager.shared
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let source = SeanimeTorrentTests.FakeSource(id: "a", name: "A", answer: .success([]), later: (Task { for await _ in gate {} }, [found]))
        var asked = 0
        let resolver = SourceResolver(torrents: session.service, sources: { asked += 1; return [source] }, aniZip: zip,
                                      file: session.root.appendingPathComponent("chosen.json"))
        let generation = playback.openGeneration
        let looking = Task { try await resolver.playbackSource(for: request.media, episode: 3, request: .init(generation: generation)) }
        // Once for how many there are, and once to ask them.
        try await session.wait { asked == 2 }
        playback.stopPlayback()
        open.finish()
        await #expect(throws: CancellationError.self) { try await looking.value }
        #expect(TorrentPickerPresenter.shared.request == nil && resolver.keptSearch(mediaId: request.media.id, episode: 3) == nil)
        #expect(session.service.engine.torrents.isEmpty)

        resolver.override(found, mediaId: request.media.id, episode: 3)
        await #expect(throws: CancellationError.self) {
            try await resolver.playbackSource(for: request.media, episode: 3, request: .init(generation: generation))
        }
        #expect(resolver.hasPick(mediaId: request.media.id, episode: 3) && session.service.engine.torrents.isEmpty)

        // What its picker had prepared goes with it, and nothing else.
        session.preparer.prepare(found)
        session.preparer.leave(Self.result(Self.b))
        #expect(session.service.preparedHash == Self.a)
        session.preparer.leave(found)
        #expect(session.service.engine.torrents.isEmpty)
    }

    /// "Try Another Torrent" shows what the slower sources found, too.
    @Test func aKeptSearchGoesOnAfterThePick() async throws {
        let session = try Session()
        defer { session.end() }
        let request = try SeanimeTorrentTests.request()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let quick = Self.result(Self.a, "Quick"), late = Self.result(Self.b, "Late")
        func source(_ wait: Task<Void, Never>) -> SeanimeTorrentTests.FakeSource {
            .init(id: "a", name: "A", answer: .success([quick]), later: (wait, [late]))
        }
        let resolver = SourceResolver.shared, presenter = TorrentPickerPresenter(preparer: session.preparer)
        let search = SourceSearch([source(Task { for await _ in gate {} })], request) { $0 }
        await search.untilReady()
        resolver.keep(search, mediaId: 130003, episode: 3)
        let picking = Task { try await presenter.pick(media: request.media, episode: 3, search: search, autoplay: false) }
        try await session.wait { presenter.request != nil }
        presenter.finish(quick)
        _ = try await picking.value
        open.finish()
        await search.untilComplete()
        #expect(Set(search.results.map(\.title)) == ["Quick", "Late"])
        #expect(resolver.keptSearch(mediaId: 130003, episode: 3) === search && resolver.keptSearch(mediaId: 130003, episode: 4) == nil)

        // Another search takes its place, and leaves the first one alone. One cut short isn't used.
        let (gate2, open2) = AsyncStream.makeStream(of: Void.self)
        let short = SourceSearch([source(Task { for await _ in gate2 {} })], request) { $0 }
        await short.untilReady()
        resolver.keep(short, mediaId: 130003, episode: 3)
        #expect(!search.isCancelled) // it was done
        short.cancel()
        #expect(resolver.keptSearch(mediaId: 130003, episode: 3) == nil)
        open2.finish()
    }

    @Test func aPreparedBatchPlaysWithTheRestOfItOnceChosen() async throws {
        let session = try Session()
        defer { session.end() }
        // Someone who has it.
        let seed = session.root.appendingPathComponent("Seed/Batch")
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        for name in ["Batch - 01.mkv", "Batch - 02.mkv"] { try Data(repeating: 7, count: 300_000).write(to: seed.appendingPathComponent(name)) }
        let torrent = try TorrentEngine.makeTorrent(for: seed, pieceSize: 16_384)
        let seeder = TorrentEngine(settings: Session.settings)
        defer { seeder.shutdown() }
        let seeding = try seeder.add(.torrentFile(torrent), savePath: seed.deletingLastPathComponent())
        try await session.wait { seeding.status.state == .seeding }

        let picked = Self.result(seeding.infoHash, "Batch")
        // For the next episode at first, and then in the picker.
        session.preparer.prepare(picked, between: ("al:1:1", "al:1:2"))
        let handle = try #require(session.service.engine.torrent(infoHash: seeding.infoHash))
        handle.connectPeer(host: "127.0.0.1", port: seeder.listenPort)
        try await session.wait { handle.hasMetadata }
        try await Task.sleep(for: .milliseconds(700))
        #expect(handle.status.totalDownloaded == 0 && handle.status.peers == 1)
        // Its peers hear that we want data only once the picker counts down, and no longer when that stops.
        session.preparer.setIsAboutToPlay(true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(handle.askedPeers == 0)
        session.preparer.prepare(picked)
        session.preparer.setIsAboutToPlay(true)
        try await session.wait { handle.readyPeers == 1 }
        session.preparer.setIsAboutToPlay(false)
        try await session.wait { handle.askedPeers == 0 }
        session.preparer.setIsAboutToPlay(true)
        try await session.wait { handle.readyPeers == 1 }
        #expect(handle.status.totalDownloaded == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.downloads.path).isEmpty)

        session.preparer.take(picked)
        let opened = try await session.service.open(.magnet(picked.link))
        #expect(opened == handle)
        let file = try #require(handle.files.first { $0.name.contains("02") })
        let source = try await session.service.playbackSource(for: handle, file: file, downloadOthers: true, startSeconds: 30)
        #expect(source.input != nil && source.sourceId == "\(handle.infoHash):\(file.index)")
        // Both of its files, though none was wanted while it was prepared.
        try await session.wait { handle.files.allSatisfy { $0.progress >= 1 } }
        // Not an .mkv inside: the player is to open it as it is.
        let late = try #require(source.input?.lateFonts)
        #expect(await !late.isAvailable())
        #expect(await late.fonts().isEmpty)
    }

    @Test func otherDownloadsMakeRoomForTheStream() throws {
        let session = try Session()
        defer { session.end() }
        for hash in [Self.a, Self.b] { _ = try session.service.engine.add(.magnet("magnet:?xt=urn:btih:\(hash)"), savePath: session.downloads) }
        let paused = String(repeating: "c", count: 40)
        try session.service.engine.add(.magnet("magnet:?xt=urn:btih:\(paused)"), savePath: session.downloads).pause()
        session.manager.holdOthers(than: Self.a)
        #expect(session.manager.held == [Self.b])
        session.manager.holdOthers(than: Self.b)
        #expect(session.manager.held == [Self.a])
        session.manager.holdOthers(than: nil)
        #expect(session.manager.held.isEmpty)
    }

    @Test func theNextEpisodeIsLookedForInTheLastMinutes() {
        #expect(!NextEpisodeFinder.isDue(position: 1000, duration: 1420))
        #expect(NextEpisodeFinder.isDue(position: 1241, duration: 1420))
        #expect(NextEpisodeFinder.isDue(position: 1420, duration: 1420))
        #expect(!NextEpisodeFinder.isDue(position: 10, duration: 170)) // a short: all of it would be the end
        #expect(!NextEpisodeFinder.isDue(position: 0, duration: 0))
    }

    @Test func theSessionsMemoryIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("session.plist")
        #expect(TorrentSessionMemory(contentsOf: file) == TorrentSessionMemory())

        let first = TorrentService(settings: Session.settings, folder: folder, memoryFile: file)
        for _ in 0..<100 where first.engine.listenPort == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let port = first.engine.listenPort
        first.remember()
        first.engine.shutdown()
        let known = TorrentSessionMemory(contentsOf: file)
        #expect(port > 0 && known.port == port && known.dhtState?.isEmpty == false)

        // The next one has the same port, also after a change in Settings.
        let second = TorrentService(settings: Session.settings, folder: folder, memoryFile: file)
        defer { second.engine.shutdown() }
        for _ in 0..<100 where second.engine.listenPort != port { try await Task.sleep(for: .milliseconds(50)) }
        #expect(second.engine.listenPort == port)
        second.apply(Session.settings)
        try await Task.sleep(for: .milliseconds(300))
        #expect(second.engine.listenPort == port)

        try Data("broken".utf8).write(to: file)
        #expect(TorrentSessionMemory(contentsOf: file) == TorrentSessionMemory())
    }
}
