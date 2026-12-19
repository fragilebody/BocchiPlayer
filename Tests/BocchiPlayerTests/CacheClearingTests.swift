//
//  CacheClearingTests.swift
//  BocchiPlayerTests
//
//  Settings ▸ Clear Cache: kept answers go from memory and disk alike.
//

import Foundation
import Testing
@testable import BocchiPlayer

@Suite struct CacheClearingTests {
    /// The shape `AniZipClient` keeps on disk.
    private struct Kept: Codable { var fetched: Date; var data: AniZipData }

    @Test func clearingForgetsAniZipsKeptAnswers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("anizip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = AniZipClient(folder: folder)
        let kept = Kept(fetched: Date(), data: AniZipData(episodes: ["1": AniZipEpisode(title: ["en": "One"])]))
        try JSONEncoder().encode(kept).write(to: folder.appendingPathComponent("42.json"))

        #expect(client.kept(anilistId: 42) != nil)
        client.clearCache()
        #expect(client.kept(anilistId: 42) == nil)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }
}
