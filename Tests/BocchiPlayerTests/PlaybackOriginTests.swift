//
//  PlaybackOriginTests.swift
//  BocchiPlayerTests
//
//  Where the stats panel says a video comes from.
//

import Foundation
import KitaCore
import Testing
import TorrentKit
@testable import BocchiPlayer

@MainActor
struct PlaybackOriginTests {
    private let file = URL(fileURLWithPath: "/tmp/a.mkv")

    private func section(_ source: PlaybackSource, _ status: TorrentStatus? = nil) -> StatsSection? {
        let rows = status.map { [TorrentManager.Row(hash: "abc", name: "A", status: $0, keep: false, savePath: file)] } ?? []
        return PlaybackOrigin.section(source, torrents: rows, providers: [("prov", "A Provider")])
    }

    @Test func aTorrentStillDownloading() throws {
        let input = CustomMediaInput(formatHint: "matroska") { EmptyIOReader() }
        let source = PlaybackSource(url: file, method: .directPlay, sourceId: "abc:3", input: input)
        let status = TorrentStatus(name: "A", state: .downloading, progress: 0.25, downloadRate: 2_000_000, peers: 9, seeds: 4,
                                   totalWanted: 100_000_000, errorMessage: "disk full")
        let section = try #require(section(source, status))
        #expect(section.title == "Torrent" && section.rows.first == StatsRow("From", "Torrent"))
        #expect(section.rows.contains(StatsRow("Connected", "9 peers, 4 of them seeds")))
        #expect(section.rows.contains { $0.title == "Download" })
        #expect(section.rows.last == StatsRow("Problem", "disk full", isWarning: true))
    }

    @Test func aFileAndAStream() {
        #expect(section(PlaybackSource(url: file, method: .directPlay, sourceId: "file|/tmp/a.mkv"))?.rows.first?.value == "File on this Mac")
        let stream = PlaybackSource(url: URL(string: "https://v.test/a.m3u8")!, method: .directPlay, sourceId: "prov:HD-1", isHLS: true)
        #expect(section(stream)?.rows == [StatsRow("From", "A Provider"), StatsRow("Server", "HD-1"), StatsRow("Kind", "HLS")])
    }
}
