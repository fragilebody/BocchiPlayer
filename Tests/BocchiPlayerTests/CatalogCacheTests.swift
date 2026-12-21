//
//  CatalogCacheTests.swift
//  BocchiPlayerTests
//
//  AnimeCatalog's caching: kept answers are used while young, shared while being fetched, used
//  when AniList fails, and patched by the user's own changes.
//

import Foundation
import Testing
import os
@testable import BocchiPlayer

/// Answers AniList requests from the test, counting them.
final class StubAniList: URLProtocol {
    struct State {
        var count = 0
        var status = 200
        var delay: Double = 0
        var body: (String) -> String = { _ in "{}" }
    }
    nonisolated(unsafe) static let state = OSAllocatedUnfairLock(initialState: State())

    static var count: Int { state.withLock { $0.count } }

    static func reset(_ body: @escaping (String) -> String) {
        state.withLock { $0 = State(body: body) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let query = request.httpBodyStream.map(Self.read) ?? request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let (status, body, delay) = Self.state.withLock { s -> (Int, String, Double) in
            s.count += 1
            return (s.status, s.body(query), s.delay)
        }
        let respond = {
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond) } else { respond() }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> String {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A clock the test moves.
final class TestClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

private let pageAnswer = #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"media":[{"id":1,"title":{"romaji":"Bocchi"}}]}}}"#
private func listsAnswer(_ status: String) -> String {
    #"{"data":{"MediaListCollection":{"lists":[{"status":"\#(status)","entries":[{"media":{"id":7,"title":{"romaji":"Kessoku"},"mediaListEntry":{"id":70,"status":"\#(status)","progress":1}}}]}]}}}"#
}

private func makeCatalog(clock: TestClock, folder: URL? = nil) -> AnimeCatalog {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubAniList.self]
    let client = AniListClient(session: URLSession(configuration: config),
                               limiter: AniListRateLimiter(capacity: 1000, window: .seconds(1), spacing: .zero))
    let folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
    return AnimeCatalog(client: client, aniZip: AniZipClient(session: URLSession(configuration: config), folder: nil),
                        folder: folder, now: { clock.now })
}

@Suite(.serialized) struct CatalogCacheTests {
    @Test func aSearchIsAskedOnceWhileItIsYoung() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        let search = ALSearch(sort: ["TRENDING_DESC"])
        _ = try await catalog.search(search)
        clock.advance(BocchiConstants.Cache.browse - 60)
        let again = try await catalog.search(search)
        #expect(again.media.first?.id == 1)
        #expect(StubAniList.count == 1)

        clock.advance(120)
        _ = try await catalog.search(search)
        #expect(StubAniList.count == 2)
    }

    @Test func refreshAlwaysAsks() async throws {
        StubAniList.reset { _ in pageAnswer }
        let catalog = makeCatalog(clock: TestClock())
        let search = ALSearch(sort: ["POPULARITY_DESC"])
        _ = try await catalog.search(search)
        _ = try await catalog.search(search, policy: .refresh)
        #expect(StubAniList.count == 2)
    }

    @Test func callersAtOnceShareOneRequest() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        StubAniList.state.withLock { $0.delay = 0.3 }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        async let a = catalog.lists()
        async let b = catalog.lists()
        let (first, second) = try await (a, b)
        #expect(first[.current]?.first?.id == 7)
        #expect(second[.current]?.first?.id == 7)
        #expect(StubAniList.count == 1)
    }

    @Test func aFailureFallsBackToTheKeptAnswer() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let catalog = makeCatalog(clock: clock)
        let search = ALSearch(sort: ["SCORE_DESC"])
        _ = try await catalog.search(search)
        clock.advance(BocchiConstants.Cache.browse * 2)
        StubAniList.state.withLock { $0.status = 400; $0.body = { _ in "" } }
        let kept = try await catalog.search(search)
        #expect(kept.media.first?.id == 1)
        #expect(StubAniList.count == 2)
    }

    @Test func keptAnswersSurviveARelaunch() async throws {
        StubAniList.reset { _ in pageAnswer }
        let clock = TestClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        let search = ALSearch(sort: ["FAVOURITES_DESC"])
        _ = try await makeCatalog(clock: clock, folder: folder).search(search)
        // Disk writes are queued; wait for the file.
        for _ in 0..<50 where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        let relaunched = makeCatalog(clock: clock, folder: folder)
        _ = try await relaunched.search(search)
        #expect(StubAniList.count == 1)
    }

    @Test func aFileFromBeforeDatesReadsAsOld() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = #"{"PLANNING":[{"id":3,"title":{"romaji":"Old"}}]}"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("lists-5.json"))
        let catalog = makeCatalog(clock: TestClock(), folder: folder)
        catalog.viewer = ALViewer(id: 5, name: "kita")
        #expect(catalog.cachedLists()?[.planning]?.first?.id == 3)
        let lists = try await catalog.lists()
        #expect(lists[.current]?.first?.id == 7)
        #expect(StubAniList.count == 1)
    }

    @Test func aSavedChangeMovesTheEntryBetweenKeptLists() async throws {
        StubAniList.reset { query in
            query.contains("SaveMediaListEntry")
                ? #"{"data":{"SaveMediaListEntry":{"id":70,"status":"COMPLETED","progress":12}}}"#
                : listsAnswer("CURRENT")
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.lists()
        try await catalog.save(AniListClient.EntryChange(status: .completed, progress: 12), mediaId: 7)
        let kept = try #require(catalog.cachedLists())
        #expect(kept[.current]?.isEmpty == true)
        #expect(kept[.completed]?.first?.mediaListEntry?.progress == 12)
        // Still young: no second lists request.
        _ = try await catalog.lists()
        #expect(StubAniList.count == 2)
    }

    @Test func aPageIsAskedAgainOnceItsEpisodeHasAired() async throws {
        let clock = TestClock()
        let airs = Int(clock.now.timeIntervalSince1970) + 600
        StubAniList.reset { _ in #"{"data":{"Media":{"id":9,"title":{"romaji":"Airing"},"nextAiringEpisode":{"episode":4,"airingAt":\#(airs)}}}}"# }
        let catalog = makeCatalog(clock: clock)
        _ = try await catalog.media(9)
        _ = try await catalog.media(9)
        #expect(StubAniList.count == 1)
        clock.advance(700)
        _ = try await catalog.media(9)
        #expect(StubAniList.count == 2)
    }

    // MARK: - The sidebar's lists (here for the shared AniList stub)

    @Test @MainActor func watchlistCountsFollowAStatusChange() async throws {
        StubAniList.reset { query in
            query.contains("SaveMediaListEntry")
                ? #"{"data":{"SaveMediaListEntry":{"id":70,"status":"COMPLETED","progress":12}}}"#
                : listsAnswer("CURRENT")
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        #expect(model.counts.isEmpty)

        await model.load(refreshToken: 0)
        #expect(model.counts[.current] == 1)
        #expect(!model.isLoading)

        try await catalog.save(AniListClient.EntryChange(status: .completed, progress: 12), mediaId: 7)
        model.applyKept()
        #expect(model.counts[.current] == 0)
        #expect(model.counts[.completed] == 1)
        #expect(model.lists[.completed]?.first?.id == 7)
    }

    @Test @MainActor func watchlistAsksAgainOnlyWhenRefreshed() async throws {
        StubAniList.reset { _ in listsAnswer("PLANNING") }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        await model.load(refreshToken: 0)
        await model.load(refreshToken: 0)
        #expect(StubAniList.count == 1)
        await model.load(refreshToken: 1)
        #expect(StubAniList.count == 2)
    }

    @Test @MainActor func watchlistIsEmptiedOnSigningOut() async throws {
        StubAniList.reset { _ in listsAnswer("CURRENT") }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        let model = WatchlistModel(catalog: catalog)
        await model.load(refreshToken: 0)
        #expect(model.counts[.current] == 1)

        catalog.viewer = nil
        await model.load(refreshToken: 0)
        #expect(model.lists.isEmpty)
        #expect(model.counts.isEmpty)
    }
}
