//
//  MyAnimeListTests.swift
//  BocchiPlayerTests
//
//  A list kept on MyAnimeList: its entries in AniList's shape and back, which anime they are, the sign-in's
//  tokens, and every kind of change, against a made-up MyAnimeList that answers as its documentation says.
//

import Foundation
import KitaCore
import Testing
import os
@testable import BocchiPlayer

private typealias Change = AniListClient.EntryChange
private let today = Date(timeIntervalSince1970: 1_800_000_000)

private func fields(_ change: Change, before: ALListEntry?) -> [String: String] {
    Dictionary(uniqueKeysWithValues: change.myAnimeListForm(before: before).map { ($0.name, $0.value) })
}

// MARK: - Shapes

@Suite struct MyAnimeListMappingTests {
    private let before = ALListEntry(id: 107, status: .current, progress: 3)

    /// The status sent is the status that comes back, for all six.
    @Test(arguments: ALListStatus.allCases) func everyStatusThereAndBack(_ status: ALListStatus) {
        let sent = fields(Change(status: status), before: before)
        let back = MALListStatus(status: sent["status"], is_rewatching: sent["is_rewatching"] == "true")
        #expect(back.entry(animeId: 107).status == status)
    }

    /// From https://myanimelist.net/apiconfig/references/api/v2, with the dates its schema has.
    @Test func theDocumentationsAnswerIsRead() throws {
        let json = #"{"status":"completed","score":8,"num_episodes_watched":3,"is_rewatching":false,"updated_at":"2018-04-25T15:59:52+00:00","priority":0,"num_times_rewatched":2,"rewatch_value":0,"tags":[],"comments":"","start_date":"2017-10-23","finish_date":"2017-11"}"#
        let entry = try JSONDecoder().decode(MALListStatus.self, from: Data(json.utf8)).entry(animeId: 17074)
        #expect(entry == ALListEntry(id: 17074, status: .completed, progress: 3, repeat: 2, score: 8, updatedAt: 1_524_671_992,
                                     startedAt: ALFuzzyDate(year: 2017, month: 10, day: 23), completedAt: ALFuzzyDate(year: 2017, month: 11)))
    }

    @Test func rewatchingIsAMarkOnTheEntry() {
        #expect(MALListStatus(status: "completed", is_rewatching: true).entry(animeId: 1).status == .repeating)
        #expect(MALListStatus(status: "watching", is_rewatching: true).entry(animeId: 1).status == .repeating)
        #expect(MALListStatus(status: "on_hold", is_rewatching: true).entry(animeId: 1).status == .paused)
        // Only what the change says is sent: an unnamed progress stays, also when the change is an Undo.
        #expect(fields(Change(status: .repeating), before: ALListEntry(id: 1, status: .completed, progress: 12))
                == ["status": "completed", "is_rewatching": "true"])
        #expect(fields(Change(status: .repeating, progress: 4), before: ALListEntry(id: 1, status: .repeating, progress: 3))["num_watched_episodes"] == "4")
        // Another status ends it.
        #expect(fields(Change(status: .completed), before: ALListEntry(id: 1, status: .repeating))["is_rewatching"] == "false")
    }

    /// Watching a finished show again begins at the first episode; anything else goes on from where it is. AniList
    /// is sent what it always was.
    @Test func pickingRewatchingStartsAFinishedShowOver() {
        func progress(_ status: ALListStatus, on service: ServerKind) -> Int? {
            let media = makeMedia(entry: ALListEntry(id: 9, status: status, progress: 5))
            return ListProgress.afterPicking(.repeating, for: media, on: service)?.progress
        }
        #expect(progress(.completed, on: .myAnimeList) == 0)
        #expect([.current, .paused, .dropped, .planning].allSatisfy { progress($0, on: .myAnimeList) == nil })
        #expect(ALListStatus.allCases.allSatisfy { progress($0, on: .anilist) == nil })
    }

    @Test func onlyWhatChangesIsSent() {
        #expect(fields(Change(progress: 4), before: before) == ["num_watched_episodes": "4"])
        #expect(fields(Change(score: 0), before: before) == ["score": "0"])
        #expect(fields(Change(repeatCount: 2, startedAt: ALFuzzyDate(year: 2026, month: 1, day: 9), completedAt: ALFuzzyDate()), before: before)
                == ["num_times_rewatched": "2", "start_date": "2026-01-09", "finish_date": ""])
        // Rated before it is on a list: it goes on the one that says least.
        #expect(fields(Change(score: 7), before: nil) == ["score": "7", "status": "plan_to_watch", "is_rewatching": "false"])
    }

    @Test(arguments: ["2026", "2026-03", "2026-03-09"]) func partialDatesStayPartial(_ text: String) {
        #expect(ALFuzzyDate(myAnimeList: text)?.myAnimeList == text)
    }

    @Test func noDateIsNone() {
        #expect(ALFuzzyDate(myAnimeList: nil) == nil && ALFuzzyDate(myAnimeList: "") == nil && ALFuzzyDate(myAnimeList: "0000-00-00") == nil)
    }

    @Test func accountsOfTheTwoServicesDiffer() {
        #expect(ALViewer(id: 5, name: "kita").account == "5")
        #expect(MALUser(id: 5, name: "kita").viewer.account == "mal5")
        // Kept from before there was another service.
        #expect(try! JSONDecoder().decode(ALViewer.self, from: Data(#"{"id":5,"name":"kita"}"#.utf8)).account == "5")
        #expect(MALUser(id: 5, name: "kita").viewer.mediaListOptions?.format == .point10)
    }

    @Test func theWarningNamesTheService() {
        let media = makeMedia(entry: ALListEntry(id: 9, status: .current, progress: 6))
        #expect(ListProgress.unwatchWarning(episode: 2, of: media, title: "Bocchi", on: .myAnimeList) == "This sets Bocchi to 1/12 on MyAnimeList.")
    }

    @Test func onlyWhatMyAnimeListKnowsCanBeSortedBy() {
        #expect(!WatchlistSort.Key.choices(on: .myAnimeList).contains(.added))
        #expect(WatchlistSort.Key.choices(on: .anilist) == WatchlistSort.Key.allCases)
        // Chosen while on AniList.
        let added = WatchlistSort(key: .added, isAscending: true), title = WatchlistSort(key: .title, isAscending: true)
        #expect(added.offered(on: .myAnimeList) == .default && added.offered(on: .anilist) == added)
        #expect(title.offered(on: .myAnimeList) == title)
    }

    // MARK: Signing in

    @Test func onlyTheSavedAccountCanHaveEnded() {
        let saved = ServerSession(kind: .myAnimeList, serverURL: BocchiConstants.MyAnimeList.site, userId: "5", userName: "kita")
        let other = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: "5", userName: "kita")
        #expect(AccountSignIn.ended(saved: saved, endedAccount: saved.accountKey) == saved)
        #expect(AccountSignIn.ended(saved: saved, endedAccount: nil) == nil)
        #expect(AccountSignIn.ended(saved: other, endedAccount: saved.accountKey) == nil)
        #expect(AccountSignIn.ended(saved: nil, endedAccount: nil) == nil)
    }

    @Test func theAnswerHasToBeToThisRequest() throws {
        let request = MyAnimeListAuth()
        let items = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(value("code_challenge") == request.verifier && value("code_challenge_method") == "plain")
        #expect((43...128).contains(request.verifier.count) && value("state") == request.state)
        #expect(value("redirect_uri") == "bocchiplayer://mal-auth")
        #expect(MyAnimeListAuth().verifier != request.verifier && MyAnimeListAuth().state != request.state)

        #expect(try request.code(from: URL(string: "bocchiplayer://mal-auth?code=abc&state=\(request.state)")!) == "abc")
        for other in ["bocchiplayer://mal-auth?code=abc&state=other", "bocchiplayer://mal-auth?code=abc",
                      "bocchiplayer://auth?code=abc&state=\(request.state)"] {
            #expect(throws: MyAnimeListAuth.Failure.self) { try request.code(from: URL(string: other)!) }
        }
    }

    @Test func tokensAreKeptAsOneSecretAndRenewedHalfway() {
        let tokens = MyAnimeListTokens(access: "a", refresh: "r", received: today, expires: today.addingTimeInterval(3600))
        #expect(MyAnimeListTokens(stored: tokens.stored) == tokens)
        #expect(MyAnimeListTokens(stored: "an AniList token") == nil)
        #expect(!tokens.wantsRenewal(at: today.addingTimeInterval(1700)) && tokens.wantsRenewal(at: today.addingTimeInterval(1900)))
    }
}

// MARK: - A made-up MyAnimeList

/// Keeps a list by MyAnimeList's ids, and takes only the tokens it gave out last.
final class FakeMyAnimeList: URLProtocol {
    struct Row: Equatable {
        var status = "watching"
        var score = 0
        var progress = 0
        var isRewatching = false
        var timesRewatched = 0
        var start = ""
        var finish = ""
        var updated = "2026-01-01T00:00:00+00:00"

        fileprivate func json(extra: Bool = true) -> String {
            var parts = [#""status":"\#(status)","score":\#(score),"num_episodes_watched":\#(progress),"is_rewatching":\#(isRewatching),"updated_at":"\#(updated)""#]
            if extra {
                parts.append(#""num_times_rewatched":\#(timesRewatched)"#)
                if !start.isEmpty { parts.append(#""start_date":"\#(start)""#) }
                if !finish.isEmpty { parts.append(#""finish_date":"\#(finish)""#) }
            }
            return "{" + parts.joined(separator: ",") + "}"
        }
    }

    struct State {
        var rows: [Int: Row] = [:]
        var access = "access-0"
        var refresh = "refresh-0"
        /// "GET users/@me/animelist", "PATCH anime/107/my_list_status status=…", in order.
        var requests: [String] = []
        /// What the token endpoint answers instead of new tokens.
        var renewalStatus: Int?
        /// What everything else answers instead.
        var status: Int?
        /// Answers to a change as the documentation has them, without dates.
        var leavesOutDates = false
        var delay = 0.0
    }

    nonisolated(unsafe) static let state = OSAllocatedUnfairLock(initialState: State())

    static func reset(_ rows: [Int: Row] = [:]) { state.withLock { $0 = State(rows: rows) } }
    static var rows: [Int: Row] { state.withLock { $0.rows } }
    static var requests: [String] { state.withLock { $0.requests } }
    static var changes: [String] { requests.filter { $0.hasPrefix("PATCH") || $0.hasPrefix("DELETE") } }
    static var renewals: Int { requests.count { $0.contains("token") } }

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeMyAnimeList.self]
        return URLSession(configuration: config)
    }

    static func client(expiresIn: TimeInterval = 28 * 24 * 3600, clock: TestClock, access: String = "access-0",
                       renewed: @escaping @Sendable (MyAnimeListTokens) -> Void = { _ in },
                       ended: @escaping @Sendable () -> Void = {}) -> MyAnimeListClient {
        MyAnimeListClient(tokens: MyAnimeListTokens(access: access, refresh: "refresh-0", received: clock.now,
                                                    expires: clock.now.addingTimeInterval(expiresIn)),
                          session: session, limiter: AniListRateLimiter(capacity: 1000, window: .seconds(1), spacing: .zero),
                          now: { clock.now }, renewed: renewed, ended: ended)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let form = request.httpBodyStream.map(Self.read) ?? request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let (status, body, delay) = Self.state.withLock { state in
            let (status, body) = Self.answer(request, form, &state)
            return (status, body, state.delay)
        }
        let respond = { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond) } else { respond() }
    }

    private static func read(_ stream: InputStream) -> String {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return String(decoding: data, as: UTF8.self)
    }

    private static func answer(_ request: URLRequest, _ body: String, _ state: inout State) -> (Int, String) {
        let url = request.url!, method = request.httpMethod ?? "GET"
        let form = Dictionary(URLComponents(string: "?" + body)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
        let query = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
        let path = url.path().replacing("/v2/", with: "").replacing("/v1/oauth2/", with: "")
        state.requests.append([method, path, body].filter { !$0.isEmpty }.joined(separator: " "))
        if path == "token" {
            if let status = state.renewalStatus { return (status, #"{"error":"invalid_request","message":"The refresh token is invalid."}"#) }
            guard form["grant_type"] == "refresh_token", form["refresh_token"] == state.refresh else {
                return (401, #"{"error":"invalid_request"}"#)
            }
            let number = state.requests.count
            (state.access, state.refresh) = ("access-\(number)", "refresh-\(number)")
            return (200, #"{"token_type":"Bearer","expires_in":2415600,"access_token":"\#(state.access)","refresh_token":"\#(state.refresh)"}"#)
        }
        if let status = state.status { return (status, "") }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(state.access)" else {
            return (401, #"{"error":"invalid_token"}"#)
        }
        if path == "users/@me" { return (200, #"{"id":5,"name":"kita","picture":"https://example.com/kita.jpg"}"#) }
        if path == "users/@me/animelist" {
            let offset = Int(query["offset"] ?? "") ?? 0, limit = min(Int(query["limit"] ?? "") ?? 100, 1000)
            let rows = state.rows.sorted { $0.key < $1.key }.dropFirst(offset)
            let data = rows.prefix(limit).map { #"{"node":{"id":\#($0.key),"title":"x"},"list_status":\#($0.value.json())}"# }
            let next = rows.count > limit ? #""next":"https://api.myanimelist.net/v2/next""# : ""
            return (200, #"{"data":[\#(data.joined(separator: ","))],"paging":{\#(next)}}"#)
        }
        let id = Int(path.split(separator: "/")[1])!
        switch method {
        case "GET":
            let status = state.rows[id].map { #","my_list_status":\#($0.json(extra: query["fields"]?.contains("start_date") == true))"# } ?? ""
            return (200, #"{"id":\#(id),"title":"x"\#(status)}"#)
        case "DELETE":
            return state.rows.removeValue(forKey: id) == nil ? (404, "") : (200, "[]")
        default:
            var row = state.rows[id] ?? Row()
            if let status = form["status"] { row.status = status }
            if let value = form["is_rewatching"] { row.isRewatching = value == "true" }
            if let value = form["score"].flatMap(Int.init) { row.score = value }
            if let value = form["num_watched_episodes"].flatMap(Int.init) { row.progress = value }
            if let value = form["num_times_rewatched"].flatMap(Int.init) { row.timesRewatched = value }
            if let value = form["start_date"] { row.start = value }
            if let value = form["finish_date"] { row.finish = value }
            state.rows[id] = row
            return (200, row.json(extra: !state.leavesOutDates))
        }
    }
}

/// AniList asked as a guest: anime `id` has MyAnimeList's id `100 + id`, but for those in `without` (no id of
/// MyAnimeList's) and above 9,000 (not there at all).
private func serveAniList(without: Set<Int> = []) {
    func json(_ id: Int) -> String {
        #"{"id":\#(id),"idMal":\#(without.contains(id) ? "null" : String(100 + id)),"title":{"romaji":"Anime \#(id)"},"status":"FINISHED","episodes":12,"isFavourite":false,"mediaListEntry":null}"#
    }
    StubAniList.reset { body in
        let request = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let query = request?["query"] as? String ?? "", sent = request?["variables"] as? [String: Any] ?? [:]
        if query.contains("idMal_in") {
            let ids = (sent["ids"] as? [Int] ?? []).map { $0 - 100 }.filter { $0 > 0 && $0 < 9000 && !without.contains($0) }
            return #"{"data":{"Page":{"media":[\#(ids.map(json).joined(separator: ","))]}}}"#
        }
        if query.contains("airingSchedules") {
            return #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"airingSchedules":[{"id":1,"episode":3,"airingAt":1800000100,"media":\#(json(7))}]}}}"#
        }
        if query.contains("Page(") {
            let ids = sent["ids"] as? [Int] ?? [7, 8]
            return #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"media":[\#(ids.map(json).joined(separator: ","))]}}}"#
        }
        return #"{"data":{"Media":\#(json(sent["id"] as? Int ?? 7))}}"#
    }
}

/// The app's parts, signed in to MyAnimeList as account 5.
@MainActor private struct Setup {
    let clock = TestClock()
    let catalog: AnimeCatalog
    let history = WatchHistory(url: nil)
    let undo = UndoManager()
    let edits: ListEdits
    let server: AnimeServer
    static let session = ServerSession(kind: .myAnimeList, serverURL: BocchiConstants.MyAnimeList.site, userId: "5", userName: "kita")

    init(_ rows: [Int: FakeMyAnimeList.Row] = [:], without: Set<Int> = [], ids: MyAnimeListIDs? = nil, folder: URL? = nil) {
        FakeMyAnimeList.reset(rows)
        serveAniList(without: without)
        let clock = clock
        catalog = ids.map { makeCatalog(clock: clock, folder: folder, myAnimeListIDs: $0) } ?? makeCatalog(clock: clock, folder: folder)
        undo.groupsByEvent = false
        let undo = undo
        edits = ListEdits(catalog: catalog, history: history, undoManager: { undo })
        server = AnimeServer(catalog: catalog, history: history, edits: edits) { _, _ in FakeMyAnimeList.client(clock: clock) }
        server.restore(session: Self.session, token: "")
    }

    func step(_ body: () async throws -> Void) async rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try await body()
    }

    func undoLast() async {
        undo.undo()
        await edits.lastRestore?.value
    }

    func mark(_ episode: Int, played: Bool, of id: Int = 7) async throws {
        let item = MediaItem(id: "al:\(id):\(episode)", title: "", kind: .episode, episodeNumber: episode)
        let hooks = edits.markingHooks
        _ = hooks.warning(item, played)
        let done = hooks.willMark(item, played)
        defer { done?() }
        try await server.setPlayed(played, itemId: item.id)
    }
}

/// Every way the user's list is changed.
nonisolated private enum Action: CaseIterable {
    case watchNext, finish, unwatch, pickPaused, pickRewatching, rate

    @MainActor func run(_ setup: Setup) async throws {
        switch self {
        case .watchNext: try await setup.mark(7, played: true)
        case .finish: try await setup.mark(12, played: true)
        case .unwatch: try await setup.mark(6, played: false)
        case .pickPaused: try await setup.edits.perform("", mediaId: 7) { ListProgress.afterPicking(.paused, for: $0, on: .myAnimeList, today: today) }
        case .pickRewatching: try await setup.edits.perform("", mediaId: 7) { ListProgress.afterPicking(.repeating, for: $0, on: .myAnimeList, today: today) }
        case .rate: try await setup.edits.perform("", mediaId: 7) { _ in Change(score: 9) }
        }
    }

    func check(_ row: FakeMyAnimeList.Row, from old: FakeMyAnimeList.Row) {
        var expected = old
        switch self {
        case .watchNext: expected.progress = 7
        case .finish:
            (expected.status, expected.progress) = ("completed", 12)
            #expect(!row.finish.isEmpty)
            expected.finish = row.finish
        case .unwatch: expected.progress = 5
        case .pickPaused: expected.status = "on_hold"
        case .pickRewatching: (expected.status, expected.isRewatching) = ("completed", true)
        case .rate: expected.score = 9
        }
        #expect(row == expected)
    }
}

/// Shares `StubAniList` with the catalog's tests, so it runs inside their serialized suite.
extension CatalogCacheTests {
    private static let watching = FakeMyAnimeList.Row(status: "watching", score: 6, progress: 6, start: "2026-01-02")

    // MARK: Lists

    @MainActor @Test func theListsAreMyAnimeListsEntriesOnAniListsAnime() async throws {
        let setup = Setup([107: Self.watching, 108: .init(status: "completed", progress: 12, isRewatching: true),
                           109: .init(status: "plan_to_watch"), 110: .init(status: "completed", score: 8, progress: 12)])
        let lists = try await setup.catalog.lists()
        #expect(lists.mapValues { $0.map(\.id) } == [.current: [7], .repeating: [8], .planning: [9], .completed: [10]])
        #expect(lists[.current]?.first?.title.romaji == "Anime 7")
        #expect(lists[.current]?.first?.mediaListEntry == ALListEntry(id: 107, status: .current, progress: 6, repeat: 0, score: 6, updatedAt: 1_767_225_600,
                                                                      startedAt: ALFuzzyDate(year: 2026, month: 1, day: 2)))
        // AniList is asked as nobody, and MyAnimeList only for the list and the account.
        #expect(StubAniList.state.withLock { $0.askedAs.allSatisfy { $0 == nil } })
        #expect(Set(FakeMyAnimeList.requests).isSubset(of: ["GET users/@me", "GET users/@me/animelist"]))
        // Home's next episodes come from it.
        #expect(try await setup.server.nextUp(limit: 5).map(\.id).sorted() == ["al:7:7"])
    }

    /// 1,200 entries are two pages there. AniList is asked about 50 anime a request: some at once, the rest later.
    @MainActor @Test func aLongListComesInBitByBit() async throws {
        var rows: [Int: FakeMyAnimeList.Row] = [:]
        for id in 101...1300 { rows[id] = .init(status: "completed", progress: 12) }
        rows[1250] = Self.watching
        FakeMyAnimeList.reset(rows)
        serveAniList()
        let clock = TestClock()
        let filled = OSAllocatedUnfairLock(initialState: 0)
        let service = MyAnimeListService(client: FakeMyAnimeList.client(clock: clock), aniList: makeCatalog(clock: clock).client, accountId: 5,
                                         ids: MyAnimeListIDs(ofAniList: { _ in nil }, aniList: { _ in [:] }), folder: nil, pause: .zero,
                                         now: { clock.now }) { groups in filled.withLock { $0 = groups.reduce(0) { $0 + $1.entries.count } } }
        let first = try await service.lists(of: 5)
        #expect(FakeMyAnimeList.requests.count == 2)
        #expect(first.reduce(0) { $0 + $1.entries.count } == 200)
        // What is being watched never waits.
        #expect(first.first { $0.status == .current }?.entries.map(\.media.id) == [1150])
        for _ in 0..<300 where filled.withLock({ $0 }) < 1200 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(filled.withLock { $0 } == 1200)
        #expect(StubAniList.count == 24)
        // Known now: asking for the lists again asks AniList nothing.
        _ = try await service.lists(of: 5)
        #expect(StubAniList.count == 24)
        // Finished shows are asked about again after two weeks.
        clock.advance(BocchiConstants.Cache.finishedCard + 1)
        _ = try await service.lists(of: 5)
        #expect(StubAniList.count > 24)
        service.close()
    }

    @MainActor @Test func anEntryAniListDoesNotHaveIsLeftOutAndNotAskedForAgain() async throws {
        let setup = Setup([107: Self.watching, 9500: .init(status: "watching", progress: 1)])
        #expect(try await setup.catalog.lists().values.flatMap { $0.map(\.id) } == [7])
        let asked = StubAniList.count
        #expect(try await setup.catalog.lists(policy: .refresh).values.flatMap { $0.map(\.id) } == [7])
        #expect(StubAniList.count == asked)
        #expect(FakeMyAnimeList.rows[9500] != nil)
    }

    /// AniList has the anime without MyAnimeList's id, and the anime id list pairs the two.
    @MainActor @Test func theIDListPairsWhatAniListDoesNot() async throws {
        let ids = MyAnimeListIDs(ofAniList: { $0 == 7 ? 107 : nil }, aniList: { $0.contains(107) ? [107: 7] : [:] })
        let setup = Setup([107: Self.watching], without: [7], ids: ids)
        #expect(try await setup.catalog.lists()[.current]?.map(\.id) == [7])
        #expect(try await setup.catalog.media(7).mediaListEntry?.progress == 6)
        try await setup.step { try await setup.mark(7, played: true) }
        #expect(FakeMyAnimeList.rows[107]?.progress == 7)
        #expect(FakeMyAnimeList.rows.count == 1)
    }

    /// Without any counterpart nothing is sent for it, the user is told, and the mark stays here.
    @MainActor @Test func anAnimeMyAnimeListDoesNotHaveIsNeverGuessed() async throws {
        let setup = Setup([107: Self.watching], without: [8])
        await #expect(throws: ListChangeRefused.notOnMyAnimeList) { try await setup.mark(1, played: true, of: 8) }
        #expect(AppState.shared.errorMessage?.contains("MyAnimeList doesn't have this anime") == true)
        AppState.shared.errorMessage = nil
        #expect(setup.history.entry("al:8:1")?.isPlayed == true)
        await #expect(throws: ListChangeRefused.notOnMyAnimeList) { try await setup.mark(1, played: false, of: 8) }
        AppState.shared.errorMessage = nil
        #expect(setup.history.entry("al:8:1")?.isPlayed != true)
        #expect(FakeMyAnimeList.changes.isEmpty && FakeMyAnimeList.rows == [107: Self.watching])
        #expect(ListChangeRefused.notOnMyAnimeList.isRefusal)

        // The id list says 107, but AniList has that as anime 7: not this one.
        let wrong = Setup([107: Self.watching], without: [8], ids: MyAnimeListIDs(ofAniList: { _ in 107 }, aniList: { _ in [:] }))
        await #expect(throws: ListChangeRefused.notOnMyAnimeList) { try await wrong.server.setPlayed(true, itemId: "al:8:1") }
        #expect(FakeMyAnimeList.changes.isEmpty)
    }

    /// The whole show at once: its episodes are marked here, as the message says, and unmarked again.
    @MainActor @Test func aWholeShowMyAnimeListDoesNotHaveIsMarkedHere() async throws {
        let setup = Setup(without: [8])
        setup.history.record("al:8:3", position: 300, duration: 1400)
        let show = MediaItem(id: "al:8", title: "", kind: .series)
        func mark(_ played: Bool) async throws {
            let done = setup.edits.markingHooks.willMark(show, played)
            defer { done?() }
            try await setup.server.setPlayed(played, itemId: show.id)
        }
        await #expect(throws: ListChangeRefused.notOnMyAnimeList) { try await mark(true) }
        #expect(AppState.shared.errorMessage?.contains("only marked on this device") == true)
        AppState.shared.errorMessage = nil
        #expect((1...12).allSatisfy { setup.history.entry("al:8:\($0)")?.isPlayed == true })
        #expect(setup.history.entries(of: 8).count == 12 && setup.history.viewings.map(\.id) == ["al:8:3"])
        await #expect(throws: ListChangeRefused.notOnMyAnimeList) { try await mark(false) }
        AppState.shared.errorMessage = nil
        #expect(setup.history.entries(of: 8).values.allSatisfy { !$0.isPlayed })
        #expect(FakeMyAnimeList.changes.isEmpty)
    }

    /// The id list can't be had: that isn't "MyAnimeList doesn't have it", for a change or for the lists.
    @MainActor @Test func notKnowingTheIDIsNotHavingNone() async throws {
        let isDown = OSAllocatedUnfairLock(initialState: true)
        @Sendable func check() throws { if isDown.withLock({ $0 }) { throw URLError(.timedOut) } }
        let ids = MyAnimeListIDs(ofAniList: { try check(); return $0 == 7 ? 107 : nil }, aniList: { _ in try check(); return [107: 7] })
        let setup = Setup([107: Self.watching], without: [7], ids: ids)
        await #expect(throws: MyAnimeListError.unreachable) { try await setup.server.setPlayed(true, itemId: "al:7:7") }
        #expect(!MyAnimeListError.unreachable.isRefusal && FakeMyAnimeList.changes.isEmpty)
        #expect(try await setup.catalog.lists().isEmpty)

        isDown.withLock { $0 = false }
        try await setup.server.setPlayed(true, itemId: "al:7:7")
        #expect(FakeMyAnimeList.rows[107]?.progress == 7)
        setup.clock.advance(BocchiConstants.Cache.lists + 1)
        #expect(try await setup.catalog.lists()[.current]?.map(\.id) == [7])
    }

    // MARK: What AniList answers

    /// AniList's answers to a guest say that nothing is on a list.
    @MainActor @Test func aniListsAnswersGetTheEntriesFromTheList() async throws {
        let setup = Setup([107: Self.watching])
        // Before the list is known.
        #expect(try await setup.catalog.search(ALSearch()).media.map(\.mediaListEntry?.progress) == [nil, nil])
        _ = try await setup.catalog.lists()
        #expect(setup.catalog.inMemory(7)?.mediaListEntry?.progress == 6)
        // The kept answer from before it, and new ones.
        #expect(try await setup.catalog.search(ALSearch()).media.map(\.mediaListEntry?.progress) == [6, nil])
        #expect(try await setup.catalog.search(ALSearch(), policy: .refresh).media.map(\.mediaListEntry?.progress) == [6, nil])
        let week = try await setup.catalog.schedule(from: setup.clock.now, to: setup.clock.now.addingTimeInterval(600))
        #expect(week.first?.media.mediaListEntry?.status == .current)
        #expect(try await setup.catalog.media(7).mediaListEntry?.progress == 6)

        // Taken off the list on the site: gone everywhere with the next list.
        FakeMyAnimeList.state.withLock { $0.rows[107] = nil }
        setup.clock.advance(BocchiConstants.Cache.lists + 1)
        _ = try await setup.catalog.lists()
        #expect(setup.catalog.inMemory(7)?.mediaListEntry == nil)
        #expect(try await setup.catalog.search(ALSearch()).media.map(\.mediaListEntry?.progress) == [nil, nil])
        #expect(try await setup.catalog.media(7).mediaListEntry == nil)
    }

    @MainActor @Test func searchingOnMyListsAsksForTheListsAnime() async throws {
        let setup = Setup([109: Self.watching, 107: .init(status: "plan_to_watch")])
        var search = ALSearch()
        search.onList = true
        let found = try await setup.catalog.search(search).media
        #expect(found.map(\.id) == [7, 9])
        #expect(setup.catalog.cachedSearch(search)?.map(\.id) == [7, 9])
        #expect(setup.catalog.hasFreshSearch(search))
        try await setup.catalog.edit(7, by: .user) { _ in .remove }
        #expect(!setup.catalog.hasFreshSearch(search))
    }

    /// Refreshed, a page has what MyAnimeList says now, not what its list said minutes ago.
    @MainActor @Test func refreshingAPageAsksForItsEntry() async throws {
        let setup = Setup([107: Self.watching])
        _ = try await setup.catalog.lists()
        FakeMyAnimeList.state.withLock { $0.rows[107]?.progress = 9 }
        _ = try await setup.catalog.media(7, policy: .refresh)
        for _ in 0..<200 where setup.catalog.inMemory(7)?.mediaListEntry?.progress != 9 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(setup.catalog.inMemory(7)?.mediaListEntry?.progress == 9)
        #expect(setup.catalog.cachedLists()?[.current]?.first?.mediaListEntry?.progress == 9)
    }

    /// The page was refreshed, and rated before MyAnimeList's slow answer about the entry came: that is from before.
    @MainActor @Test func aSlowAnswerDoesNotUndoAChange() async throws {
        let setup = Setup([107: Self.watching])
        _ = try await setup.catalog.lists()
        FakeMyAnimeList.state.withLock { $0.delay = 0.4 }
        let before = FakeMyAnimeList.requests.count
        _ = try await setup.catalog.media(7, policy: .refresh)
        for _ in 0..<200 where FakeMyAnimeList.requests.count == before { try await Task.sleep(for: .milliseconds(5)) }
        #expect(FakeMyAnimeList.requests.last == "GET anime/107")
        FakeMyAnimeList.state.withLock { $0.delay = 0 }
        setup.clock.advance(1)
        try await setup.step { try await Action.rate.run(setup) }
        try await Task.sleep(for: .milliseconds(700))
        #expect(setup.catalog.inMemory(7)?.mediaListEntry?.score == 9)
        #expect(setup.catalog.cachedLists()?[.current]?.first?.mediaListEntry?.score == 9)
        // What MyAnimeListService remembers, which goes on every answer.
        #expect(setup.catalog.withEntries([makeMedia(id: 7)]).first?.mediaListEntry?.score == 9)
    }

    /// Results shown before the list was there: asked for since signing in, or left from a guest.
    @MainActor @Test(arguments: [false, true]) func openResultsTakeUpTheList(_ fromAGuest: Bool) async throws {
        let setup = Setup([107: Self.watching])
        if fromAGuest { setup.catalog.useAniList() }
        let model = AnimeSearchModel(catalog: setup.catalog)
        await model.run(ALSearch())
        #expect(model.results.map(\.id) == [7, 8] && model.results.allSatisfy { $0.mediaListEntry == nil })
        if fromAGuest { setup.server.restore(session: Setup.session, token: "") }

        let told = OSAllocatedUnfairLock(initialState: false)
        let observer = NotificationCenter.default.addObserver(forName: .animeChanged, object: nil, queue: .main) { note in
            // As the search pages do.
            let mediaId = note.object as? Int
            told.withLock { $0 = true }
            MainActor.assumeIsolated { model.refreshEntry(mediaId: mediaId) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = try await setup.catalog.lists()
        for _ in 0..<200 where model.results.first?.mediaListEntry == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(told.withLock { $0 })
        #expect(model.results.map(\.mediaListEntry?.progress) == [6, nil])
    }

    // MARK: Changes

    /// Each kind of change does what it says to the entry and nothing else, and Undo puts back just that.
    @MainActor @Test(arguments: Action.allCases, [false, true]) private func everyChangeAndItsUndo(_ action: Action, _ answersWithoutDates: Bool) async throws {
        let setup = Setup([107: Self.watching, 108: .init(status: "plan_to_watch")])
        FakeMyAnimeList.state.withLock { $0.leavesOutDates = answersWithoutDates }
        _ = try await setup.catalog.lists()
        try await setup.step { try await action.run(setup) }
        let changed = try #require(FakeMyAnimeList.rows[107])
        action.check(changed, from: Self.watching)
        // The kept lists have it too, without asking.
        let kept = try #require(setup.catalog.cachedLists()?.values.flatMap { $0 }.first { $0.id == 7 }?.mediaListEntry)
        #expect(kept.progress == changed.progress && kept.score == Double(changed.score))
        #expect(kept.startedAt == ALFuzzyDate(year: 2026, month: 1, day: 2))

        await setup.undoLast()
        #expect(FakeMyAnimeList.rows[107] == Self.watching)
        #expect(FakeMyAnimeList.rows[108] == .init(status: "plan_to_watch"))
        #expect(AppState.shared.errorMessage == nil)
        #expect(FakeMyAnimeList.changes.count == 2)
    }

    /// Undoing a change made from a rewatch goes on from the same episode, whatever the status was meanwhile.
    @MainActor @Test(arguments: [(ALListStatus.paused, 5), (.current, 5), (.completed, 5), (.completed, 12)])
    func undoingAChangeToARewatchKeepsItsProgress(_ picked: ALListStatus, _ progress: Int) async throws {
        let rewatch = FakeMyAnimeList.Row(status: "completed", progress: progress, isRewatching: true, timesRewatched: 1, start: "2026-01-02")
        let setup = Setup([107: rewatch])
        try await setup.step {
            try await setup.edits.perform("", mediaId: 7) { ListProgress.afterPicking(picked, for: $0, on: .myAnimeList, today: today) }
        }
        #expect(FakeMyAnimeList.rows[107]?.isRewatching == false)
        await setup.undoLast()
        #expect(FakeMyAnimeList.rows[107] == rewatch)
    }

    @MainActor @Test func startingARewatchAndUndoingIt() async throws {
        let finished = FakeMyAnimeList.Row(status: "completed", score: 8, progress: 12, start: "2026-01-02", finish: "2026-02-02")
        let setup = Setup([107: finished])
        try await setup.step { try await Action.pickRewatching.run(setup) }
        #expect(FakeMyAnimeList.rows[107]?.isRewatching == true && FakeMyAnimeList.rows[107]?.progress == 0)
        await setup.undoLast()
        #expect(FakeMyAnimeList.rows[107] == finished)
    }

    @MainActor @Test func finishingARewatchCountsIt() async throws {
        let setup = Setup([107: .init(status: "completed", progress: 11, isRewatching: true, timesRewatched: 1, start: "2026-01-02", finish: "2026-02-02")])
        try await setup.server.setPlayed(true, itemId: "al:7:12")
        let row = try #require(FakeMyAnimeList.rows[107])
        #expect(row.status == "completed" && !row.isRewatching && row.timesRewatched == 2 && row.progress == 12)
    }

    @MainActor @Test func puttingOnAndTakingOffTheList() async throws {
        let setup = Setup()
        try await setup.step {
            try await setup.edits.perform("", mediaId: 7) { ListProgress.afterPicking(.planning, for: $0) }
        }
        #expect(FakeMyAnimeList.rows[107]?.status == "plan_to_watch")
        await setup.undoLast()
        #expect(FakeMyAnimeList.rows.isEmpty)

        // Taken off on the site meanwhile: no error.
        FakeMyAnimeList.state.withLock { $0.rows[107] = Self.watching }
        try await setup.catalog.edit(7, by: .user) { _ in
            FakeMyAnimeList.state.withLock { $0.rows[107] = nil }
            return .remove
        }
        #expect(setup.catalog.inMemory(7)?.mediaListEntry == nil)
    }

    /// The rules above the service hold here as well: the list is asked first, and watching takes nothing away.
    @MainActor @Test func aChangeIsWorkedOutFromTheEntryAsItIs() async throws {
        let setup = Setup([107: Self.watching])
        _ = try await setup.catalog.lists()
        FakeMyAnimeList.state.withLock { $0.rows[107]?.progress = 10 }
        try await setup.server.setPlayed(true, itemId: "al:7:7")
        #expect(FakeMyAnimeList.changes.isEmpty)
        #expect(setup.catalog.inMemory(7)?.mediaListEntry?.progress == 10)
        await #expect(throws: ListChangeRefused.takesAway) {
            try await setup.catalog.edit(7, by: .watching) { _ in .change(Change(progress: 8)) }
        }
        // MyAnimeList can't say what it has: nothing is sent, and the change may be tried again.
        FakeMyAnimeList.state.withLock { $0.status = 500 }
        do {
            try await setup.server.setPlayed(true, itemId: "al:7:12")
            Issue.record("sent without knowing the entry")
        } catch {
            #expect(error as? MyAnimeListError == .unreachable)
            #expect(!error.isConnectionFailure && (error as? any ServerRefusing)?.isRefusal == false)
        }
        #expect(FakeMyAnimeList.changes.isEmpty)
    }

    /// The page said 6 episodes when the user unmarked the sixth, and MyAnimeList says 10.
    @MainActor @Test func unmarkingIsRefusedWhenThePageWasBehindMyAnimeList() async throws {
        let setup = Setup([107: Self.watching])
        _ = try await setup.catalog.lists()
        FakeMyAnimeList.state.withLock { $0.rows[107]?.progress = 10 }
        await #expect(throws: ListChangeRefused.changedElsewhere) { try await setup.mark(6, played: false) }
        #expect(AppState.shared.errorMessage?.contains("has changed on MyAnimeList") == true)
        AppState.shared.errorMessage = nil
        #expect(FakeMyAnimeList.changes.isEmpty)
    }

    @MainActor @Test func thereAreNoFavouritesOnMyAnimeList() async throws {
        let setup = Setup()
        try await setup.catalog.setFavourite(true, mediaId: 7)
        #expect(!setup.catalog.hasFavourites && FakeMyAnimeList.changes.isEmpty && StubAniList.count == 0)
        setup.catalog.useAniList()
        #expect(setup.catalog.hasFavourites)
    }

    // MARK: Accounts

    /// Account 5 on one service is somebody else than account 5 on the other.
    @MainActor @Test func theSameNumberOnBothServicesIsNotTheSameAccount() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        let setup = Setup([107: Self.watching], folder: folder)
        _ = try await setup.catalog.lists()
        _ = try await setup.catalog.media(7)
        _ = try await setup.catalog.search(ALSearch())
        #expect(setup.catalog.viewer?.account == "mal5")

        let session = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: "5", userName: "ryo")
        #expect(session.accountKey != Setup.session.accountKey)
        let server = AnimeServer(catalog: setup.catalog, history: setup.history, edits: setup.edits)
        server.restore(session: session, token: "anilist-token")
        #expect(setup.catalog.viewer?.account == "5" && setup.catalog.viewer?.name == "ryo")
        #expect(setup.catalog.cachedLists() == nil && setup.catalog.inMemory(7) == nil && setup.catalog.cached(7) == nil)
        #expect(setup.catalog.cachedSearch(ALSearch()) == nil)
        #expect(try await setup.catalog.media(7).mediaListEntry == nil)
        // An AniList account asks AniList as itself, and MyAnimeList nothing.
        #expect(StubAniList.state.withLock { $0.askedAs.last } == "Bearer anilist-token")
        let asked = FakeMyAnimeList.requests.filter { $0 != "GET users/@me" }.count
        await #expect(throws: (any Error).self) { try await setup.server.setPlayed(true, itemId: "al:7:7") }
        #expect(FakeMyAnimeList.requests.filter { $0 != "GET users/@me" }.count == asked)

        // Back again, with what was kept of it.
        setup.server.restore(session: Setup.session, token: "")
        #expect(setup.catalog.cachedLists()?[.current]?.first?.mediaListEntry?.progress == 6)
    }

    /// A mark that waits to be sent goes to the account it was made with, and to no other.
    @MainActor @Test func aWaitingChangeIsNotSentToAnotherAccount() async throws {
        let setup = Setup([107: Self.watching])
        let store = try OfflineStore()
        let mine = CachingMediaServer(base: setup.server, store: store, gate: ReachabilityGate())
        mine.restore(session: Setup.session, token: "")
        FakeMyAnimeList.state.withLock { $0.status = 500 }
        await mine.setPlayed(true, itemId: "al:7:7")
        #expect(try await store.pending(account: Setup.session.accountKey).map(\.itemId) == ["al:7:7"])
        FakeMyAnimeList.state.withLock { $0.status = nil }

        let anilist = AnimeServer(catalog: setup.catalog, history: setup.history, edits: setup.edits)
        let other = CachingMediaServer(base: anilist, store: store, gate: ReachabilityGate())
        other.restore(session: ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site, userId: "5", userName: "ryo"), token: "t")
        await other.syncPending()
        #expect(FakeMyAnimeList.changes.isEmpty)
        #expect(try await store.pending(account: Setup.session.accountKey).count == 1)

        // Signed in again, it is.
        let again = CachingMediaServer(base: setup.server, store: store, gate: ReachabilityGate())
        again.restore(session: Setup.session, token: "")
        await again.syncPending()
        #expect(FakeMyAnimeList.rows[107]?.progress == 7)
        #expect(try await store.pending(account: Setup.session.accountKey).isEmpty)
    }

    /// MyAnimeList ends the sign-in while changes wait: they stay for the next one.
    @MainActor @Test func changesOutliveAnEndedSignIn() async throws {
        let setup = Setup([107: Self.watching])
        let store = try OfflineStore()
        let server = CachingMediaServer(base: setup.server, store: store, gate: ReachabilityGate())
        server.restore(session: Setup.session, token: "")
        FakeMyAnimeList.state.withLock { $0.access = "gone"; $0.renewalStatus = 401 }
        await server.setPlayed(true, itemId: "al:7:7")
        setup.catalog.signInEnded("mal5")
        setup.catalog.useAniList()   // a guest now
        await server.setPlayed(true, itemId: "al:8:1")
        await server.syncPending()
        #expect(try await Set(store.pending(account: Setup.session.accountKey).map(\.itemId)) == ["al:7:7", "al:8:1"])
    }

    /// A waiting episode is tried and fails again, as when the sign-in has ended, and is sent all the same once
    /// it works: trying isn't watching.
    @MainActor @Test(arguments: [false, true]) func aWaitingEpisodeOutlivesAFailedTry(_ isMarkedAlready: Bool) async throws {
        let setup = Setup([107: Self.watching])
        let store = try OfflineStore()
        let account = Setup.session.accountKey, marked = Date().addingTimeInterval(-3600)
        if isMarkedAlready { setup.history.setPlayed(true, "al:7:7", at: marked) }
        store.activate(account: account)
        try await store.savePending(PendingWatchState(itemId: "al:7:7", played: true, changedAt: marked), account: account)
        // Each a launch of its own.
        func launch() async {
            let server = CachingMediaServer(base: setup.server, store: store, gate: ReachabilityGate())
            server.restore(session: Setup.session, token: "")
            await server.syncPending()
        }
        FakeMyAnimeList.state.withLock { $0.status = 500 }
        await launch()
        #expect(FakeMyAnimeList.changes.isEmpty)
        #expect(try await store.pending(account: account).count == 1)
        FakeMyAnimeList.state.withLock { $0.status = nil }
        await launch()
        #expect(FakeMyAnimeList.rows[107]?.progress == 7)
        #expect(try await store.pending(account: account).isEmpty)
        #expect(setup.history.entry("al:7:7")?.isPlayed == true)
    }

    /// An AniList account's requests are the ones it always made.
    @MainActor @Test func anAniListAccountTalksToAniListAlone() async throws {
        FakeMyAnimeList.reset()
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        StubAniList.reset { body in
            let request = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            let query = request?["query"] as? String ?? ""
            let variables = (try? JSONSerialization.data(withJSONObject: request?["variables"] ?? [:], options: .sortedKeys)) ?? Data()
            asked.withLock { $0.append("\(AniListClient.operation(query)) \(String(decoding: variables, as: UTF8.self))") }
            let entry = #"{"id":70,"status":"CURRENT","progress":6}"#
            if query.contains("SaveMediaListEntry") { return #"{"data":{"SaveMediaListEntry":\#(entry)}}"# }
            if query.contains("DeleteMediaListEntry") { return #"{"data":{"DeleteMediaListEntry":{"deleted":true}}}"# }
            if query.contains("MediaListCollection") { return #"{"data":{"MediaListCollection":{"lists":[]}}}"# }
            if query.contains("ToggleFavourite") { return #"{"data":{"ToggleFavourite":{}}}"# }
            return #"{"data":{"Media":{"id":7,"idMal":107,"title":{"romaji":"Kessoku"},"status":"FINISHED","episodes":12,"mediaListEntry":\#(entry)}}}"#
        }
        let catalog = makeCatalog(clock: TestClock())
        catalog.viewer = ALViewer(id: 5, name: "kita")
        _ = try await catalog.lists()
        try await catalog.edit(7, by: .user) { _ in .change(Change(status: .paused, score: 8)) }
        try await catalog.edit(7, by: .user) { _ in .remove }
        try await catalog.setFavourite(true, mediaId: 7)
        #expect(asked.withLock { $0 } == [#"MediaListCollection {"userId":5}"#, #"Media {"id":7}"#,
                                          #"SaveMediaListEntry {"mediaId":7,"score":8,"status":"PAUSED"}"#, #"Media {"id":7}"#,
                                          #"DeleteMediaListEntry {"id":70}"#, #"ToggleFavourite {"id":7}"#])
        #expect(FakeMyAnimeList.requests.isEmpty)
    }

    // MARK: The sign-in's tokens

    /// The access token is over: everyone asking at once waits for one renewal, and all are answered.
    @MainActor @Test func theTokensAreRenewedOnceForEveryone() async throws {
        FakeMyAnimeList.reset([107: Self.watching])
        FakeMyAnimeList.state.withLock { $0.delay = 0.05; $0.access = "newer" }   // refused
        let kept = OSAllocatedUnfairLock(initialState: [MyAnimeListTokens]())
        let clock = TestClock()
        let client = FakeMyAnimeList.client(clock: clock) { tokens in kept.withLock { $0.append(tokens) } }
        let entries = try await withThrowingTaskGroup(of: ALListEntry?.self) { group in
            for _ in 0..<8 { group.addTask { try await client.entry(animeId: 107) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(entries.count == 8 && entries.allSatisfy { $0?.progress == 6 })
        #expect(FakeMyAnimeList.renewals == 1)
        #expect(kept.withLock { $0.map(\.access) } == [FakeMyAnimeList.state.withLock { $0.access }])
        #expect(kept.withLock { $0.first?.refresh } == FakeMyAnimeList.state.withLock { $0.refresh })
        #expect(kept.withLock { $0.first?.expires } == clock.now.addingTimeInterval(2_415_600))
    }

    @MainActor @Test func aTokenIsRenewedBeforeItIsOver() async throws {
        FakeMyAnimeList.reset([107: Self.watching])
        let clock = TestClock()
        let client = FakeMyAnimeList.client(expiresIn: 3600, clock: clock)
        _ = try await client.entry(animeId: 107)
        #expect(FakeMyAnimeList.renewals == 0)
        clock.advance(1900)
        // It can't be, for now: the one there is still works, and it isn't tried with every request.
        FakeMyAnimeList.state.withLock { $0.renewalStatus = 500 }
        _ = try await client.entry(animeId: 107)
        _ = try await client.entry(animeId: 107)
        #expect(FakeMyAnimeList.renewals == 1)
        clock.advance(700)
        FakeMyAnimeList.state.withLock { $0.renewalStatus = nil }
        _ = try await client.entry(animeId: 107)
        #expect(FakeMyAnimeList.renewals == 2)
    }

    @MainActor @Test func aRefusedRenewalEndsTheSignInAndAnOutageDoesNot() async throws {
        FakeMyAnimeList.reset([107: Self.watching])
        let ends = OSAllocatedUnfairLock(initialState: 0)
        let clock = TestClock()
        let client = FakeMyAnimeList.client(expiresIn: 3600, clock: clock, ended: { ends.withLock { $0 += 1 } })
        clock.advance(4000)
        FakeMyAnimeList.state.withLock { $0.renewalStatus = 503 }
        await #expect(throws: MyAnimeListError.unreachable) { try await client.entry(animeId: 107) }
        #expect(ends.withLock { $0 } == 0)

        FakeMyAnimeList.state.withLock { $0.renewalStatus = 401 }
        for _ in 0..<2 {
            await #expect(throws: MyAnimeListError.signInEnded) { try await client.entry(animeId: 107) }
        }
        #expect(ends.withLock { $0 } == 1)
        // What was to be sent waits for the next sign-in.
        #expect(!MyAnimeListError.signInEnded.isRefusal)
        #expect(FakeMyAnimeList.renewals == 2)
    }

    /// Signed out while a renewal was on its way: its tokens aren't kept.
    @MainActor @Test func aSignedOutClientKeepsNothing() async throws {
        FakeMyAnimeList.reset([107: Self.watching])
        FakeMyAnimeList.state.withLock { $0.delay = 0.1; $0.access = "newer" }
        let kept = OSAllocatedUnfairLock(initialState: 0), ends = OSAllocatedUnfairLock(initialState: 0)
        let client = FakeMyAnimeList.client(clock: TestClock(), renewed: { _ in kept.withLock { $0 += 1 } }, ended: { ends.withLock { $0 += 1 } })
        let asking = Task { try await client.entry(animeId: 107) }
        for _ in 0..<200 where FakeMyAnimeList.renewals == 0 { try await Task.sleep(for: .milliseconds(5)) }
        client.close()
        _ = try? await asking.value
        await #expect(throws: MyAnimeListError.signInEnded) { try await client.entry(animeId: 107) }
        #expect(kept.withLock { $0 } == 0 && ends.withLock { $0 } == 0)
    }

    @MainActor @Test func tokensStayOutOfTheLog() {
        _ = FakeMyAnimeList.client(clock: TestClock(), access: "very-secret-access")
        let line = LogScrubber.scrub("Bearer very-secret-access and refresh-0")
        #expect(!line.contains("very-secret-access") && !line.contains("refresh-0"))
    }
}
