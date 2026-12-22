//
//  NavigationTests.swift
//  BocchiPlayerTests
//
//  Verifies back navigation across section jumps (genre tags from detail pages and Home "Show All").
//

import Foundation
import Testing
import KitaCore
import TorrentKit
@testable import BocchiPlayer

@MainActor
@Suite("BocchiNavigation")
struct NavigationTests {

    private func makeNavigation() -> (BocchiNavigation, AppState) {
        let appState = AppState(serverFactory: { _ in fatalError("unused in navigation tests") })
        let navigation = BocchiNavigation(appState: appState)
        return (navigation, appState)
    }

    @Test func genreTagFromDetailReturnsToDetailPageAndSelection() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.planning)
        nav.show(mediaId: 101)
        let route = DetailRoute(itemId: AnimeID.media(101).string)
        appState.rememberSelection("al:101:5", on: route)

        nav.search(genre: "Action")

        #expect(nav.section == .search)
        #expect(nav.searchFilters == SearchFilters(genres: ["Action"]))
        #expect(appState.detailPath.isEmpty)
        #expect(nav.returnTo?.helpTitle == "Back")

        nav.goBack()

        #expect(nav.section == .watchlist(.planning))
        #expect(appState.detailPath == [route])
        #expect(appState.detailSelection[route] == "al:101:5")
        #expect(nav.returnTo == nil)
    }

    @Test func genreTagFromRecommendedDetailRestoresFullDetailStack() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.planning)
        nav.show(mediaId: 101)
        nav.show(mediaId: 202)
        let expectedPath = [
            DetailRoute(itemId: AnimeID.media(101).string),
            DetailRoute(itemId: AnimeID.media(202).string),
        ]

        nav.search(genre: "Drama")
        #expect(nav.section == .search)
        #expect(appState.detailPath.isEmpty)

        nav.goBack()
        #expect(nav.section == .watchlist(.planning))
        #expect(appState.detailPath == expectedPath)

        // Closing the recommended page returns to the first detail page as usual.
        appState.closeDetail(animated: false)
        #expect(appState.detailPath == [expectedPath[0]])
    }

    @Test func genreTagFromSearchDetailRestoresDetailAndOriginalSearchQuery() {
        let (nav, appState) = makeNavigation()
        nav.section = .search
        nav.searchText = "frieren"
        nav.searchFilters = SearchFilters(sort: "SCORE_DESC")
        nav.show(mediaId: 154587)
        let route = DetailRoute(itemId: AnimeID.media(154587).string)

        nav.search(genre: "Fantasy")

        #expect(nav.section == .search)
        #expect(nav.searchText.isEmpty)
        #expect(nav.searchFilters == SearchFilters(genres: ["Fantasy"]))
        #expect(appState.detailPath.isEmpty)
        #expect(nav.returnTo != nil)

        nav.goBack()

        #expect(nav.section == .search)
        #expect(appState.detailPath == [route])
        #expect(nav.searchText == "frieren")
        #expect(nav.searchFilters == SearchFilters(sort: "SCORE_DESC"))
        #expect(nav.returnTo == nil)
    }

    @Test func chainedGenreHopsUnwindInOrder() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.planning)
        nav.show(mediaId: 1)
        nav.search(genre: "Action")
        nav.show(mediaId: 2)
        nav.search(genre: "Comedy")

        #expect(nav.searchFilters == SearchFilters(genres: ["Comedy"]))
        #expect(appState.detailPath.isEmpty)

        // First back returns to anime 2 over the Action search.
        nav.goBack()
        #expect(nav.section == .search)
        #expect(nav.searchFilters == SearchFilters(genres: ["Action"]))
        #expect(appState.detailPath == [DetailRoute(itemId: AnimeID.media(2).string)])

        // Closing anime 2 reveals the Action search, whose Back button returns to anime 1 on Watchlist.
        appState.closeDetail(animated: false)
        #expect(nav.returnTo != nil)
        nav.goBack()
        #expect(nav.section == .watchlist(.planning))
        #expect(appState.detailPath == [DetailRoute(itemId: AnimeID.media(1).string)])
        #expect(nav.returnTo == nil)
    }

    @Test func sidebarSwitchClearsDetailAndReturnHistory() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.planning)
        nav.show(mediaId: 101)
        nav.search(genre: "Action")
        nav.show(mediaId: 202)
        #expect(!appState.detailPath.isEmpty)
        #expect(nav.returnTo != nil)

        nav.section = .home
        #expect(appState.detailPath.isEmpty)
        #expect(nav.returnTo == nil)
    }

    @Test func showAllFromHomeRestoresPriorStateOnBack() {
        let (nav, appState) = makeNavigation()
        nav.section = .home
        nav.open(.watchlist(.completed))

        #expect(nav.section == .watchlist(.completed))
        #expect(nav.returnTo?.helpTitle == "Back to Home")

        nav.goBack()
        #expect(nav.section == .home)
        #expect(appState.detailPath.isEmpty)
        #expect(nav.returnTo == nil)
    }

    @Test func openSameSectionWithEmptyDetailPathDoesNotPushReturnTarget() {
        let (nav, appState) = makeNavigation()
        nav.section = .search
        nav.open(.search) { nav.searchFilters = SearchFilters(sort: "TRENDING_DESC") }

        #expect(nav.returnTo == nil)
        #expect(appState.detailPath.isEmpty)
        nav.goBack()
        #expect(nav.section == .search)
    }

    @Test func restoreDetailPagesDropsStaleSelectionKeys() {
        let (_, appState) = makeNavigation()
        let kept = DetailRoute(itemId: AnimeID.media(1).string)
        let stray = DetailRoute(itemId: AnimeID.media(2).string)

        appState.restoreDetailPages([kept], selection: [kept: "ep1", stray: "ep2"], animated: false)

        #expect(appState.detailPath == [kept])
        #expect(appState.detailSelection == [kept: "ep1"])
    }

    @Test func backFromAnotherListReturnsToTheFirst() {
        let (nav, _) = makeNavigation()
        nav.section = .watchlist(.paused)
        nav.open(.watchlist(.completed))
        #expect(nav.returnTo?.helpTitle == "Back to Paused")

        nav.goBack()

        #expect(nav.section == .watchlist(.paused))
        #expect(nav.returnTo == nil)
    }

    @Test func pickingAnotherListClosesAnimePages() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.current)
        nav.show(mediaId: 101)

        nav.section = .watchlist(.planning)

        #expect(appState.detailPath.isEmpty)
    }

    @Test func goingToTheShownPageClosesAnimePagesOverIt() {
        let (nav, appState) = makeNavigation()
        nav.show(mediaId: 101)

        nav.go(to: .home)

        #expect(nav.section == .home)
        #expect(appState.detailPath.isEmpty)
    }

    @Test func signingOutLeavesTheOneWatchlistAGuestHas() {
        let (nav, _) = makeNavigation()
        nav.section = .watchlist(.dropped)

        nav.accountChanged(isGuest: false)
        #expect(nav.section == .watchlist(.dropped))

        nav.accountChanged(isGuest: true)
        #expect(nav.section == .watchlist(.current))

        nav.section = .schedule
        nav.accountChanged(isGuest: true)
        #expect(nav.section == .schedule)
    }

    @Test func findUsesThePagesFieldOrOpensSearch() {
        let (nav, appState) = makeNavigation()
        nav.section = .watchlist(.planning)
        nav.find()
        #expect(nav.section == .watchlist(.planning))
        #expect(nav.wantsSearchFocus)

        nav.section = .history
        nav.find()
        #expect(nav.section == .history)
        nav.section = .library
        nav.find()
        #expect(nav.section == .library)
        nav.section = .watchlist(.planning)

        // An anime's page has no field: Search opens, and Back returns to the page.
        nav.show(mediaId: 101)
        nav.find()
        #expect(nav.section == .search)
        #expect(appState.detailPath.isEmpty)
        #expect(nav.returnTo?.section == .watchlist(.planning))
    }

    @Test(arguments: [("Schedule", BocchiSection.schedule), ("watchlist", .watchlist(.current)),
                      ("watching", .watchlist(.current)), ("Rewatching", .watchlist(.repeating)), ("history", .history), ("library", .library)])
    func sectionNames(name: String, section: BocchiSection) {
        #expect(BocchiSection(name: name) == section)
    }

    @Test func anEpisodeOpensItsAnimeWithThatEpisodeSelected() {
        let (nav, appState) = makeNavigation()
        nav.show(ALMedia(id: 101, title: ALTitle(romaji: "Bocchi")), episode: 5)
        #expect(appState.detailPath == [DetailRoute(itemId: "al:101", episodeId: "al:101:5")])

        var film = ALMedia(id: 202, title: ALTitle(romaji: "Film"))
        film.format = "MOVIE"
        nav.show(film, episode: 1)
        #expect(appState.detailPath.last == DetailRoute(itemId: "al:202"))
    }

    @Test func unknownSectionName() {
        #expect(BocchiSection(name: "nowhere") == nil)
    }
}

@MainActor
@Suite struct SearchFilterTests {
    @Test func eachFilterInUseIsAChipThatTakesItAway() {
        var filters = SearchFilters(genres: ["Action", "Sci-Fi"], season: "WINTER", year: 2026, format: "TV",
                                    status: "RELEASING", sort: "SCORE_DESC", onListOnly: true)
        #expect(filters.chips.map(\.label) == ["Action", "Sci-Fi", "Winter", "2026", "TV", "Airing", "On My Lists"])

        filters.remove(filters.chips[0])
        #expect(filters.genres == ["Sci-Fi"])
        while let chip = filters.chips.first { filters.remove(chip) }
        #expect(filters == SearchFilters(sort: "SCORE_DESC"))
    }

    @Test func clearingKeepsTheSortOrder() {
        #expect(SearchFilters(genres: ["Drama"], sort: "SCORE_DESC").cleared == SearchFilters(sort: "SCORE_DESC"))
        #expect(SearchFilters(sort: "SCORE_DESC").chips.isEmpty)
    }
}

@MainActor
@Suite struct TorrentSelectionTests {
    private func row(_ hash: String, paused: Bool) -> TorrentManager.Row {
        TorrentManager.Row(hash: hash, name: hash, status: TorrentStatus(name: hash, state: .downloading, isPaused: paused),
                           mediaId: nil, keep: false, savePath: URL(fileURLWithPath: "/tmp"))
    }

    @Test func theButtonResumesOnlyWhenAllArePaused() {
        #expect(!TorrentsView.canResume([]))
        #expect(TorrentsView.canResume([row("a", paused: true), row("b", paused: true)]))
        #expect(!TorrentsView.canResume([row("a", paused: true), row("b", paused: false)]))
    }

    @Test func theAnimeIsOfferedWhenAllAreForIt() {
        var a = row("a", paused: true), b = row("b", paused: true)
        #expect(TorrentsView.anime(of: [a]) == nil)
        a.mediaId = 7
        #expect(TorrentsView.anime(of: [a]) == 7)
        #expect(TorrentsView.anime(of: [a, b]) == nil)
        b.mediaId = 7
        #expect(TorrentsView.anime(of: [a, b]) == 7)
        b.mediaId = 8
        #expect(TorrentsView.anime(of: [a, b]) == nil)
    }

    @Test func aCopiedMagnetHasTheNameAndTrackers() {
        var torrent = row(String(repeating: "a", count: 40), paused: false)
        torrent.name = "[Group] Show & Tell - 01"
        let magnet = TorrentsView.magnet(torrent)
        #expect(magnet.hasPrefix("magnet:?xt=urn:btih:\(torrent.hash)&dn=%5BGroup%5D%20Show%20%26%20Tell%20-%2001&tr="))
    }

    @Test func removingAsksAboutFilesOnlyWhenThereCanBeSome() {
        let one = TorrentsView.Removal(rows: [row("a", paused: false)], hasFiles: true)
        #expect(one.title == "Remove “a”?")
        #expect(one.message.contains("leaves its files where they are"))
        let two = TorrentsView.Removal(rows: [row("a", paused: false), row("b", paused: false)], hasFiles: true)
        #expect(two.title == "Remove 2 torrents?")
        #expect(TorrentsView.Removal(rows: one.rows, hasFiles: false).message == "Nothing was downloaded yet.")
    }
}
