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
    @State private var finder: AnimeFinder
    private let library = LibraryModel.shared

    init(file: LibraryFile) {
        self.file = file
        _finder = State(initialValue: AnimeFinder(file: file))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Choose Anime").font(.headline)
            Text(library.choiceExplanation(for: file))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Title", text: $finder.text, prompt: Text("Search AniList"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .padding(.top, 6)
            List(finder.results, selection: $finder.selection) { media in
                HStack(spacing: 12) {
                    AnimeCover(media: media)
                        .frame(width: 36, height: 54)
                        .clipShape(.rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title.display(titleLanguage)).lineLimit(1)
                        Text(AnimeFinder.detail(media)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { ids in
                if let id = ids.first { choose(id) }
            }
            .frame(height: 300)
            .overlay {
                if finder.results.isEmpty {
                    if finder.isSearching {
                        ProgressView()
                    } else if let error = finder.error {
                        Text(error).foregroundStyle(.secondary).padding()
                    } else if !finder.text.isEmpty {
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
                Button("Choose") { choose(finder.selection) }.keyboardShortcut(.defaultAction).disabled(finder.selection == nil)
            }
        }
        // Return in the meantime mustn't choose what the last title found.
        .onChange(of: finder.text) { finder.selection = nil }
        .task(id: finder.text) { await finder.search() }
    }

    private func choose(_ id: Int?) {
        library.choose(id, for: file)
        dismiss()
    }
}
