//
//  TorrentCleanupTests.swift
//  BocchiPlayerTests
//
//  The launch sweep of the download folder: what torrents own is kept, the rest is found.
//

import Foundation
import Testing
@testable import BocchiPlayer
import TorrentKit

@Suite struct TorrentCleanupTests {
    @Test func namesComeFromEachFilesTopFolderAndThePartFile() {
        let names = TorrentManager.claimedNames([
            ("abc", ["[Group] Show - 01.mkv"]),
            ("def", ["[Group] Show (Batch)/Show - 01.mkv", "[Group] Show (Batch)/Extras/NCOP.mkv"]),
        ])
        #expect(names == [".abc.parts", "[Group] Show - 01.mkv", ".def.parts", "[Group] Show (Batch)"])
    }

    @Test func onlyUnclaimedItemsAreOrphans() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("Kept Batch"), withIntermediateDirectories: true)
        for name in ["kept.mkv", "left.mkv", ".abc.parts", ".old.parts", ".DS_Store"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        try fm.createDirectory(at: folder.appendingPathComponent("Left Batch"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }

        let orphans = TorrentManager.orphans(in: folder, claimed: ["kept.mkv", "Kept Batch", ".abc.parts"])
        #expect(Set(orphans.map(\.lastPathComponent)) == ["left.mkv", ".old.parts", "Left Batch"])
    }

    /// A torrent comes back where its files are, even after Settings moved new downloads elsewhere.
    @Test func resumeDataKeepsItsFolder() {
        let path = "/Volumes/Anime/Torrents"
        let data = Data("d11:file-formati1e9:save_path\(path.utf8.count):\(path)e".utf8)
        #expect(TorrentManager.savePath(inResumeData: data)?.path == path)
        #expect(TorrentManager.savePath(inResumeData: Data("d11:file-formati1ee".utf8)) == nil)
        #expect(TorrentManager.savePath(inResumeData: Data("junk".utf8)) == nil)
    }

    @Test func seedingRatioLimitPausesTorrentsAtOrAboveThreshold() {
        let seeding = [("a", 0.5), ("b", 2.0), ("c", 2.7), ("d", 1.99)]
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 5, maxRatio: 2.0) == ["b", "c"])
        // Zero means no ratio limit.
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 5, maxRatio: 0).isEmpty)
        // Playing torrent and manually resumed torrents are spared from the ratio limit.
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 5, maxRatio: 2.0,
                                               playing: "b", resumed: ["c"]).isEmpty)
    }

    /// A torrent whose file list has just come says "finished" while nothing is selected of it.
    @Test func oneThatWantsNothingYetIsNotDone() {
        #expect(!TorrentManager.isDone(TorrentStatus(name: "a", state: .finished)))
        #expect(TorrentManager.isDone(TorrentStatus(name: "a", state: .finished, totalWanted: 5)))
        #expect(TorrentManager.isDone(TorrentStatus(name: "a", state: .seeding)))
        #expect(!TorrentManager.isDone(TorrentStatus(name: "a", state: .downloading, totalWanted: 5)))
    }

    @Test func seedingCountLimitRunsAfterRatioLimit() {
        let seeding = [("a", 0.5), ("b", 1.2), ("c", 1.8), ("d", 2.5)]
        // "d" is stopped by ratio (2.5 >= 2.0), leaving 3 torrents for maxCount=2 -> highest remaining ("c") also stops.
        #expect(TorrentManager.torrentsToPause(seeding: seeding, maxCount: 2, maxRatio: 2.0) == ["c", "d"])
    }
}
