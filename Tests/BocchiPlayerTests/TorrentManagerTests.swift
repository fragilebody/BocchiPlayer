//
//  TorrentManagerTests.swift
//  BocchiPlayerTests
//
//  What the Torrents page's actions do to torrents and their files, with a torrent session of its own
//  that talks to nobody, in a folder of its own.
//

import Foundation
import Testing
@testable import BocchiPlayer
@testable import TorrentKit
import KitaCore

@MainActor
@Suite(.serialized) struct TorrentManagerTests {
    /// Finished torrents, their files, and a manager for them.
    @MainActor private final class Session {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("torrents-\(UUID().uuidString)")
        let downloads: URL
        let library: TorrentLibrary
        let service: TorrentService
        let manager: TorrentManager

        /// - Parameter isMoving: As on iOS, where `root` is the app's folder and has another path after an update.
        init(root: URL? = nil, isMoving: Bool = false) throws {
            let root = root ?? self.root
            downloads = root.appendingPathComponent("Downloads")
            let data = root.appendingPathComponent("Data")
            for folder in [downloads, data] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            var settings = TorrentSettings()
            settings.loopbackOnly = true
            settings.extraTrackers = ["udp://127.0.0.1:9/announce"]
            library = TorrentLibrary(folder: data, paths: StoredPaths(home: isMoving ? root.path : nil))
            service = TorrentService(settings: settings, folder: downloads)
            manager = TorrentManager(service: service, library: library, ownFolder: downloads, movesWithApp: isMoving)
        }

        var home: URL { downloads.deletingLastPathComponent() }

        /// A torrent of `names` that has all of them.
        func addFinished(_ name: String, files: [String] = [], mediaId: Int? = 1) async throws -> TorrentHandle {
            let url = downloads.appendingPathComponent(name)
            if files.isEmpty {
                try Data(repeating: 7, count: 40_000).write(to: url)
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                for file in files { try Data(repeating: 7, count: 40_000).write(to: url.appendingPathComponent(file)) }
            }
            let handle = try service.engine.add(.torrentFile(try TorrentEngine.makeTorrent(for: url, pieceSize: 16_384)), savePath: downloads)
            library.note(handle: handle, mediaId: mediaId, title: name)
            try await wait { handle.status.progress >= 1 && handle.status.state == .seeding }
            return handle
        }

        /// Writes the torrents' resume data, as the app does while it runs.
        func saveResumeData() async throws {
            let events = service.engine.events()
            var left = Set(service.engine.torrents.map(\.infoHash))
            for handle in service.engine.torrents { handle.requestResumeData() }
            for await event in events {
                guard case .resumeData(let hash, let data) = event else { continue }
                let url = try #require(library.resumeDataURL(hash))
                try data.write(to: url)
                left.remove(hash)
                if left.isEmpty { break }
            }
        }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("waited too long")
        }

        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: downloads.appendingPathComponent(name).path) }
    }

    @Test func removingWithFilesDeletesThem() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handle = try await session.addFinished("Show - 01.mkv")
        _ = try await session.addFinished("Show - 02.mkv")
        session.manager.remove(handle.infoHash, deleteFiles: true)
        try await session.wait { !session.exists("Show - 01.mkv") }
        #expect(session.exists("Show - 02.mkv"))
        #expect(session.library.leftFiles.isEmpty)
        #expect(session.library.entries.count == 1)
        session.service.engine.shutdown()
    }

    /// The clean-up at launch deleted them, in the app's own download folder.
    @Test func removingOnlyTheTorrentKeepsItsFilesAcrossLaunches() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let single = try await session.addFinished("Show - 01.mkv", mediaId: 5)
        let batch = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv"], mediaId: 6)
        try Data("x".utf8).write(to: session.downloads.appendingPathComponent("nobody's.mkv"))
        session.manager.remove(single.infoHash, deleteFiles: false)
        session.manager.remove(batch.infoHash, deleteFiles: false)
        #expect(session.library.entries.isEmpty)
        let left = session.library.leftFiles
        #expect(Set(left.keys.map { ($0 as NSString).lastPathComponent }) == ["Show - 01.mkv", "Batch - 01.mkv", "Batch - 02.mkv"])
        #expect(!left.values.contains { !$0.isComplete })
        #expect(left.first { $0.key.hasSuffix("Show - 01.mkv") }?.value.mediaId == 5)
        session.service.engine.shutdown()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: false)
        #expect(next.exists("Show - 01.mkv") && next.exists("Batch/Batch - 01.mkv") && next.exists("Batch/Batch - 02.mkv"))
        #expect(!next.exists("nobody's.mkv"))
        next.service.engine.shutdown()
    }

    /// iOS moves the app's folder when it updates the app. The clean-up at launch must not take what was kept for leftovers.
    @Test func keptFilesOutliveTheAppsFolderMoving() async throws {
        let session = try Session(isMoving: true)
        let kept = try await session.addFinished("Kept", files: ["Kept - 01.mkv", "Kept - 02.mkv"], mediaId: 5)
        let left = try await session.addFinished("Left - 01.mkv", mediaId: 6)
        _ = try await session.addFinished("Streamed - 01.mkv", mediaId: 7)
        session.library.setKeep(true, kept.infoHash)
        session.manager.remove(left.infoHash, deleteFiles: false)
        try Data("x".utf8).write(to: session.downloads.appendingPathComponent("nobody's.mkv"))
        try await session.saveResumeData()
        session.service.engine.shutdown()
        let moved = session.home.deletingLastPathComponent().appendingPathComponent("torrents-moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: session.home, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }

        let next = try Session(root: moved, isMoving: true)
        next.manager.restore(keepFiles: false)
        #expect(next.exists("Kept/Kept - 01.mkv") && next.exists("Kept/Kept - 02.mkv") && next.exists("Left - 01.mkv"))
        #expect(!next.exists("nobody's.mkv"))
        try await next.wait { !next.exists("Streamed - 01.mkv") }
        #expect(next.library.leftFiles.keys.map { $0 } == [next.downloads.appendingPathComponent("Left - 01.mkv").path])
        #expect(next.library.entries.keys.map { $0 } == [kept.infoHash])
        let restored = try #require(next.service.engine.torrent(infoHash: kept.infoHash))
        try await next.wait { restored.status.state == .seeding }
        #expect(restored.savePath.standardizedFileURL.path == next.downloads.standardizedFileURL.path)
        next.service.engine.shutdown()
    }

    // MARK: - When torrents may run (iOS)

    @Test func torrentsFollowTheRule() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let shared = try await session.addFinished("Show - 01.mkv")
        let paused = try await session.addFinished("Show - 02.mkv")
        session.manager.pause(paused.infoHash)
        session.manager.rule = TorrentRule()
        #expect(!shared.status.isPaused && !session.manager.isSuspended)

        // Seeding waits for Wi-Fi, also when the user allowed mobile data.
        session.manager.rule = TorrentRule(network: .mobile, allowsMobileData: true)
        try await session.wait { shared.status.isPaused }
        #expect(session.manager.waiting == [shared.infoHash] && !session.manager.isSuspended)
        session.manager.rule = TorrentRule(network: .mobile)
        #expect(session.manager.isSuspended)

        // The user's own pause stays.
        session.manager.rule = TorrentRule()
        try await session.wait { !shared.status.isPaused }
        #expect(paused.status.isPaused && session.manager.waiting.isEmpty && !session.manager.isSuspended)

        // Nothing goes on once the app is left, and one paused meanwhile stays so.
        session.manager.rule = TorrentRule(isAppOpen: false)
        #expect(session.manager.isSuspended)
        session.manager.pause(shared.infoHash)
        session.manager.rule = TorrentRule()
        try await Task.sleep(for: .milliseconds(200))
        #expect(shared.status.isPaused && !session.manager.isSuspended)
        session.service.engine.shutdown()
    }

    /// With the app left, iOS lets what is kept go on, and only that.
    @Test func onlyWhatIsKeptGoesOnWithATask() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handles = try ["Kept", "Streamed"].map { name in
            let folder = session.root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let video = folder.appendingPathComponent("\(name) - 01.mkv")
            try Data(repeating: 9, count: 300_000).write(to: video)
            return try session.service.engine.add(.torrentFile(TorrentEngine.makeTorrent(for: video, pieceSize: 16_384)), savePath: session.downloads)
        }
        session.library.note(handle: handles[0], mediaId: 1, title: "Kept", keep: true)
        session.library.note(handle: handles[1], mediaId: 2, title: "Streamed")
        try await session.wait { handles.allSatisfy { $0.status.state == .downloading } }
        session.manager.rule = TorrentRule(isAppOpen: false, hasTask: true)
        try await session.wait { handles[1].status.isPaused }
        #expect(!handles[0].status.isPaused && !session.manager.isSuspended)
        // On mobile data it waits too, and the list says so.
        session.manager.rule = TorrentRule(network: .mobile, allowsMobileData: true)
        try await session.wait { handles[0].status.isPaused }
        session.manager.rule = TorrentRule(network: .mobile)
        #expect(session.manager.rows.count == 2 && session.manager.rows.allSatisfy { $0.waitsFor == .wifi })
        // Opened without any network: held back, but not paused by the user.
        session.manager.rule = TorrentRule(network: .unknown)
        session.manager.isOffline = true
        #expect(session.manager.rows.allSatisfy { $0.waitsFor == .connection })
        // Lost while downloading.
        session.manager.isOffline = false
        session.manager.rule = TorrentRule()
        try await session.wait { !handles[0].status.isPaused }
        session.manager.isOffline = true
        #expect(session.manager.rows.allSatisfy { $0.waitsFor == .connection })
        session.manager.isOffline = false
        #expect(session.manager.rows.allSatisfy { !$0.isWaiting })
        session.service.engine.shutdown()
    }

    /// A batch of which nothing is there yet.
    private func addEmpty(_ name: String, to session: Session, keep: Bool = true) throws -> TorrentHandle {
        let folder = session.root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for number in 1...3 { try Data(repeating: UInt8(number), count: 100_000).write(to: folder.appendingPathComponent("\(name) - 0\(number).mkv")) }
        let handle = try session.service.engine.add(.torrentFile(TorrentEngine.makeTorrent(for: folder, pieceSize: 16_384)), savePath: session.downloads)
        session.library.note(handle: handle, mediaId: 1, title: name, keep: keep)
        return handle
    }

    private func stream(_ handle: TorrentHandle, _ index: Int) -> TorrentManager.Stream {
        TorrentManager.Stream(sourceId: "\(handle.infoHash):\(index)", hash: handle.infoHash, index: index)
    }

    /// On mobile data only the episode playing is downloaded, and the batch it is from doesn't pass for finished with it.
    @Test func mobileDataIsForTheEpisodePlaying() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let manager = session.manager, batch = try addEmpty("Batch", to: session), other = try addEmpty("Other", to: session)
        try await session.wait { batch.status.state == .downloading && other.status.state == .downloading }
        var watching = TorrentManager.Watching(stream: stream(batch, 0), isPlaying: true)
        manager.watching = { watching }
        manager.rule = TorrentRule(network: .mobile, allowsMobileData: true)
        try await session.wait { batch.status.totalWanted < 200_000 && other.status.isPaused }
        #expect(!batch.status.isPaused && manager.isNeededNow && session.library.entries[batch.infoHash]?.isNarrowed == true)
        #expect(manager.rows.first { $0.hash == batch.infoHash }?.isNarrowed == true)

        // Kept once more, it isn't all downloaded over mobile data.
        manager.setKeep(true, batch.infoHash)
        try await Task.sleep(for: .milliseconds(300))
        #expect(batch.status.totalWanted < 200_000)

        // Another is chosen: the one opened before has to wait, as it is.
        session.service.openedHash = batch.infoHash
        watching = TorrentManager.Watching(isOpening: true)
        session.service.openedHash = nil
        manager.follow()
        try await session.wait { batch.status.isPaused }
        #expect(batch.status.totalWanted < 200_000 && !manager.isNeededNow)
        session.service.openedHash = other.infoHash
        manager.follow()
        try await session.wait { !other.status.isPaused }
        #expect(manager.isNeededNow)

        // Back on Wi-Fi all of it is wanted.
        watching = TorrentManager.Watching()
        manager.rule = TorrentRule()
        try await session.wait { batch.status.totalWanted >= 300_000 && !batch.status.isPaused }
        #expect(session.library.entries[batch.infoHash]?.isNarrowed == nil)
        session.service.engine.shutdown()
    }

    /// Once the episode is all there, it would only be uploaded.
    @Test func aFinishedEpisodeIsntSharedOverMobileData() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handle = try await session.addFinished("Show - 01.mkv"), stream = stream(handle, 0)
        session.manager.watching = { .init(stream: stream, isPlaying: true) }
        session.manager.rule = TorrentRule(network: .mobile, allowsMobileData: true)
        try await session.wait { handle.status.isPaused }
        #expect(!session.manager.isNeededNow)
        session.service.engine.shutdown()
    }

    /// iOS suspends the app when it is left before the video plays, so the session stops first, and goes on with new sockets.
    @Test func openingAVideoStopsWithTheAppLeft() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handle = try addEmpty("Batch", to: session, keep: false)
        session.service.openedHash = handle.infoHash
        session.manager.watching = { .init(isOpening: true) }
        session.manager.rule = TorrentRule()
        #expect(session.manager.isNeededNow && !session.manager.isSuspended)
        session.manager.rule = TorrentRule(isAppOpen: false)
        #expect(session.manager.isSuspended)
        session.manager.rule = TorrentRule()
        try await session.wait { !handle.status.isPaused }
        #expect(!session.manager.isSuspended)
        session.service.engine.shutdown()
    }

    /// In picture in picture the next episode follows by itself: its torrent is joined while the last one plays, and
    /// opened after it ended.
    @Test func theNextEpisodeMayFollowWithTheAppLeft() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let manager = session.manager, service = session.service
        let last = try await session.addFinished("Show - 01.mkv")
        var watching = TorrentManager.Watching(stream: stream(last, 0), isPlaying: true)
        manager.watching = { watching }
        manager.rule = TorrentRule(isAppOpen: false)
        #expect(manager.isSuspended)
        let next = try addEmpty("Next", to: session, keep: false)
        service.preparedHash = next.infoHash
        manager.follow()
        #expect(!manager.isSuspended)

        watching = TorrentManager.Watching(isOpening: true)
        service.preparedHash = nil
        service.openedHash = next.infoHash
        manager.follow()
        #expect(!manager.isSuspended && manager.isNeededNow)
        // Nothing follows.
        watching = TorrentManager.Watching()
        manager.follow()
        #expect(manager.isSuspended)
        service.engine.shutdown()
    }

    /// The app ended while only one episode was wanted: at the next launch all are again.
    @Test func whatWaitedForWiFiIsWantedAfterARelaunch() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let batch = try addEmpty("Batch", to: session, keep: false)
        try await session.wait { batch.status.state == .downloading }
        batch.selectOnly(fileIndex: 0)
        session.library.setNarrowed(true, batch.infoHash)
        try await session.wait { batch.status.totalWanted < 200_000 }
        try await session.saveResumeData()
        session.service.engine.shutdown()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: true)
        let restored = try #require(next.service.engine.torrent(infoHash: batch.infoHash))
        try await next.wait { restored.status.totalWanted >= 300_000 }
        #expect(next.library.entries[batch.infoHash]?.isNarrowed == nil)
        next.service.engine.shutdown()
    }

    /// A magnet link's torrent isn't noted when it is played. Kept, it has to be there at the next launch.
    @Test func aTorrentFromAMagnetLinkCanBeKept() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handle = try await session.addFinished("Film.mkv")
        session.library.forget(handle.infoHash)
        session.manager.setKeep(true, handle.infoHash)
        #expect(session.library.isKept(handle.infoHash) && session.library.entries[handle.infoHash]?.title == "Film.mkv")
        try await session.saveResumeData()
        session.service.engine.shutdown()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: false)
        #expect(next.exists("Film.mkv") && next.service.engine.torrent(infoHash: handle.infoHash) != nil)
        next.service.engine.shutdown()
    }

    /// Paused before its files were looked through, a torrent doesn't pass for one that has nothing.
    @Test func aPausedTorrentStillHasToCheckItsFiles() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let file = session.downloads.appendingPathComponent("Show - 01.mkv")
        try Data(repeating: 7, count: 40_000).write(to: file)
        session.service.engine.suspend()
        let handle = try session.service.engine.add(.torrentFile(TorrentEngine.makeTorrent(for: file, pieceSize: 16_384)), savePath: session.downloads)
        handle.pause()
        try await session.wait { handle.status.isPaused && handle.status.isUnchecked }
        #expect(session.manager.videos.map(\.isChecking) == [true])
        session.service.engine.resume()
        handle.resume()
        try await session.wait { handle.status.progress >= 1 && !handle.status.isUnchecked }
        session.service.engine.shutdown()
    }

    /// Nothing is added, and no other joined, for a user who doesn't want to use mobile data.
    @Test func noTorrentGoesBeforeTheUserAgreed() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        session.service.askFirst = { throw CancellationError() }
        let magnet = "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40)
        await #expect(throws: CancellationError.self) { try await session.service.open(.magnet(magnet)) }
        TorrentPreparer(service: session.service).prepare(TorrentPreparerTests.result(String(repeating: "b", count: 40)))
        #expect(session.service.engine.torrents.isEmpty && session.service.preparedHash == nil)

        // What is on disk needs none.
        let done = try await session.addFinished("Show - 01.mkv")
        #expect(try await session.service.playbackSource(for: done, file: try #require(done.files.first)).input == nil)
        session.service.engine.shutdown()
    }

    /// Added again to stream another of its episodes, the batch is cleared at the next launch, but not what was to stay.
    @Test func filesToKeepOutliveTheirTorrentBeingAddedAgain() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let batch = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv", "Batch - 03.mkv"], mediaId: 6)
        let torrent = try TorrentEngine.makeTorrent(for: session.downloads.appendingPathComponent("Batch"), pieceSize: 16_384)
        session.manager.remove(batch.infoHash, deleteFiles: false)
        // Moved to the Trash since, then streamed again.
        let streamed = session.downloads.appendingPathComponent("Batch/Batch - 01.mkv")
        session.library.forgetLeftFiles([streamed.path])
        let again = try session.service.engine.add(.torrentFile(torrent), savePath: session.downloads)
        session.library.note(handle: again, mediaId: 6, title: "Batch")
        try await session.wait { again.status.state == .seeding }
        try await session.saveResumeData()
        session.service.engine.shutdown()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: false)
        try await next.wait { !next.exists("Batch/Batch - 01.mkv") }
        // libtorrent deletes on its own thread.
        try await Task.sleep(for: .milliseconds(500))
        #expect(next.exists("Batch/Batch - 02.mkv") && next.exists("Batch/Batch - 03.mkv"))
        #expect(next.library.entries.isEmpty && next.library.leftFiles.count == 2)
        next.service.engine.shutdown()
    }

    /// The notes are made anew then: a file can have been finished since, or deleted and only half streamed again.
    @Test func filesToKeepAreNotedAnew() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let batch = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv"], mediaId: 6)
        try await session.saveResumeData()
        let first = session.downloads.appendingPathComponent("Batch/Batch - 01.mkv"), second = session.downloads.appendingPathComponent("Batch/Batch - 02.mkv")
        #expect(session.library.leave([first.path: .init(mediaId: 6, isComplete: true), second.path: .init(mediaId: 6, isComplete: false)]))
        session.service.engine.shutdown()
        // As long as the whole, but empty.
        try Data().write(to: first)
        let file = try FileHandle(forWritingTo: first)
        try file.truncate(atOffset: 40_000)
        try file.close()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: false)
        #expect(next.library.entries[batch.infoHash] == nil)
        #expect(next.library.leftFiles == [first.path: .init(mediaId: 6, isComplete: false), second.path: .init(mediaId: 6, isComplete: true)])
        next.service.engine.shutdown()
    }

    /// Which of a streamed batch's files were to stay can't be told either.
    @Test func aStreamedTorrentLeavesItsFilesOnceTheNotesAreUnreadable() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        _ = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv"], mediaId: 6)
        try await session.saveResumeData()
        session.service.engine.shutdown()
        try Data("{ broken".utf8).write(to: session.home.appendingPathComponent("Data/left-files.json"))

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(next.exists("Batch/Batch - 01.mkv") && next.exists("Batch/Batch - 02.mkv"))
        #expect(next.library.entries.isEmpty && next.library.leftFiles.count == 2)
        next.service.engine.shutdown()
    }

    @Test func notesThatCannotBeSavedKeepTheTorrent() async throws {
        let session = try Session()
        let data = session.home.appendingPathComponent("Data")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data.path)
            try? FileManager.default.removeItem(at: session.home)
        }
        let handle = try await session.addFinished("Show - 01.mkv")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: data.path)
        #expect(!session.manager.remove(handle.infoHash, deleteFiles: false))
        AppState.shared.errorMessage = nil
        #expect(session.library.leftFiles.isEmpty && session.library.entries[handle.infoHash] != nil)
        #expect(session.service.engine.torrent(infoHash: handle.infoHash) != nil && session.exists("Show - 01.mkv"))
        session.service.engine.shutdown()
    }

    /// A torrent whose files are still being checked says none of them has anything yet.
    @Test func filesAreNotedWhileTheyAreChecked() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let url = session.downloads.appendingPathComponent("Show - 01.mkv")
        try Data(repeating: 7, count: 64_000_000).write(to: url)
        let torrent = try TorrentEngine.makeTorrent(for: url, pieceSize: 16_384)
        let handle = try session.service.engine.add(.torrentFile(torrent), savePath: session.downloads)
        session.library.note(handle: handle, mediaId: 1, title: "Show - 01.mkv")
        #expect(handle.status.progress < 1)
        session.manager.remove(handle.infoHash, deleteFiles: false)
        #expect(session.library.leftFiles == [url.path: .init(mediaId: 1, isComplete: true)])
        session.service.engine.shutdown()
    }

    @Test func aFileWithHolesIsNotComplete() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holes-\(UUID().uuidString).mkv")
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 1, count: 100_000))
        #expect(TorrentManager.bytesOnDisk(url) == 100_000)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 50_000_000)
        try file.close()
        #expect(try #require(TorrentManager.bytesOnDisk(url)) < 1_000_000)
        #expect(TorrentManager.bytesOnDisk(url.appendingPathExtension("missing")) == nil)
    }

    /// What was to stay can't be told then, at this launch or any later one.
    @Test func nothingIsClearedOnceTheNotesAreUnreadable() async throws {
        for name in ["left-files.json", "library.json"] {
            let session = try Session()
            defer { try? FileManager.default.removeItem(at: session.home) }
            try Data("x".utf8).write(to: session.downloads.appendingPathComponent("kept.mkv"))
            try Data("{ broken".utf8).write(to: session.home.appendingPathComponent("Data").appendingPathComponent(name))
            session.service.engine.shutdown()
            for _ in 0..<2 {
                let next = try Session(root: session.home)
                #expect(next.library.hasLostTrack)
                next.manager.restore(keepFiles: false)
                #expect(next.exists("kept.mkv"), "\(name)")
                // Written anew meanwhile.
                #expect(next.library.leave(["/elsewhere/a.mkv": .init(isComplete: true)]))
                next.service.engine.shutdown()
            }
        }
    }

    @Test func aPausedTorrentStaysPausedAfterARelaunch() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let paused = try await session.addFinished("Show - 01.mkv"), running = try await session.addFinished("Show - 02.mkv")
        session.manager.pause(paused.infoHash)
        try await session.wait { paused.status.isPaused }
        try await session.saveResumeData()
        session.service.engine.shutdown()

        let next = try Session(root: session.home)
        next.manager.restore(keepFiles: true)
        let pausedAgain = try #require(next.service.engine.torrent(infoHash: paused.infoHash))
        let runningAgain = try #require(next.service.engine.torrent(infoHash: running.infoHash))
        try await next.wait { pausedAgain.status.isPaused && runningAgain.status.progress >= 1 }
        #expect(!runningAgain.status.isPaused)
        next.manager.resume(paused.infoHash)
        #expect(next.library.entries[paused.infoHash]?.isPaused == nil)
        next.service.engine.shutdown()
    }

    @Test func keepingAFinishedTorrentLeavesItPaused() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let handle = try await session.addFinished("Show - 01.mkv")
        session.manager.pause(handle.infoHash)
        try await session.wait { handle.status.isPaused }
        session.manager.setKeep(true, handle.infoHash)
        try await Task.sleep(for: .milliseconds(300))
        #expect(handle.status.isPaused)
        #expect(session.library.isKept(handle.infoHash))
        session.service.engine.shutdown()
    }

    /// Of a batch only the episode played is wanted, so it counts as finished; keeping it wants the rest.
    @Test func keepingABatchDownloadsTheRestOfIt() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let made = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv"])
        let torrent = try TorrentEngine.makeTorrent(for: session.downloads.appendingPathComponent("Batch"), pieceSize: 16_384)
        session.manager.remove(made.infoHash, deleteFiles: true)
        try await session.wait { !session.exists("Batch/Batch - 01.mkv") }
        let handle = try session.service.engine.add(.torrentFile(torrent), savePath: session.downloads)
        session.library.note(handle: handle, mediaId: 1, title: "Batch")
        session.manager.pause(handle.infoHash)
        try await session.wait { handle.status.isPaused }
        session.manager.setKeep(true, handle.infoHash)
        try await session.wait { !handle.status.isPaused }
        #expect(session.library.entries[handle.infoHash]?.isPaused == nil)
        session.service.engine.shutdown()
    }

    @Test func finderIsShownTheFolderOrFile() async throws {
        let session = try Session()
        defer { try? FileManager.default.removeItem(at: session.home) }
        let single = try await session.addFinished("Show - 01.mkv")
        let batch = try await session.addFinished("Batch", files: ["Batch - 01.mkv", "Batch - 02.mkv"])
        #expect(session.manager.itemsOnDisk(of: single.infoHash).map(\.lastPathComponent) == ["Show - 01.mkv"])
        #expect(session.manager.itemsOnDisk(of: batch.infoHash).map(\.lastPathComponent) == ["Batch"])
        try FileManager.default.removeItem(at: session.downloads.appendingPathComponent("Show - 01.mkv"))
        #expect(session.manager.itemsOnDisk(of: single.infoHash).isEmpty)
        #expect(session.manager.itemsOnDisk(of: "unknown").isEmpty)
        session.service.engine.shutdown()
    }

    @Test func aResumedTorrentIsSparedFromBothLimits() {
        let seeding = [("a", 0.5), ("b", 1.2), ("c", 1.8), ("d", 2.5)]
        // "d" is over the ratio and "c" shares the most, but the user resumed both. They still count.
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 3, maxRatio: 2, resumed: ["c", "d"]) == ["b"])
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 1, maxRatio: 0, resumed: ["a", "b", "c", "d"]).isEmpty)
    }

    @Test func onlyLeftFilesInTheFolderAreClaimed() {
        let folder = URL(fileURLWithPath: "/tmp/Downloads")
        let names = TorrentManager.names(ofFiles: ["/tmp/Downloads/a.mkv", "/tmp/Downloads/Batch/x/b.mkv", "/tmp/Downloads2/c.mkv",
                                                   "/tmp/Downloads/../d.mkv"], in: folder)
        #expect(names == ["a.mkv", "Batch"])
    }
}
