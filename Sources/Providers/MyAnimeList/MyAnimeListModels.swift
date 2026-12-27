//
//  MyAnimeListModels.swift
//  BocchiPlayer
//
//  MyAnimeList's list entries and account in AniList's shape, which the rest of the app works with, and
//  a change back in MyAnimeList's. Its field names are from https://myanimelist.net/apiconfig/references/api/v2
//

import Foundation
import KitaCore

nonisolated struct MALListStatus: Decodable, Sendable {
    /// watching, completed, on_hold, dropped, plan_to_watch
    var status: String?
    /// 0 (none) to 10
    var score: Int?
    var num_episodes_watched: Int?
    var is_rewatching: Bool?
    var num_times_rewatched: Int?
    /// "2017-10-23", "2017-10" or "2017"
    var start_date: String?
    var finish_date: String?
    var updated_at: String?

    /// What isn't in MyAnimeList's answer unless asked for by name.
    static let extraFields = "num_times_rewatched,start_date,finish_date"

    /// The entry of the anime with this MyAnimeList id. MyAnimeList's entries have no id of their own.
    func entry(animeId: Int) -> ALListEntry {
        ALListEntry(id: animeId, status: listStatus, progress: num_episodes_watched ?? 0, repeat: num_times_rewatched ?? 0,
                    score: Double(score ?? 0), updatedAt: updated_at.flatMap(Self.time), startedAt: ALFuzzyDate(myAnimeList: start_date),
                    completedAt: ALFuzzyDate(myAnimeList: finish_date))
    }

    /// Rewatching is a mark on a completed entry there. One that says "watching" with it is the same.
    private var listStatus: ALListStatus? {
        switch status {
        case "watching": is_rewatching == true ? .repeating : .current
        case "completed": is_rewatching == true ? .repeating : .completed
        case "on_hold": .paused
        case "dropped": .dropped
        case "plan_to_watch": .planning
        default: nil
        }
    }

    private static func time(_ text: String) -> Int? {
        (try? Date(text, strategy: .iso8601)).map { Int($0.timeIntervalSince1970) }
    }
}

nonisolated extension ALFuzzyDate {
    init?(myAnimeList text: String?) {
        let parts = (text ?? "").split(separator: "-").map { Int($0) }
        guard let year = parts.first ?? nil, year > 0 else { return nil }
        self.init(year: year, month: parts.count > 1 ? parts[1] : nil, day: parts.count > 2 ? parts[2] : nil)
    }

    /// Empty for no date, which takes it away there.
    var myAnimeList: String {
        guard let year else { return "" }
        guard let month else { return String(format: "%04d", year) }
        guard let day else { return String(format: "%04d-%02d", year, month) }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

nonisolated extension AniListClient.EntryChange {
    /// The change as MyAnimeList's form fields, for an entry that is `before` now (nil: not on the list).
    ///
    /// `start_date` and `finish_date` aren't in the documentation of this request, only in its answer. Taiga
    /// and Mihon send them, empty for none.
    func myAnimeListForm(before: ALListEntry?) -> [(name: String, value: String)] {
        var form: [(name: String, value: String)] = []
        // One rated before it was put on a list needs a status, and planning says least.
        if let status = status ?? (before == nil ? .planning : nil) {
            let name = switch status {
            case .current: "watching"
            case .planning: "plan_to_watch"
            case .completed, .repeating: "completed"
            case .dropped: "dropped"
            case .paused: "on_hold"
            }
            form += [("status", name), ("is_rewatching", String(status == .repeating))]
        }
        // Watching again begins at the first episode. AniList does that by itself.
        if let progress = progress ?? (status == .repeating && before?.status != .repeating ? 0 : nil) {
            form.append(("num_watched_episodes", String(progress)))
        }
        if let repeatCount { form.append(("num_times_rewatched", String(repeatCount))) }
        if let score { form.append(("score", String(Int(ALScoreFormat.point10.normalized(score))))) }
        if let startedAt { form.append(("start_date", startedAt.myAnimeList)) }
        if let completedAt { form.append(("finish_date", completedAt.myAnimeList)) }
        return form
    }
}

nonisolated struct MALUser: Decodable, Sendable {
    var id: Int
    var name: String
    var picture: String?

    var viewer: ALViewer {
        ALViewer(id: id, name: name, avatar: .init(large: picture, medium: picture),
                 mediaListOptions: .init(scoreFormat: ALScoreFormat.point10.rawValue), service: .myAnimeList)
    }
}

/// What MyAnimeList signs an account in with. Both are secret, and a new pair comes with every renewal.
nonisolated struct MyAnimeListTokens: Codable, Equatable, Sendable {
    var access: String
    var refresh: String
    var received: Date
    var expires: Date

    /// An account whose tokens are gone: asking anything ends the sign-in.
    static let none = MyAnimeListTokens(access: "", refresh: "", received: .distantPast, expires: .distantPast)

    /// Renewed halfway: the refresh token lasts a month, and the access token may last nearly as long, so
    /// waiting for its end could be too late.
    func wantsRenewal(at now: Date) -> Bool { now >= received.addingTimeInterval(expires.timeIntervalSince(received) / 2) }

    /// As the one secret `SettingsStore` keeps in the Keychain: the two can't come apart.
    var stored: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    init(access: String, refresh: String, received: Date, expires: Date) {
        self.access = access
        self.refresh = refresh
        self.received = received
        self.expires = expires
    }

    init?(stored: String) {
        guard let tokens = try? JSONDecoder().decode(Self.self, from: Data(stored.utf8)) else { return nil }
        self = tokens
    }
}
