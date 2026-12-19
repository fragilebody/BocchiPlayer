//
//  ScheduleTests.swift
//  BocchiPlayerTests
//
//  RSS parsing, the AniSchedule feeds, and the dub schedule's weeks.
//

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
        func slots(weeksFromAiring weeks: Int) -> [ScheduleView.Slot] {
            let start = date.addingTimeInterval(Double(weeks) * 7 * 86_400 - 86_400)
            return ScheduleView.dubSlots([dub], from: start, to: start.addingTimeInterval(7 * 86_400))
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
