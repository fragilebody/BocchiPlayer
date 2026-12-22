//
//  ChooseAnimeSheet.swift
//  BocchiPlayer
//
//  Choose Anime…: the user says what a video in the Library is. The choice goes for every file of the
//  same show, also the ones that come later.
//

import SwiftUI
import KitaCore

struct ChooseAnimeSheet: View {
    let file: LibraryFile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var text = ""
    @State private var results: [ALMedia] = []
    @State private var selection: Int?
    @State private var isSearching = false
    @State private var error: String?
    private let library = LibraryModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Choose Anime").font(.headline)
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Title", text: $text, prompt: Text("Search AniList"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .padding(.top, 6)
            List(results, selection: $selection) { media in
                HStack(spacing: 12) {
                    AnimeCover(media: media)
                        .frame(width: 36, height: 54)
                        .clipShape(.rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title.display(titleLanguage)).lineLimit(1)
                        Text(Self.detail(media)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { ids in
                if let id = ids.first { choose(id) }
            }
            .frame(height: 300)
            .overlay {
                if results.isEmpty {
                    if isSearching {
                        ProgressView()
                    } else if let error {
                        Text(error).foregroundStyle(.secondary).padding()
                    } else if !text.isEmpty {
                        Text("No Results").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if file.mediaId != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Not an Anime") { choose(nil) }.help("Move it to Unidentified")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Choose") { choose(selection) }.keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
        }
        .onAppear { text = Self.searchText(for: file.path) }
        // Return in the meantime mustn't choose what the last title found.
        .onChange(of: text) { selection = nil }
        .task(id: text) { await search() }
    }

    private var explanation: String {
        let count = library.filesSharingChoice(with: file).count
        return "“\(file.name)”" + (count > 1 ? " and \(count - 1) more of the same show." : ".") + " Watching it updates the anime you choose on AniList."
    }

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

    private func search() async {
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

    private func choose(_ id: Int?) {
        library.choose(id, for: file)
        dismiss()
    }
}
