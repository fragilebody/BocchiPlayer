//
//  TouchChooseAnime.swift
//  BocchiPlayer (iOS)
//
//  Which anime a file is of, when the app didn't find it or got it wrong.
//

import SwiftUI
import KitaCore

struct TouchChooseAnime: View {
    let file: LibraryFile
    @State private var finder: AnimeFinder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.titleLanguage) private var titleLanguage

    init(file: LibraryFile) {
        self.file = file
        _finder = State(initialValue: AnimeFinder(file: file))
    }

    var body: some View {
        NavigationStack {
            List {
                Text(LibraryModel.shared.choiceExplanation(for: file)).font(.footnote).foregroundStyle(.secondary)
                ForEach(finder.results) { media in
                    Button { choose(media.id) } label: {
                        HStack(spacing: 12) {
                            AnimeCover(media: media).frame(width: 44, height: 66).clipShape(.rect(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(media.title.display(titleLanguage)).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(AnimeFinder.detail(media)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if finder.results.isEmpty {
                    if finder.isSearching {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if let error = finder.error {
                        Text(error).foregroundStyle(.secondary)
                    } else if !finder.text.isEmpty {
                        Text("No Results").foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $finder.text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search AniList")
            .task(id: finder.text) { await finder.search() }
            .navigationTitle("Choose Anime")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .close) { dismiss() } }
                if file.mediaId != nil { ToolbarItem(placement: .primaryAction) { Button("Not an Anime") { choose(nil) } } }
            }
        }
        .modifier(ClosesForPlayer())
    }

    private func choose(_ id: Int?) {
        LibraryModel.shared.choose(id, for: file)
        dismiss()
    }
}
