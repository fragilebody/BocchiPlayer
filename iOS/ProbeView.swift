//
//  ProbeView.swift
//  BocchiPlayer (iOS)
//
//  A bare screen to try playback, torrents and sources with before the pages exist. It goes once they do.
//

import SwiftUI
import UniformTypeIdentifiers
import KitaCore
import TorrentKit

struct ProbeView: View {
    @ObservedObject private var torrents = TorrentManager.shared
    @State private var files: [URL] = []
    @State private var magnet = ""
    @State private var source = ""
    @State private var episode = "al:21:1"
    @State private var note = ""
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            List {
                Section("Files in the app's folder") {
                    ForEach(files, id: \.self) { file in
                        Button(file.lastPathComponent) { play(file) }
                    }
                    Button("Choose a File…") { isImporting = true }
                }
                Section("Magnet link") {
                    TextField("magnet:?xt=…", text: $magnet)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Play") { BocchiRouter.shared.play(magnet: magnet) }
                        .disabled(magnet.isEmpty)
                }
                Section("Sources") {
                    TextField("Address", text: $source)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add") { Task { await addSource() } }
                        .disabled(source.isEmpty)
                    TextField("al:<anilist id>:<episode>", text: $episode)
                    Button("Play Episode") { BocchiRouter.shared.play(episodeId: episode) }
                    if !note.isEmpty { Text(note).font(.footnote) }
                }
                Section("Torrents") {
                    ForEach(torrents.rows) { row in
                        Text(verbatim: "\(row.status.name) \(Int(row.status.progress * 100))% \(row.status.peers) peers")
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("BocchiPlayer")
        }
        .task { files = Self.videos() }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.movie, .data]) { result in
            guard case .success(let url) = result else { return }
            _ = url.startAccessingSecurityScopedResource()
            play(url)
        }
    }

    private func play(_ file: URL) { PlaybackManager.shared.startPlayback(item: LocalFileID(path: file.path).item) }

    private func addSource() async {
        do {
            if let count = try await StreamProviderStore.shared.addIfSeanime(source) {
                note = "Added \(count) Seanime provider(s)"
            } else {
                _ = try await ExtensionStore.shared.add(source)
                note = "Added a torrent source list"
            }
        } catch {
            note = error.localizedDescription
        }
    }

    private static func videos() -> [URL] {
        let folder = URL.documentsDirectory
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found.filter { LibraryScanner.isVideo($0.path) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

struct ProbePicker: View {
    @ObservedObject var search: SourceSearch

    var body: some View {
        List(search.results) { result in
            Button { TorrentPickerPresenter.shared.finish(result) } label: {
                Text(verbatim: "\(result.seeders) ▲ · \(result.size.formatted(.byteCount(style: .file))) · \(result.title)")
                    .font(.footnote)
            }
        }
        .overlay {
            if search.results.isEmpty { Text(search.isComplete ? "Nothing found" : "Searching…") }
        }
    }
}
