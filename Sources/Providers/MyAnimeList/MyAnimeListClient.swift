//
//  MyAnimeListClient.swift
//  BocchiPlayer
//
//  Talks to MyAnimeList's API for one signed-in account: its name, and its anime list. Never for anything
//  about an anime. It renews the sign-in's tokens as they get old, once for everyone who is asking.
//

import Foundation
import os
import KitaCore

nonisolated enum MyAnimeListError: LocalizedError, Equatable, ServerRefusing {
    case http(status: Int, message: String?)
    /// It no longer takes the sign-in, and the user has to sign in again.
    case signInEnded
    case unreachable
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .http(_, let message?) where !message.isEmpty: "MyAnimeList refused: \(message)"
        case .http(let status, _): "MyAnimeList answered \(status)."
        case .signInEnded: "Your MyAnimeList sign-in has expired. Sign in again in Settings."
        case .unreachable: "MyAnimeList can't be reached right now."
        case .decoding(let what): "MyAnimeList's answer could not be read (\(what))."
        }
    }

    /// A change that meets an ended sign-in waits for the next one. A 403 means too many requests there.
    var isRefusal: Bool {
        guard case .http(let status, _) = self else { return false }
        return (400..<500).contains(status) && ![401, 403, 408, 429].contains(status)
    }
}

nonisolated final class MyAnimeListClient: Sendable {
    private struct State {
        var tokens: MyAnimeListTokens
        /// On its way, for everyone who needs it.
        var renewal: Task<MyAnimeListTokens, any Error>?
        /// Not before this, after one that failed while the access token still works.
        var nextRenewal = Date.distantPast
        var hasEnded = false
        /// Signed out: nothing is to be kept any more.
        var isClosed = false
    }

    private let session: URLSession
    private let limiter: AniListRateLimiter
    private let now: @Sendable () -> Date
    private let state: OSAllocatedUnfairLock<State>
    /// Told the new tokens, to keep them.
    private let renewed: @Sendable (MyAnimeListTokens) -> Void
    /// Told once that MyAnimeList no longer takes the sign-in.
    private let ended: @Sendable () -> Void

    /// MyAnimeList doesn't say how many requests it allows, only that too many are answered with 403.
    init(tokens: MyAnimeListTokens, session: URLSession = .uncached,
         limiter: AniListRateLimiter = AniListRateLimiter(capacity: 60, window: .seconds(60), spacing: .milliseconds(250)),
         now: @escaping @Sendable () -> Date = { Date() },
         renewed: @escaping @Sendable (MyAnimeListTokens) -> Void = { _ in }, ended: @escaping @Sendable () -> Void = {}) {
        self.session = session
        self.limiter = limiter
        self.now = now
        self.renewed = renewed
        self.ended = ended
        state = OSAllocatedUnfairLock(initialState: State(tokens: tokens))
        Self.hideFromLog(tokens)
    }

    /// Signed out: a renewal still on its way must not bring the sign-in back.
    func close() { state.withLock { $0.isClosed = true } }

    // MARK: - The list

    func viewer() async throws -> ALViewer { try await send("GET", "users/@me", as: MALUser.self).viewer }

    /// Every entry of the list, by MyAnimeList's id.
    func animeList() async throws -> [Int: ALListEntry] {
        struct Page: Decodable {
            struct Row: Decodable {
                struct Node: Decodable { var id: Int }
                var node: Node
                var list_status: MALListStatus?
            }
            struct Paging: Decodable { var next: String? }
            var data: [Lossy<Row>]
            var paging: Paging?
        }
        var entries: [Int: ALListEntry] = [:]
        var offset = 0
        while true {
            // By title: by its default order, an entry changed meanwhile could move from a page still to come
            // to one already read.
            let page = try await send("GET", "users/@me/animelist", query: [
                ("fields", "list_status{\(MALListStatus.extraFields)}"), ("sort", "anime_title"), ("nsfw", "true"),
                ("limit", String(Self.pageSize)), ("offset", String(offset)),
            ], as: Page.self)
            for row in page.data.compactMap(\.value) { entries[row.node.id] = row.list_status?.entry(animeId: row.node.id) }
            guard page.paging?.next != nil, !page.data.isEmpty else { return entries }
            offset += Self.pageSize
        }
    }

    /// The most MyAnimeList gives at once.
    static let pageSize = 1000

    /// The entry of the anime with this MyAnimeList id, nil when it isn't on the list.
    func entry(animeId: Int) async throws -> ALListEntry? {
        struct Anime: Decodable { var my_list_status: MALListStatus? }
        return try await send("GET", "anime/\(animeId)", query: [("fields", "my_list_status{\(MALListStatus.extraFields)}")], as: Anime.self)
            .my_list_status?.entry(animeId: animeId)
    }

    /// Changes only what `change` names.
    /// - Parameter before: The entry as it is, nil when the anime isn't on the list.
    func save(_ change: AniListClient.EntryChange, animeId: Int, before: ALListEntry?) async throws -> ALListEntry {
        let status = try await send("PATCH", "anime/\(animeId)/my_list_status", query: [("fields", MALListStatus.extraFields)],
                                    form: change.myAnimeListForm(before: before), as: MALListStatus.self)
        var entry = status.entry(animeId: animeId)
        // The documentation's answer to this has no dates. Where one is missing, it is what was sent, or was there.
        func date(_ sent: ALFuzzyDate?, _ had: ALFuzzyDate?) -> ALFuzzyDate? { (sent ?? had).flatMap { $0.year == nil ? nil : $0 } }
        entry.startedAt = entry.startedAt ?? date(change.startedAt, before?.startedAt)
        entry.completedAt = entry.completedAt ?? date(change.completedAt, before?.completedAt)
        if status.num_times_rewatched == nil { entry.repeat = change.repeatCount ?? before?.repeat ?? 0 }
        return entry
    }

    func delete(animeId: Int) async throws {
        do {
            try await data("DELETE", "anime/\(animeId)/my_list_status")
        } catch MyAnimeListError.http(status: 404, _) {
            // It wasn't on the list any more.
        }
    }

    // MARK: - Requests

    @concurrent private func send<T: Decodable>(_ method: String, _ path: String, query: [(String, String)] = [],
                                                form: [(name: String, value: String)]? = nil, as: T.Type) async throws -> T {
        let data = try await data(method, path, query: query, form: form)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MyAnimeListError.decoding(String(describing: error))
        }
    }

    @discardableResult
    private func data(_ method: String, _ path: String, query: [(String, String)] = [],
                      form: [(name: String, value: String)]? = nil) async throws -> Data {
        var url = BocchiConstants.MyAnimeList.api.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query.map { URLQueryItem(name: $0.0, value: $0.1) }) }
        var request = Self.request(url, method: method, form: form)
        var refused: String?
        while true {
            let token = try await accessToken(refused: refused)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, status) = try await answer(to: request)
            switch status {
            case 200..<300: return data
            case 401 where refused == nil: refused = token
            default: throw MyAnimeListError.http(status: status, message: Self.message(in: data))
            }
        }
    }

    /// Off the main thread, spaced out. Being unable to connect is an error of its own: a `URLError` would take
    /// the whole app offline, when it is AniList that pages need.
    @concurrent private func answer(to request: URLRequest) async throws -> (Data, status: Int) {
        try await limiter.acquire()
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw MyAnimeListError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 429 {
            Log.network.notice("MyAnimeList answered \(status, privacy: .public); waiting before asking again")
            await limiter.pause(for: .seconds(30))
        }
        if status >= 500 { throw MyAnimeListError.unreachable }
        return (data, status)
    }

    private static func request(_ url: URL, method: String, form: [(name: String, value: String)]?) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppConstants.App.clientName, forHTTPHeaderField: "User-Agent")
        if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.map { "\($0.name)=\(encoded($0.value))" }.joined(separator: "&").utf8)
        }
        return request
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "-._~").union(.asciiAlphanumerics)) ?? ""
    }

    /// `{"error":"bad_request","message":"invalid q"}`
    private static func message(in data: Data) -> String? {
        struct Problem: Decodable { var message: String?; var error: String? }
        guard let problem = try? JSONDecoder().decode(Problem.self, from: data) else { return nil }
        return problem.message.flatMap { $0.isEmpty ? nil : $0 } ?? problem.error
    }

    // MARK: - Tokens

    private struct TokenAnswer: Decodable {
        var access_token: String
        var refresh_token: String
        var expires_in: Double

        func tokens(at now: Date) -> MyAnimeListTokens {
            MyAnimeListTokens(access: access_token, refresh: refresh_token, received: now, expires: now.addingTimeInterval(expires_in))
        }
    }

    /// The access token to send.
    /// - Parameter refused: The one MyAnimeList has just refused, to get another than that.
    private func accessToken(refused: String?) async throws -> String {
        enum Step { case use(String), wait(Task<MyAnimeListTokens, any Error>, meanwhile: String?) }
        let now = now()
        let step: Step = try state.withLock { state in
            if state.hasEnded || state.isClosed { throw MyAnimeListError.signInEnded }
            let current = state.tokens
            // Another request has renewed it since.
            if let refused, refused != current.access { return .use(current.access) }
            let works = refused == nil && now < current.expires
            guard !works || (current.wantsRenewal(at: now) && now >= state.nextRenewal) else { return .use(current.access) }
            let renewal = state.renewal ?? Task { try await self.renew(current) }
            state.renewal = renewal
            return .wait(renewal, meanwhile: works ? current.access : nil)
        }
        switch step {
        case .use(let token): return token
        case .wait(let renewal, let meanwhile):
            do {
                return try await renewal.value.access
            } catch {
                // Too early to give up: it is asked again once the token stops working.
                if let meanwhile { return meanwhile }
                if error as? MyAnimeListError == .signInEnded { end() }
                throw error
            }
        }
    }

    private func renew(_ old: MyAnimeListTokens) async throws -> MyAnimeListTokens {
        do {
            guard !old.refresh.isEmpty else { throw MyAnimeListError.signInEnded }
            let tokens = try await token([("grant_type", "refresh_token"), ("refresh_token", old.refresh)])
            Self.hideFromLog(tokens)
            let isClosed = state.withLock { state in
                state.tokens = tokens
                state.renewal = nil
                return state.isClosed
            }
            if !isClosed { renewed(tokens) }
            return tokens
        } catch {
            state.withLock { state in
                state.renewal = nil
                state.nextRenewal = now().addingTimeInterval(Self.renewalRetry)
            }
            if case MyAnimeListError.http(status: 400...401, _) = error {
                Log.network.error("MyAnimeList refused to renew the sign-in: \(error.localizedDescription, privacy: .public)")
                throw MyAnimeListError.signInEnded
            }
            throw error
        }
    }

    private static let renewalRetry: TimeInterval = 10 * 60

    private func end() {
        let isFirst = state.withLock { state in
            defer { state.hasEnded = true }
            return !state.hasEnded && !state.isClosed
        }
        if isFirst { ended() }
    }

    private func token(_ form: [(name: String, value: String)]) async throws -> MyAnimeListTokens {
        let form = [(name: "client_id", value: BocchiConstants.MyAnimeList.clientID)] + form
        let (data, status) = try await answer(to: Self.request(BocchiConstants.MyAnimeList.token, method: "POST", form: form))
        guard status == 200 else { throw MyAnimeListError.http(status: status, message: Self.message(in: data)) }
        guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else { throw MyAnimeListError.decoding("tokens") }
        return answer.tokens(at: now())
    }

    /// The tokens for the code the sign-in page handed back.
    static func tokens(code: String, verifier: String, session: URLSession = .uncached) async throws -> MyAnimeListTokens {
        let client = MyAnimeListClient(tokens: .none, session: session)
        let tokens = try await client.token([("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier),
                                             ("redirect_uri", BocchiConstants.MyAnimeList.redirectURL.absoluteString)])
        hideFromLog(tokens)
        return tokens
    }

    private static func hideFromLog(_ tokens: MyAnimeListTokens) {
        LogScrubber.register(tokens.access)
        LogScrubber.register(tokens.refresh)
    }
}

/// One element of an array that is left out when it can't be read, rather than losing the array.
nonisolated private struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

nonisolated private extension CharacterSet {
    static let asciiAlphanumerics = CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z")).union(CharacterSet(charactersIn: "0"..."9"))
}
