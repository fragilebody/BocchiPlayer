//
//  KnownPageTests.swift
//  BocchiPlayerTests
//
//  What an anime's page shows in its first frame, and fetching it while the pointer rests on a card.
//

import Foundation
import KitaCore
import Testing
import os
@testable import BocchiPlayer

extension CatalogCacheTests {
    private static let searchAnswer = #"""
    {"data":{"Page":{"pageInfo":{"hasNextPage":false},"media":[{"id":990007,"title":{"romaji":"Kessoku"},"format":"TV",
     "status":"FINISHED","episodes":12,"description":"A band.","bannerImage":"https://a.test/banner.jpg",
     "mediaListEntry":{"id":70,"status":"CURRENT","progress":3}}]}}}
    """#

    private func server(_ catalog: AnimeCatalog) -> AnimeServer {
        AnimeServer(catalog: catalog, history: WatchHistory(url: nil))
    }

    /// From what a row on Home fetched: the title, the description and every episode, with nothing asked.
    @Test func aCardKnowsItsPage() async throws {
        StubAniList.reset { _ in Self.searchAnswer }
        let catalog = makeCatalog(clock: TestClock())
        let server = server(catalog)
        #expect(server.knownPage(id: "al:990007") == nil)
        _ = try await catalog.search(ALSearch(sort: ["TRENDING_DESC"]))

        let page = try #require(server.knownPage(id: "al:990007"))
        #expect(page.item.title == "Kessoku" && page.item.overview == "A band.")
        #expect(page.episodes.count == 12)
        #expect(page.episodes.filter(\.isPlayed).count == 3)
        // ani.zip hasn't been asked: no picture is shown that would be replaced a moment later.
        #expect(!page.isComplete)
        #expect(page.item.artwork[.backdrop] == nil && page.episodes.allSatisfy { $0.artwork.isEmpty })
        #expect(StubAniList.count == 1)
    }

    /// It is read on the main thread as the page opens: what is only on disk isn't known.
    @Test func aPageOnDiskIsNotReadForTheFirstFrame() async throws {
        StubAniList.reset { _ in Self.searchAnswer }
        let clock = TestClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await makeCatalog(clock: clock, folder: folder).search(ALSearch(sort: ["TRENDING_DESC"]))
        for _ in 0..<50 where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(server(makeCatalog(clock: clock, folder: folder)).knownPage(id: "al:990007") == nil)
        #expect(StubAniList.count == 1)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PagePreloaderTests {
    private final class Loads { var pages: [AnimeID] = [] }

    private func preloader() -> (PagePreloader, Loads) {
        let loads = Loads()
        return (PagePreloader { loads.pages.append($0) }, loads)
    }

    private func pause(_ part: Double) async throws { try await Task.sleep(for: PagePreloader.rest * part) }

    @Test func aPageIsFetchedOnceThePointerRests() async throws {
        let (preloader, loads) = preloader()
        preloader.pointer(isOver: true, .media(1))
        #expect(loads.pages.isEmpty)
        try await pause(2)
        #expect(loads.pages == [.media(1)])
    }

    /// Across a row of cards: only the one it stops on. The next card can say the pointer is there
    /// before the last one says it left.
    @Test func movingAcrossCardsFetchesOnlyTheLast() async throws {
        let (preloader, loads) = preloader()
        for id in 1...4 {
            preloader.pointer(isOver: true, .media(id))
            if id > 1 { preloader.pointer(isOver: false, .media(id - 1)) }
            try await pause(0.1)
        }
        try await pause(2)
        #expect(loads.pages == [.media(4)])
    }

    @Test func leavingEarlyFetchesNothing() async throws {
        let (preloader, loads) = preloader()
        preloader.pointer(isOver: true, .media(1))
        try await pause(0.25)
        preloader.pointer(isOver: false, .media(1))
        try await pause(2)
        #expect(loads.pages.isEmpty)
    }
}
