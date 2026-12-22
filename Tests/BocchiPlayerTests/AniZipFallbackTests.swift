//
//  AniZipFallbackTests.swift
//  BocchiPlayerTests
//
//  A new show's AniList entry at ani.zip can be a stub without AniDB's id; the AniDB entry, found
//  through the anime-lists, has the episodes torrent sources search by.
//

import Foundation
import os
import Testing
@testable import BocchiPlayer

/// ani.zip as it answered for Dragon Ball Super: Beerus (AniList 206814, AniDB 19859) in November 2026.
final class StubAniZip: URLProtocol {
    nonisolated(unsafe) static let asked = OSAllocatedUnfairLock(initialState: [String]())
    /// Seconds before it answers.
    nonisolated(unsafe) static let delay = OSAllocatedUnfairLock(initialState: 0.0)

    static func body(for query: String) -> String {
        if query.contains("_id=20020") { return "<html>Service temporarily unavailable</html>" }
        if query.hasPrefix("anidb_id=19859") {
            return #"{"episodes":{"7":{"episodeNumber":7,"anidbEid":317722}},"mappings":{"anidb_id":19859,"type":"TV"}}"#
        }
        return #"{"mappings":{"type":"TV","mal_id":63367}}"#
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let query = request.url?.query ?? ""
        Self.asked.withLock { $0.append(query) }
        let status = query.contains("_id=40404") ? 404 : query.contains("_id=50300") ? 503 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        let respond = {
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(Self.body(for: query).utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        let delay = Self.delay.withLock { $0 }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond) } else { respond() }
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct AniZipFallbackTests {
    func client(aniDB: Int?, now: @escaping @Sendable () -> Date = { Date() },
                changed: @escaping @Sendable (Int) -> Void = { _ in }) -> AniZipClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAniZip.self]
        StubAniZip.asked.withLock { $0.removeAll() }
        return AniZipClient(session: URLSession(configuration: config), folder: nil, aniDBID: { _ in aniDB }, now: now, changed: changed)
    }

    /// An episode that came out after the kept answer (here 8, which ani.zip doesn't have yet) asks
    /// ani.zip again, but no more often than `missingEpisodeRetry`; asking for no episode doesn't.
    @Test func aKeptAnswerMissingTheNeededEpisodeIsAskedAgainSoon() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        let zip = client(aniDB: 19859, now: { clock.withLock { $0 } })
        _ = await zip.data(anilistId: 206814, malId: 63367)
        let asked = { StubAniZip.asked.withLock { $0.count } }
        let first = asked()

        clock.withLock { $0 += 5 * 60 }
        _ = await zip.data(anilistId: 206814, malId: 63367, needing: 8)
        #expect(asked() == first)

        clock.withLock { $0 += 20 * 60 }
        _ = await zip.data(anilistId: 206814, malId: 63367)
        #expect(asked() == first)
        _ = await zip.data(anilistId: 206814, malId: 63367, needing: 8)
        #expect(asked() > first)
    }

    /// What a file is matched to is kept, so an outage mustn't look like "has nothing".
    @Test func anOutageIsToldFromHavingNone() async throws {
        let zip = client(aniDB: nil)
        #expect(try await zip.answer(anilistId: 40404, malId: 40404) == nil)
        await #expect(throws: AniZipClient.Unavailable.self) { try await zip.answer(anilistId: 50300, malId: 40404) }
        #expect(await zip.data(anilistId: 50300, malId: nil) == nil)
        #expect(await zip.data(anilistId: 206814, malId: 63367, waitingAtMost: .seconds(5)) != nil)
    }

    @Test func aTimeLimitEndsTheWait() async {
        let clock = ContinuousClock()
        let start = clock.now
        let late = await withTimeLimit(.milliseconds(100)) {
            // Not one that ends early when it is cancelled.
            await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 3) { done.resume(returning: 1) } }
        }
        #expect(late == nil && clock.now - start < .seconds(2))
        #expect(await withTimeLimit(.seconds(5)) { 2 } == 2)
    }

    @Test func freshnessGoesByTheNeededEpisode() {
        let now = Date()
        let data = AniZipData(episodes: ["7": AniZipEpisode(title: ["en": "Seven"])], mappings: AniZipMappings(anidb_id: 1))
        let hour = now.addingTimeInterval(-3600)
        #expect(AniZipClient.isFresh(data, fetched: hour, now: now, needing: nil))
        #expect(AniZipClient.isFresh(data, fetched: hour, now: now, needing: 7))
        #expect(!AniZipClient.isFresh(data, fetched: hour, now: now, needing: 8))
        #expect(AniZipClient.isFresh(data, fetched: now.addingTimeInterval(-60), now: now, needing: 8))
        #expect(!AniZipClient.isFresh(data, fetched: now.addingTimeInterval(-2 * 24 * 3600), now: now, needing: 7))
    }

    @Test func aStubAniListEntryFallsBackToTheAniDBEntry() async throws {
        let data = try #require(await client(aniDB: 19859).data(anilistId: 206814, malId: 63367))
        #expect(data.mappings?.anidb_id == 19859)
        #expect(data.mappings?.anilist_id == 206814)
        #expect(data.mappings?.mal_id == 63367)
        #expect(data.episode(7)?.anidbEid == 317722)
        #expect(StubAniZip.asked.withLock { $0 } == ["anilist_id=206814", "anidb_id=19859"])
    }

    @Test func withoutAnAniDBIDTheStubIsKeptOnlyBriefly() async throws {
        let data = try #require(await client(aniDB: nil).data(anilistId: 206814, malId: 63367))
        #expect(data.mappings?.anidb_id == nil)
        #expect(AniZipClient.maxAge(data) == BocchiConstants.Cache.aniZipUnlinked)
    }
}
