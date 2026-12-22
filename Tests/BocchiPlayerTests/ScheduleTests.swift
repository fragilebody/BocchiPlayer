//
//  ScheduleTests.swift
//  BocchiPlayerTests
//
//  RSS parsing, the AniSchedule feeds, the dub schedule's weeks, and what the Schedule page shows.
//

import Anitomy
import Foundation
import Testing
@testable import BocchiPlayer

@Suite struct RSSFeedTests {
    @Test func nyaaItemsGiveMagnetsFromTheirInfoHash() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss xmlns:atom="http://www.w3.org/2005/Atom" xmlns:nyaa="https://nyaa.si/xmlns/nyaa" version="2.0">
          <channel>
            <title>Nyaa - Home - Torrent File RSS</title>
            <item>
              <title>[SubsPlease] Sousou no Frieren - 05 (1080p) [ABCD1234].mkv</title>
              <link>https://nyaa.si/download/1.torrent</link>
              <guid isPermaLink="true">https://nyaa.si/view/1</guid>
              <pubDate>Fri, 20 Nov 2026 17:30:02 -0000</pubDate>
              <nyaa:seeders>120</nyaa:seeders>
              <nyaa:infoHash>0123456789ABCDEF0123456789ABCDEF01234567</nyaa:infoHash>
            </item>
            <item>
              <title><![CDATA[Other & Co - 02]]></title>
              <link>magnet:?xt=urn:btih:89abcdef0123456789abcdef0123456789abcdef&amp;dn=x</link>
            </item>
          </channel>
        </rss>
        """
        let items = RSSFeed.parse(Data(xml.utf8))
        try #require(items.count == 2)
        #expect(items[0].guid == "https://nyaa.si/view/1")
        #expect(items[0].infoHash == "0123456789abcdef0123456789abcdef01234567")
        #expect(items[0].magnet?.hasPrefix("magnet:?xt=urn:btih:0123456789abcdef") == true)
        #expect(items[0].published != nil)
        #expect(items[1].title == "Other & Co - 02")
        #expect(items[1].infoHash == "89abcdef0123456789abcdef0123456789abcdef")
        #expect(items[1].magnet?.hasPrefix("magnet:?xt=urn:btih:89abcdef") == true)
    }

    @Test func atomEntriesUseTheirHref() {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry><title>Show - 01</title><id>tag:1</id><link href="https://example.com/a.torrent"/><updated>2026-11-20T10:00:00Z</updated></entry>
        </feed>
        """
        let items = RSSFeed.parse(Data(xml.utf8))
        #expect(items.first?.link == "https://example.com/a.torrent")
        #expect(items.first?.guid == "tag:1")
        #expect(items.first?.magnet == nil)
        #expect(items.first?.published != nil)
    }
}

@Suite struct AniScheduleTests {
    @Test func feedsDecode() throws {
        let releases = try JSONDecoder().decode([AniScheduleRelease].self, from: Data("""
        [{"id": 202851, "idMal": 63240, "format": "ONA", "duration": 20,
          "episode": {"aired": 25, "airedAt": "2026-11-21T03:00:00Z", "addedAt": "2026-11-21T03:00:17Z"}}]
        """.utf8))
        #expect(releases.first?.episode.aired == 25)
        #expect(releases.first?.releasedAt == AniSchedule.date("2026-11-21T03:00:17Z"))

        let dubs = try JSONDecoder().decode([AniScheduleDub].self, from: Data("""
        [{"title": "X", "episodeDate": "2026-11-21T15:00:00Z", "episodeNumber": 7, "episodes": 12, "unaired": false,
          "media": {"media": {"id": 199007, "title": {"romaji": "X"}, "format": "TV",
                              "airingSchedule": {"nodes": [{"episode": 8, "airingAt": "2026-11-28T15:00:00Z"}]}}}}]
        """.utf8))
        #expect(dubs.first?.media?.media?.id == 199007)
        #expect(dubs.first?.episodeNumber == 7)
    }

    @Test @MainActor func dubWeeksMoveTheEpisodeNumberAlong() throws {
        let date = try #require(AniSchedule.date("2026-11-21T15:00:00Z"))
        let media = ALMedia(id: 1, title: ALTitle(romaji: "X"))
        let dub = AniScheduleDub(episodeDate: "2026-11-21T15:00:00Z", episodeNumber: 7, episodes: 8,
                                 media: .init(media: media))
        func slots(weeksFromAiring weeks: Int) -> [ScheduleSlot] {
            let start = date.addingTimeInterval(Double(weeks) * 7 * 86_400 - 86_400)
            return ScheduleSlot.dubs([dub], from: start, to: start.addingTimeInterval(7 * 86_400))
        }
        #expect(slots(weeksFromAiring: 0).first?.episode == 7)
        #expect(slots(weeksFromAiring: 1).first?.episode == 8)
        #expect(slots(weeksFromAiring: -2).first?.episode == 5)
        // Past the last episode.
        #expect(slots(weeksFromAiring: 2).isEmpty)
    }
}

@Suite @MainActor struct ReleaseMatchTests {
    @Test func titlesMatchWithoutCaseOrPunctuation() {
        var frieren = ALMedia(id: 154587, title: ALTitle(romaji: "Sousou no Frieren", english: "Frieren: Beyond Journey's End"))
        frieren.synonyms = ["Frieren"]
        let other = ALMedia(id: 2, title: ALTitle(romaji: "Something Else"))
        #expect(ReleaseWatcher.match("Sousou no Frieren", in: [other, frieren])?.id == 154587)
        #expect(ReleaseWatcher.match("frieren beyond journeys end", in: [other, frieren])?.id == 154587)
        #expect(ReleaseWatcher.match("Frieren", in: [frieren])?.id == 154587)
        #expect(ReleaseWatcher.match("Frieren 2nd Season", in: [frieren]) == nil)
    }
}

@MainActor
@Suite struct SchedulePageTests {
    private let now = Date(timeIntervalSince1970: 1_797_800_000)

    private func media(_ id: Int, episodes: Int? = 12, status: ALListStatus? = nil, progress: Int? = nil) -> ALMedia {
        var media = ALMedia(id: id, title: ALTitle(romaji: "Anime \(id)"))
        media.episodes = episodes
        media.mediaListEntry = status.map { ALListEntry(id: id, status: $0, progress: progress) }
        return media
    }

    private func progress(_ lists: [ALListStatus: [ALMedia]] = [:], played: [String] = []) -> WatchProgress {
        let history = WatchHistory(url: nil)
        for id in played { history.setPlayed(true, id) }
        return WatchProgress(lists: lists, history: history.snapshot)
    }

    private func slot(_ media: ALMedia, episode: Int = 5, hours: Double = -1, delayed: Bool = false) -> ScheduleSlot {
        ScheduleSlot(id: "\(media.id)-\(episode)", media: media, episode: episode, date: now.addingTimeInterval(hours * 3600), isDelayed: delayed)
    }

    @Test func aCardSaysWhetherItsEpisodeIsOutOrSeen() {
        let show = media(1, status: .current, progress: 4)
        #expect(slot(show).detail(isWatched: false, now: now).hasPrefix("Ep 5 of 12 · "))
        #expect(slot(show).detail(isWatched: false, now: now).hasSuffix(" · Aired"))
        #expect(slot(show).detail(isWatched: true, now: now).hasSuffix(" · Watched"))
        #expect(slot(show, delayed: true).detail(isWatched: false, now: now).hasSuffix(" · Delayed"))
        let later = slot(show, hours: 1).detail(isWatched: false, now: now)
        #expect(!later.contains("Aired") && !later.contains("Watched"))
    }

    @Test func aCardOpensItsEpisodeOrTheLatestOut() {
        var show = media(1)
        func airs(_ episode: Int, inHours hours: Double) {
            show.nextAiringEpisode = ALNextAiring(episode: episode, airingAt: Int(now.addingTimeInterval(hours * 3600).timeIntervalSince1970))
        }
        airs(12, inHours: 24)
        #expect(slot(show, episode: 11).episodeToOpen(now: now) == 11)
        #expect(slot(show, episode: 12, hours: 24).episodeToOpen(now: now) == 11)
        // Two weeks ahead; and asked before episode 12 came out.
        #expect(slot(show, episode: 13, hours: 192).episodeToOpen(now: now) == 11)
        airs(12, inHours: -1)
        #expect(slot(show, episode: 13, hours: 167).episodeToOpen(now: now) == 12)
        airs(1, inHours: 24)
        #expect(slot(show, episode: 1, hours: 24).episodeToOpen(now: now) == nil)
        // A dub comes without the Japanese airings, which are ahead of it.
        #expect(slot(media(2), episode: 6, hours: 24).episodeToOpen(now: now) == 6)
    }

    @Test func onlyWhatIsSeenOrNotFollowedIsDimmed() {
        let followed = media(1, status: .current, progress: 4), other = media(2)
        #expect(!slot(followed).isDimmed(isWatched: false, now: now))
        #expect(slot(followed).isDimmed(isWatched: true, now: now))
        #expect(slot(other).isDimmed(isWatched: false, now: now))
        #expect(!slot(other, hours: 1).isDimmed(isWatched: false, now: now))
    }

    @Test func watchedComesFromTheListsAndFromThisMac() {
        let old = media(1, status: .current, progress: 4)
        // The schedule was fetched before episode 5 was watched; the lists know.
        let seen = progress([.current: [media(1, status: .current, progress: 5)]])
        #expect(seen.hasWatched(old, episode: 5))
        #expect(!seen.hasWatched(old, episode: 6))
        #expect(!progress().hasWatched(old, episode: 5))
        #expect(progress([.completed: [media(3, status: .completed)]]).hasWatched(media(3), episode: 12))
        #expect(progress(played: ["al:2:5"]).hasWatched(media(2), episode: 5))
        #expect(progress(played: ["al:2:1"]).hasWatched(media(2), episode: nil))
    }

    @Test func theWeekKeepsItsOwnDaysAndTheUsersAnime() {
        let day = Calendar.current.startOfDay(for: now)
        let listed = media(1), unlisted = media(2)
        var adult = media(3)
        adult.isAdult = true
        let slots = [slot(listed, hours: 0), slot(unlisted, hours: 0), slot(adult, hours: 0), slot(listed, episode: 6, hours: 7 * 24)]
        let progress = progress([.planning: [media(1, status: .planning)]])
        func shown(onListOnly: Bool, showAdult: Bool = false) -> [String] {
            ScheduleSlot.shown(slots, days: [day], progress: progress, onListOnly: onListOnly, showAdult: showAdult).map(\.id)
        }
        #expect(shown(onListOnly: false) == ["1-5", "2-5"])
        #expect(shown(onListOnly: false, showAdult: true) == ["1-5", "2-5", "3-5"])
        #expect(shown(onListOnly: true) == ["1-5"])
        let entry = ScheduleSlot.shown(slots, days: [day], progress: progress, onListOnly: true, showAdult: false).first?.media.mediaListEntry
        #expect(entry?.status == .planning)
    }

    /// In Santiago the clocks go forward at midnight on Sunday, September 6, 2026.
    @Test func aWeekWhoseFirstDayBeginsAtOneKeepsItsDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        calendar.firstWeekday = 1
        let wednesday = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 9, hour: 12)))
        let week = ScheduleView.week(0, now: wednesday, calendar: calendar)
        #expect(week.map { calendar.component(.day, from: $0) } == Array(6...12))
        #expect(week.map { calendar.component(.hour, from: $0) } == [1, 0, 0, 0, 0, 0, 0])
        for offset in [-1, 0, 1] {
            let days = ScheduleView.week(offset, now: wednesday, calendar: calendar)
            let slots = days.map { slot(media(Int($0.timeIntervalSince1970)), hours: ($0.timeIntervalSince(now) + 7200) / 3600) }
            #expect(ScheduleSlot.shown(slots, days: days, progress: progress(), onListOnly: false, showAdult: false, calendar: calendar).count == 7)
        }
    }

    @Test func aBatchOrSpecialIsNoSingleEpisode() {
        #expect(ReleaseWatcher.episode(in: Anitomy.parse("[Group] Show - 05 [1080p].mkv")) == 5)
        #expect(ReleaseWatcher.episode(in: Anitomy.parse("[Group] Show - 05.5 [1080p].mkv")) == nil)
        #expect(ReleaseWatcher.episode(in: Anitomy.parse("[Group] Show - 01-12 [1080p].mkv")) == nil)
    }

    @Test func aGuestIsNotAskedForLists() {
        #expect(ScheduleView.showsOnlyListed(onListOnly: true, isGuest: false))
        #expect(!ScheduleView.showsOnlyListed(onListOnly: true, isGuest: true))
        #expect(!ScheduleView.showsOnlyListed(onListOnly: false, isGuest: false))
    }

    @Test func newEpisodesAreRecentAndNotWatched() {
        func release(_ id: String, _ mediaId: Int?, _ episode: Int?, daysAgo: Double) -> ReleaseWatcher.Release {
            ReleaseWatcher.Release(id: id, title: id, detail: "", date: now.addingTimeInterval(-daysAgo * 86_400), mediaId: mediaId, episode: episode)
        }
        let recent = [release("new", 1, 6, daysAgo: 1), release("seen", 1, 5, daysAgo: 1), release("rss", nil, nil, daysAgo: 2),
                      release("old", 1, 7, daysAgo: 30)]
        let progress = progress([.current: [media(1, status: .current, progress: 5)]])
        #expect(NewEpisodesStrip.releases(recent, progress: progress, now: now).map(\.id) == ["new", "rss"])
    }

    @Test func aPickedDayStaysUntilTheUserScrolls() {
        let first = Calendar.current.startOfDay(for: now), last = first.addingTimeInterval(6 * 86_400)
        let inView = DayInView()
        inView.scrolled(to: [last, first])
        #expect(inView.day == first)
        // The end of the week can't scroll to the top: the page still shows the first days.
        inView.pick(last)
        inView.scrolled(to: [first, last])
        #expect(inView.day == last)
        inView.userScrolls()
        inView.scrolled(to: [first, last])
        #expect(inView.day == first)
    }
}
