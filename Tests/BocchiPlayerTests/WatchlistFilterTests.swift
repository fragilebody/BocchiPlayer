//
//  WatchlistFilterTests.swift
//  BocchiPlayerTests
//
//  The order and filters of the Watchlist pages.
//

import Foundation
import Testing
@testable import BocchiPlayer

@Suite struct WatchlistFilterTests {
    /// Three entries whose every sortable value goes up with their id, and one (9) with none.
    private let list: [ALMedia] = {
        let titles = ["Azumanga", "Bocchi", "Chihayafuru"]
        return (1...3).map { n in
            var m = ALMedia(id: n, title: ALTitle(romaji: titles[n - 1]))
            m.format = n == 1 ? "MOVIE" : "TV"
            m.status = n == 3 ? "RELEASING" : "FINISHED"
            m.countryOfOrigin = n == 2 ? "CN" : "JP"
            m.genres = [["Comedy"], ["Comedy", "Music"], ["Drama"]][n - 1]
            m.startDate = ALFuzzyDate(year: 2020 + n, month: 1, day: 1)
            m.averageScore = 70 + n
            m.popularity = 1000 * n
            m.mediaListEntry = ALListEntry(id: 100 + n, status: .current, progress: n, score: Double(n), updatedAt: 5000 + n,
                                           startedAt: ALFuzzyDate(year: 2024, month: n), completedAt: ALFuzzyDate(year: 2025, month: 1, day: n))
            return m
        } + [ALMedia(id: 9, title: ALTitle(romaji: "Zombie"))]
    }()

    private func ids(_ key: WatchlistSort.Key, ascending: Bool) -> [Int] {
        WatchlistSort(key: key, isAscending: ascending).sorted([list[1], list[3], list[2], list[0]], language: .romaji).map(\.id)
    }

    @Test(arguments: WatchlistSort.Key.allCases.filter { $0 != .title })
    func sortsBothWaysWithMissingValuesLast(key: WatchlistSort.Key) {
        #expect(ids(key, ascending: true) == [1, 2, 3, 9])
        #expect(ids(key, ascending: false) == [3, 2, 1, 9])
    }

    @Test func sortsByTitleInTheLanguageShown() {
        #expect(ids(.title, ascending: true) == [1, 2, 3, 9])
        #expect(ids(.title, ascending: false) == [9, 3, 2, 1])
        let a = ALMedia(id: 1, title: ALTitle(romaji: "B", english: "X")), b = ALMedia(id: 2, title: ALTitle(romaji: "C", english: "W"))
        let sort = WatchlistSort(key: .title, isAscending: true)
        #expect(sort.sorted([b, a], language: .romaji).map(\.id) == [1, 2])
        #expect(sort.sorted([a, b], language: .english).map(\.id) == [2, 1])
    }

    @Test func anUnratedScoreOfZeroIsNoScore() {
        var unrated = list[0]
        unrated.mediaListEntry?.score = 0
        #expect(WatchlistSort(key: .score, isAscending: true).sorted([unrated, list[1]], language: .romaji).map(\.id) == [2, 1])
    }

    @Test func equalValuesGoByTitle() {
        var a = list[0], b = list[1]
        a.averageScore = 80
        b.averageScore = 80
        #expect(WatchlistSort(key: .averageScore, isAscending: false).sorted([b, a], language: .romaji).map(\.id) == [1, 2])
    }

    @Test func theOrderIsSavedAndStartsTheUsualWay() {
        for key in WatchlistSort.Key.allCases {
            for ascending in [true, false] {
                let sort = WatchlistSort(key: key, isAscending: ascending)
                #expect(WatchlistSort(rawValue: sort.rawValue) == sort)
            }
        }
        #expect(WatchlistSort(rawValue: "nonsense") == nil)
        var sort = WatchlistSort.default
        sort.key = .title
        #expect(sort.isAscending)
        sort.key = .score
        #expect(!sort.isAscending)
    }

    @Test func eachFilterAlone() {
        #expect(WatchlistFilters().apply(to: list).map(\.id) == [1, 2, 3, 9])
        #expect(WatchlistFilters(text: "boc").apply(to: list).map(\.id) == [2])
        #expect(WatchlistFilters(genres: ["Comedy"]).apply(to: list).map(\.id) == [1, 2])
        #expect(WatchlistFilters(genres: ["Comedy", "Music"]).apply(to: list).map(\.id) == [2])
        #expect(WatchlistFilters(format: "MOVIE").apply(to: list).map(\.id) == [1])
        #expect(WatchlistFilters(status: "RELEASING").apply(to: list).map(\.id) == [3])
        #expect(WatchlistFilters(country: "JP").apply(to: list).map(\.id) == [1, 3])
        #expect(WatchlistFilters(year: 2022).apply(to: list).map(\.id) == [2])
    }

    @Test func filtersCombine() {
        #expect(WatchlistFilters(genres: ["Comedy"], format: "TV").apply(to: list).map(\.id) == [2])
        #expect(WatchlistFilters(text: "azu", format: "TV").apply(to: list).isEmpty)
    }

    @Test func everyWordMustBeInATitleOrSynonym() {
        var m = ALMedia(id: 1, title: ALTitle(romaji: "Bocchi the Rock!", native: "ぼっち・ざ・ろっく！"))
        m.synonyms = ["BTR"]
        #expect(WatchlistFilters(text: "rock boc").apply(to: [m]).count == 1)
        #expect(WatchlistFilters(text: "btr").apply(to: [m]).count == 1)
        #expect(WatchlistFilters(text: "ぼっち").apply(to: [m]).count == 1)
        #expect(WatchlistFilters(text: "rock kita").apply(to: [m]).isEmpty)
    }

    @Test func chipsNameAndRemoveTheirFilter() {
        var filters = WatchlistFilters(text: "x", genres: ["Drama", "Music"], format: "TV_SHORT", status: "CANCELLED", country: "KR", year: 2011)
        #expect(filters.chips.map(\.label) == ["Drama", "Music", "TV Short", "Cancelled", "South Korea", "2011"])
        for chip in filters.chips { filters.remove(chip) }
        #expect(filters == WatchlistFilters(text: "x"))
        #expect(!filters.isEmpty)
        #expect(WatchlistFilters(text: "  ").isEmpty)
    }

    @Test func yearsAreTheListsOwn() {
        #expect(WatchlistFilters.years(in: list) == [2023, 2022, 2021])
    }
}
