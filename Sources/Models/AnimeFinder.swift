//
//  AnimeFinder.swift
//  BocchiPlayer
//
//  Finds the anime a file is of, by the title typed.
//

import Foundation
import Observation
import KitaCore

@Observable
final class AnimeFinder {
    var text: String
    var selection: Int?
    private(set) var results: [ALMedia] = []
    private(set) var isSearching = false
    private(set) var error: String?

    init(file: LibraryFile) { text = Self.searchText(for: file.path) }

    /// What to search for at first: nothing for a video that isn't named like a release, whose name may
    /// be private.
    static func searchText(for path: String) -> String {
        let name = FileName(path: path.split(separator: "/").suffix(2).joined(separator: "/"))
        return name.isRelease ? name.title ?? "" : ""
    }

    static func detail(_ media: ALMedia) -> String {
        [AniListMapper.formatLabel(media.format), WatchlistFilters.year(of: media).map(String.init),
         media.isMovie ? nil : media.episodes.map { "\($0) \($0 == 1 ? "episode" : "episodes")" }].compactMap { $0 }.joined(separator: " · ")
    }

    func search() async {
        let title = text.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { results = []; selection = nil; error = nil; return }
        isSearching = true
        defer { isSearching = false }
        // While typing.
        guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        var search = ALSearch(search: title, sort: ["SEARCH_MATCH"])
        if !BocchiSettings.showAdult { search.isAdult = false }
        do {
            let found = try await AnimeCatalog.shared.search(search, perPage: 25).media
            guard !Task.isCancelled else { return }
            results = found.filter { $0.format != "MUSIC" }
            error = nil
            selection = results.first?.id
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            selection = nil
            self.error = error.localizedDescription
        }
    }
}

extension LibraryModel {
    /// What choosing an anime for `file` does.
    func choiceExplanation(for file: LibraryFile) -> String {
        let count = filesSharingChoice(with: file).count
        return "“\(file.name)”" + (count > 1 ? " and \(count - 1) more of the same show." : ".") + " Watching it updates the anime you choose on \(AppState.shared.listService.displayName)."
    }
}
