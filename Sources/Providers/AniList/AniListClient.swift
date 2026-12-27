//
//  AniListClient.swift
//  BocchiPlayer
//
//  Talks to AniList's GraphQL API, within its rate limit: AniList allows 30 requests a minute (it
//  says 90, but has run degraded for a long time) and bursts of about 4 a second. A 429 pauses every
//  request until the time AniList names.
//

import Foundation
import os
import KitaCore

nonisolated enum AniListError: LocalizedError, Equatable, ServerRefusing, ServerUnavailableReporting {
    case http(status: Int, message: String?)
    case graphQL([String])
    case unauthorized
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .http(let status, let message): return message ?? "AniList answered \(status)."
        case .graphQL(let messages): return messages.first ?? "AniList refused the request."
        case .unauthorized: return "Your AniList sign-in has expired. Sign in again in Settings."
        case .decoding(let what): return "AniList's answer could not be read (\(what))."
        }
    }

    var isRefusal: Bool {
        switch self {
        case .http(let status, _): return (400..<500).contains(status) && status != 429
        case .graphQL, .unauthorized: return true
        case .decoding: return false
        }
    }

    /// Refused for what was asked, as an entry that was deleted; asking for another may well work.
    var isAboutOneEntry: Bool {
        switch self {
        case .http(let status, _): return status == 400 || status == 404
        case .graphQL, .decoding: return true
        case .unauthorized: return false
        }
    }

    var isServerUnavailable: Bool {
        if case .http(let status, _) = self { return status >= 500 }
        return false
    }
}

/// Spaces requests to AniList's limits.
actor AniListRateLimiter {
    private let capacity: Int
    private let window: Duration
    private let spacing: Duration
    private var used = 0
    private var windowStart = ContinuousClock.now
    private var lastRequest: ContinuousClock.Instant?
    private var pausedUntil: ContinuousClock.Instant?

    init(capacity: Int = 30, window: Duration = .seconds(64), spacing: Duration = .milliseconds(260)) {
        self.capacity = capacity
        self.window = window
        self.spacing = spacing
    }

    /// Waits for a slot.
    func acquire() async throws {
        while true {
            let now = ContinuousClock.now
            if let pausedUntil, pausedUntil > now {
                try await Task.sleep(until: pausedUntil, clock: .continuous)
                continue
            }
            if now - windowStart >= window {
                windowStart = now
                used = 0
            }
            if used >= capacity {
                try await Task.sleep(until: windowStart + window, clock: .continuous)
                continue
            }
            if let lastRequest, now - lastRequest < spacing {
                try await Task.sleep(until: lastRequest + spacing, clock: .continuous)
                continue
            }
            used += 1
            lastRequest = now
            return
        }
    }

    /// AniList said to stop for `duration`.
    func pause(for duration: Duration) {
        let until = ContinuousClock.now + duration
        if pausedUntil.map({ until > $0 }) ?? true { pausedUntil = until }
    }
}

nonisolated final class AniListClient: Sendable {
    static let shared = AniListClient()

    private let session: URLSession
    private let limiter: AniListRateLimiter
    private let tokenState = OSAllocatedUnfairLock<String?>(initialState: nil)

    init(session: URLSession = .shared, limiter: AniListRateLimiter = AniListRateLimiter()) {
        self.session = session
        self.limiter = limiter
    }

    /// The signed-in user's access token, nil as a guest.
    var token: String? {
        get { tokenState.withLock { $0 } }
        set { tokenState.withLock { $0 = newValue } }
    }

    private struct Body: Encodable {
        var query: String
        var variables: [String: GQLValue]
    }

    private struct Response<T: Decodable>: Decodable {
        struct Problem: Decodable { var message: String; var status: Int? }
        var data: T?
        var errors: [Problem]?
    }

    /// Sends `query` and decodes its `data`, off the caller's actor (list and page answers are large).
    @concurrent func request<T: Decodable>(_ query: String, variables: [String: GQLValue] = [:], as: T.Type = T.self) async throws -> T {
        #if DEBUG
        if SampleAccount.current != nil, query.contains("mutation") { throw AniListError.graphQL(["The sample account can't be changed."]) }
        #endif
        var request = URLRequest(url: BocchiConstants.AniList.graphQL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty, token != BocchiConstants.guestToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(Body(query: query, variables: variables))

        var attempt = 0
        while true {
            attempt += 1
            try await limiter.acquire()
            let count = Self.requestCount.withLock { $0 += 1; return $0 }
            Log.network.debug("AniList request #\(count, privacy: .public): \(Self.operation(query), privacy: .public)")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429, attempt <= 3 {
                let http = response as? HTTPURLResponse
                await limiter.pause(for: Self.retryDelay(http))
                Log.network.notice("AniList rate limit reached; waiting")
                continue
            }
            if status >= 500, attempt <= 2 {
                try await Task.sleep(for: .seconds(2))
                continue
            }
            let decoded: Response<T>
            do {
                decoded = try JSONDecoder().decode(Response<T>.self, from: data)
            } catch {
                if status == 401 { throw AniListError.unauthorized }
                if status != 200 { throw AniListError.http(status: status, message: nil) }
                throw AniListError.decoding(String(describing: error))
            }
            if status == 401 || decoded.errors?.contains(where: { $0.status == 401 || $0.message == "Invalid token" }) == true {
                throw AniListError.unauthorized
            }
            if let data = decoded.data, decoded.errors?.isEmpty ?? true || status == 200 {
                return data
            }
            if let errors = decoded.errors, !errors.isEmpty {
                if status != 200 { throw AniListError.http(status: status, message: errors.first?.message) }
                throw AniListError.graphQL(errors.map(\.message))
            }
            throw AniListError.http(status: status, message: nil)
        }
    }

    /// Requests sent since launch, for the log.
    private static let requestCount = OSAllocatedUnfairLock(initialState: 0)

    /// The operation a query runs: its first field (`Page`, `Media`, `MediaListCollection`, …).
    static func operation(_ query: String) -> String {
        guard let open = query.firstIndex(of: "{") else { return "?" }
        let rest = query[query.index(after: open)...].drop { $0.isWhitespace }
        let name = rest.prefix { $0.isLetter || $0.isNumber }
        return name.isEmpty ? "?" : String(name)
    }

    /// How long a 429 asks to wait: `Retry-After` or `X-RateLimit-Reset`, else a minute.
    static func retryDelay(_ response: HTTPURLResponse?) -> Duration {
        if let retry = response?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init), retry >= 0 {
            return .seconds(retry + 1)
        }
        if let reset = response?.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init), reset > 0 {
            return .seconds(max(reset - Date().timeIntervalSince1970, 0) + 1)
        }
        return .seconds(64)
    }

    // MARK: - Queries

    /// AniList's answer carries the user's list state already; a sample account's comes from its file.
    private func listed(_ media: ALMedia) -> ALMedia {
        #if DEBUG
        if let sample = SampleAccount.current { return sample.listed(media) }
        #endif
        return media
    }

    func viewer() async throws -> ALViewer {
        struct R: Decodable { var Viewer: ALViewer }
        return try await request(AniListQueries.viewer, as: R.self).Viewer
    }

    func media(id: Int) async throws -> ALMedia {
        struct R: Decodable { var Media: ALMedia }
        return listed(try await request(AniListQueries.media, variables: ["id": .int(id)], as: R.self).Media)
    }

    func page(_ search: ALSearch, page: Int = 1, perPage: Int = 50) async throws -> (media: [ALMedia], hasNextPage: Bool, total: Int?) {
        struct R: Decodable {
            struct Page: Decodable { var pageInfo: ALPageInfo?; var media: [ALMedia] }
            var Page: Page
        }
        var variables = search.variables
        variables["page"] = .int(page)
        variables["perPage"] = .int(perPage)
        let r = try await request(AniListQueries.page, variables: variables, as: R.self)
        return (r.Page.media.map(listed), r.Page.pageInfo?.hasNextPage ?? false, r.Page.pageInfo?.total)
    }

    func userLists(userId: Int) async throws -> [ALListGroup] {
        #if DEBUG
        if let sample = SampleAccount.current { return try await sample.lists(from: self) }
        #endif
        struct R: Decodable {
            struct Collection: Decodable { var lists: [ALListGroup]? }
            var MediaListCollection: Collection?
        }
        let r = try await request(AniListQueries.userLists, variables: ["userId": .int(userId)], as: R.self)
        return await withLastAired(r.MediaListCollection?.lists ?? [])
    }

    /// What is being watched, with the last episode that came out where nothing else says so: Next Up would lack it
    /// until the one after it has a date. Asked separately, as the schedules of whole lists would be large.
    private func withLastAired(_ lists: [ALListGroup]) async -> [ALListGroup] {
        let isWatched = { (list: ALListGroup) in list.status == .current || list.status == .repeating }
        let ids = Set(lists.filter(isWatched).flatMap(\.entries).map(\.media).filter(\.needsSchedule).map(\.id)).sorted().prefix(25)
        guard !ids.isEmpty else { return lists }
        struct Page: Decodable { var airingSchedules: [ALAiring] }
        guard let found = try? await request(AniListQueries.lastAired(Array(ids)), as: [String: Page].self) else { return lists }
        return lists.map { list in
            var list = list
            for index in list.entries.indices where list.entries[index].media.needsSchedule {
                guard let aired = found["a\(list.entries[index].media.id)"]?.airingSchedules, !aired.isEmpty else { continue }
                list.entries[index].media.airingSchedule = ALAiringConnection(nodes: aired)
            }
            return list
        }
    }

    /// Episodes airing between two moments, every page of them.
    func schedule(from: Date, to: Date) async throws -> [ALScheduleEntry] {
        struct R: Decodable {
            struct Page: Decodable { var pageInfo: ALPageInfo?; var airingSchedules: [ALScheduleEntry] }
            var Page: Page
        }
        var all: [ALScheduleEntry] = []
        var page = 1
        while page <= 20 {
            let r = try await request(AniListQueries.schedule, variables: [
                // AniList leaves out both ends: one second earlier, or an episode at `from` is in neither week.
                "page": .int(page), "from": .int(Int(from.timeIntervalSince1970) - 1), "to": .int(Int(to.timeIntervalSince1970)),
            ], as: R.self)
            all += r.Page.airingSchedules.map { entry in
                var entry = entry
                entry.media = listed(entry.media)
                return entry
            }
            guard r.Page.pageInfo?.hasNextPage == true else { break }
            page += 1
        }
        return all
    }

    func notifications() async throws -> [ALNotification] {
        #if DEBUG
        if SampleAccount.current != nil { return [] }
        #endif
        struct R: Decodable {
            struct Page: Decodable { var notifications: [ALNotification?] }
            var Page: Page
        }
        return try await request(AniListQueries.notifications, variables: ["page": .int(1)], as: R.self)
            .Page.notifications.compactMap { $0 }.filter { $0.id != 0 }
    }

    // MARK: - Mutations

    struct EntryChange: Equatable, Sendable {
        var status: ALListStatus?
        var progress: Int?
        var repeatCount: Int?
        var score: Double?
        var startedAt: ALFuzzyDate?
        var completedAt: ALFuzzyDate?

        /// Turns `from` into `to`: only what differs is sent, a value that goes away as empty (Undo).
        static func turning(_ from: ALListEntry?, into to: ALListEntry) -> EntryChange {
            func changed<T: Equatable>(_ value: KeyPath<ALListEntry, T?>, empty: T) -> T? {
                let new = to[keyPath: value] ?? empty
                return new == from?[keyPath: value] ?? empty ? nil : new
            }
            return EntryChange(status: to.status == from?.status ? nil : to.status,
                               progress: changed(\.progress, empty: 0), repeatCount: changed(\.repeat, empty: 0),
                               score: changed(\.score, empty: 0), startedAt: changed(\.startedAt, empty: ALFuzzyDate()),
                               completedAt: changed(\.completedAt, empty: ALFuzzyDate()))
        }

        var isEmpty: Bool { self == EntryChange() }

        /// Whether `entry` already has every value this would set.
        func isIn(_ entry: ALListEntry) -> Bool {
            (status == nil || status == entry.status) && (progress == nil || progress == entry.progress ?? 0)
                && (repeatCount == nil || repeatCount == entry.repeat ?? 0) && (score == nil || score == entry.score ?? 0)
                && (startedAt == nil || startedAt == entry.startedAt ?? ALFuzzyDate())
                && (completedAt == nil || completedAt == entry.completedAt ?? ALFuzzyDate())
        }
    }

    @discardableResult
    func saveEntry(mediaId: Int, _ change: EntryChange) async throws -> ALListEntry {
        struct R: Decodable { var SaveMediaListEntry: ALListEntry }
        var v: [String: GQLValue] = ["mediaId": .int(mediaId)]
        if let status = change.status { v["status"] = .string(status.rawValue) }
        if let progress = change.progress { v["progress"] = .int(progress) }
        if let repeatCount = change.repeatCount { v["repeat"] = .int(repeatCount) }
        if let score = change.score { v["score"] = .double(score) }
        if let startedAt = change.startedAt { v["startedAt"] = .date(startedAt) }
        if let completedAt = change.completedAt { v["completedAt"] = .date(completedAt) }
        return try await request(AniListQueries.saveEntry, variables: v, as: R.self).SaveMediaListEntry
    }

    func deleteEntry(entryId: Int) async throws {
        struct R: Decodable { struct D: Decodable { var deleted: Bool? }; var DeleteMediaListEntry: D? }
        _ = try await request(AniListQueries.deleteEntry, variables: ["id": .int(entryId)], as: R.self)
    }

    func toggleFavourite(mediaId: Int) async throws {
        struct R: Decodable { struct T: Decodable {}; var ToggleFavourite: T? }
        _ = try await request(AniListQueries.toggleFavourite, variables: ["id": .int(mediaId)], as: R.self)
    }

    /// For each title, the best-matching AniList entry (by title distance), or nothing.
    func compoundSearch(titles: [String]) async throws -> [String: ALMediaSummary] {
        guard !titles.isEmpty else { return [:] }
        struct Candidate: Decodable { var id: Int; var title: ALTitle; var synonyms: [String]? }
        struct PageResult: Decodable { var media: [Candidate] }
        let unique = Array(Set(titles)).prefix(20)
        var variables: [String: GQLValue] = [:]
        for (i, title) in unique.enumerated() { variables["v\(i)"] = .string(title) }
        let result = try await request(AniListQueries.compoundSearch(count: unique.count), variables: variables,
                                       as: [String: PageResult].self)
        var out: [String: ALMediaSummary] = [:]
        for (i, title) in unique.enumerated() {
            guard let candidates = result["v\(i)"]?.media, !candidates.isEmpty else { continue }
            let best = candidates.min { a, b in
                TitleDistance.best(title, among: a.title.all + (a.synonyms ?? []))
                    < TitleDistance.best(title, among: b.title.all + (b.synonyms ?? []))
            }!
            out[title] = ALMediaSummary(id: best.id, title: best.title)
        }
        return out
    }
}

/// Levenshtein distance between titles, case-insensitive.
nonisolated enum TitleDistance {
    static func best(_ title: String, among candidates: [String]) -> Int {
        candidates.map { distance(title.lowercased(), $0.lowercased()) }.min() ?? .max
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
