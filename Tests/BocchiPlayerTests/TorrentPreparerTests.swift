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

    private static func result(_ hash: String, _ title: String = "Show - 02") -> TorrentResult {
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
        let source = try session.service.playbackSource(for: handle, file: file, downloadOthers: true, startSeconds: 30)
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
