//
//  ReleaseWatcher.swift
//  BocchiPlayer
//
//  New episodes, as Shiru finds them: every 5 minutes it reads AniList's airing notifications (when
//  signed in there), AniSchedule's sub (and, if asked, dub) release feeds, and the RSS feeds in Settings.
//  Episodes of anime being watched (or planned, if asked) become a macOS notification with a Play
//  button, and a row in the Schedule page's "New Episodes". The first check of each source only
//  records where it is, so nothing old is announced.
//

import Foundation
import Combine
import os
import KitaCore
import Anitomy

@MainActor
final class ReleaseWatcher: ObservableObject {
    static let shared = ReleaseWatcher()

    /// One announced episode or RSS item.
    struct Release: Codable, Hashable, Identifiable {
        var id: String
        var title: String
        var detail: String
        var date: Date
        var mediaId: Int?
        var episode: Int?
        var magnet: String?
        var coverURL: String?

        var episodeId: String? {
            guard let mediaId, let episode else { return nil }
            return AnimeID.episode(mediaId, episode).string
        }
    }

    /// Where each source was last time, kept across launches.
    private struct Marks: Codable {
        var aniListNotification: Int?
        var manifest: [String: [String: String]] = [:]
        var releasedUpTo: [String: Date] = [:]
        var rssSeen: [String: [String]] = [:]
        var announced: [String] = []
        var recent: [Release] = []
        var unread = 0
    }

    @Published private(set) var recent: [Release] = []
    @Published private(set) var unread = 0
    @Published private(set) var lastChecked: Date?

    private var marks: Marks
    private var loop: Task<Void, Never>?
    private let defaults: UserDefaults
    private static let marksKey = "releaseWatcherMarks"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        marks = defaults.data(forKey: Self.marksKey).flatMap { try? JSONDecoder().decode(Marks.self, from: $0) } ?? Marks()
        recent = marks.recent
        unread = marks.unread
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.check()
                // Just after the next 5-minute mark, as Shiru does: GitHub's raw cache turns over every 5 minutes.
                let now = Date().timeIntervalSince1970
                let next = (floor(now / 300) + 1) * 300 + Double.random(in: 27...60)
                try? await Task.sleep(for: .seconds(next - now))
            }
        }
    }

    func markRead() {
        guard unread != 0 else { return }
        unread = 0
        marks.unread = 0
        save()
    }

    /// An episode was watched: its notification goes from Notification Center.
    func watched(_ episodeId: String) {
        AppNotifications.shared.remove(id: "ep-\(episodeId)")
    }

    // MARK: - Checking

    func check() async {
        let settings = BocchiSettings.shared
        if settings.notifyNewEpisodes {
            await checkAniList()
            await checkFeeds(dubs: settings.notifyDubs)
        }
        await checkRSS(settings.rssFeeds)
        lastChecked = Date()
        save()
    }

    /// AniList's own airing notifications, for the anime the account follows.
    private func checkAniList() async {
        let catalog = AnimeCatalog.shared
        guard catalog.isSignedIn, catalog.service.kind == .anilist else { return }
        do {
            let notifications = try await catalog.client.notifications().filter { $0.type == "AIRING" }
            let newest = notifications.map(\.id).max()
            defer { if let newest { marks.aniListNotification = max(newest, marks.aniListNotification ?? 0) } }
            guard let last = marks.aniListNotification else { return }
            for note in notifications.filter({ $0.id > last }).sorted(by: { $0.id < $1.id }) {
                guard let media = note.media, let episode = note.episode else { continue }
                let title = media.title?.display(BocchiSettings.shared.titleLanguage) ?? "Episode \(episode)"
                announce(mediaId: media.id, episode: episode, title: title, kind: .sub,
                         date: note.createdAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date(),
                         cover: media.coverImage?.best, isMovie: media.format == "MOVIE")
            }
        } catch {
            Log.network.error("AniList notifications: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// AniSchedule's release feeds, fetched only when its manifest says they changed.
    private func checkFeeds(dubs: Bool) async {
        let schedule = AniSchedule.shared
        do {
            let manifest = try await schedule.manifest()
            for kind in AniScheduleKind.allCases where kind == .sub || dubs {
                let stamp = manifest[kind.manifestKey]?["episodes"]
                guard stamp == nil || stamp != marks.manifest[kind.manifestKey]?["episodes"] else { continue }
                let releases = try await schedule.releases(kind)
                marks.manifest[kind.manifestKey] = manifest[kind.manifestKey]
                await announce(releases, kind: kind)
            }
        } catch {
            Log.network.error("AniSchedule: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func announce(_ releases: [AniScheduleRelease], kind: AniScheduleKind) async {
        let dated = await Self.dated(releases)
        let newest = dated.map(\.1).max()
        defer { if let newest { marks.releasedUpTo[kind.rawValue] = max(newest, marks.releasedUpTo[kind.rawValue] ?? .distantPast) } }
        guard let last = marks.releasedUpTo[kind.rawValue] else { return }

        let followed = await followedMedia()
        let fresh = dated.filter { $0.1 > last && followed[$0.0.id] != nil && $0.0.format != "MUSIC" }
        for (release, date) in fresh.sorted(by: { $0.1 < $1.1 }) {
            guard let media = followed[release.id] else { continue }
            announce(mediaId: media.id, episode: release.episode.aired, title: media.title.display(BocchiSettings.shared.titleLanguage),
                     kind: kind, date: date, cover: media.coverImage?.best, isMovie: media.isMovie)
        }
    }

    /// Each release with its date, parsed off the main thread: a feed has about 12,000 entries.
    @concurrent private static func dated(_ releases: [AniScheduleRelease]) async -> [(AniScheduleRelease, Date)] {
        // A date more than 10 minutes ahead is a bad entry.
        let latest = Date().addingTimeInterval(600)
        return releases.compactMap { r in r.releasedAt.map { (r, $0) } }.filter { $0.1 <= latest }
    }

    /// The RSS feeds in Settings: every new item. An item whose title names a followed anime plays as
    /// that episode's torrent.
    private func checkRSS(_ feeds: [String]) async {
        let followed = await followedMedia()
        for feed in feeds {
            guard let url = URL(string: feed.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else { continue }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let items = RSSFeed.parse(data)
                let seen = marks.rssSeen[feed]
                marks.rssSeen[feed] = Array((items.map(\.guid) + (seen ?? [])).prefix(500))
                guard let seen else { continue }
                let seenSet = Set(seen)
                for item in items.filter({ !seenSet.contains($0.guid) }).prefix(20).reversed() {
                    announce(item, feed: url, followed: followed)
                }
            } catch {
                Log.network.error("RSS \(url.host() ?? "-", privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The one episode a release is. A batch ("01-12") or a special ("5.5") is none: having seen
    /// episode 1 or 5 says nothing about it.
    static func episode(in parsed: AnitomyResult) -> Int? {
        parsed.episodeRange == nil ? parsed.episode.flatMap { Int(exactly: $0) } : nil
    }

    private func announce(_ item: RSSItem, feed: URL, followed: [Int: ALMedia]) {
        let parsed = Anitomy.parse(item.title)
        let episode = Self.episode(in: parsed)
        let media = parsed.title.flatMap { Self.match($0, in: Array(followed.values)) }
        let title = media?.title.display(BocchiSettings.shared.titleLanguage) ?? parsed.title ?? item.title
        let named = parsed.episodeRange.map { "Episodes \($0.lowerBound)–\($0.upperBound)" } ?? parsed.episode.map { "Episode \($0.formatted())" }
        let detail = [named, parsed.releaseGroup, parsed.videoResolution].compactMap { $0 }.joined(separator: " · ")
        post(Release(id: "rss-\(AnimeCatalog.hash(item.guid))", title: title,
                     detail: detail.isEmpty ? item.title : "\(detail) · \(feed.host() ?? "RSS")",
                     date: item.published ?? Date(), mediaId: media?.id, episode: episode, magnet: item.magnet,
                     coverURL: media?.coverImage?.best))
    }

    private func announce(mediaId: Int, episode: Int, title: String, kind: AniScheduleKind, date: Date, cover: String?, isMovie: Bool) {
        let key = "\(mediaId):\(episode):\(kind.rawValue)"
        guard !marks.announced.contains(key) else { return }
        marks.announced = Array(([key] + marks.announced).prefix(1000))
        let what = isMovie ? "The movie" : "Episode \(episode)"
        let detail = kind == .dub ? "\(what) is out dubbed" : "\(what) is out"
        // Sub and AniList announce the same episode: one id, so the second replaces the first.
        let id = kind == .dub ? "ep-\(AnimeID.episode(mediaId, episode).string)-dub" : "ep-\(AnimeID.episode(mediaId, episode).string)"
        post(Release(id: id, title: title, detail: detail, date: date, mediaId: mediaId, episode: episode, coverURL: cover))
    }

    private func post(_ release: Release) {
        recent.removeAll { $0.id == release.id }
        recent.insert(release, at: 0)
        recent = Array(recent.prefix(50))
        unread += 1
        marks.recent = recent
        marks.unread = unread
        AppNotifications.shared.post(release)
    }

    // MARK: - What is followed

    /// Anime on the lists to notify for, by id: the account's lists when signed in, else what was
    /// watched on this Mac. The lists are fetched again at most every 30 minutes.
    private func followedMedia() async -> [Int: ALMedia] {
        let catalog = AnimeCatalog.shared
        var statuses: Set<ALListStatus> = [.current, .repeating]
        if BocchiSettings.shared.notifyPlanning { statuses.insert(.planning) }
        if catalog.isSignedIn {
            // The catalog's lists: kept for a few minutes, and shared with Home.
            let lists = (try? await catalog.lists()) ?? catalog.cachedLists() ?? [:]
            let media = lists.filter { statuses.contains($0.key) }.values.flatMap { $0 }
            return Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        let ids = WatchHistory.shared.recentAnime(limit: 40).map(\.mediaId)
        var found: [Int: ALMedia] = [:]
        var missing: [Int] = []
        for id in ids {
            if let media = catalog.cached(id) { found[id] = media } else { missing.append(id) }
        }
        if !missing.isEmpty, let fetched = try? await catalog.search(ALSearch(ids: missing), perPage: 50).media {
            for media in fetched { found[media.id] = media }
        }
        return found
    }

    /// The followed anime a release's parsed title names, compared without case or punctuation.
    static func match(_ title: String, in media: [ALMedia]) -> ALMedia? {
        let wanted = normalize(title)
        guard !wanted.isEmpty else { return nil }
        return media.first { m in
            ([m.title.romaji, m.title.english, m.title.native] + (m.synonyms ?? [])).compactMap { $0 }.contains { normalize($0) == wanted }
        }
    }

    nonisolated static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(marks) { defaults.set(data, forKey: Self.marksKey) }
    }
}
