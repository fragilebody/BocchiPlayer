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
    @ObservedObject private var picker = TorrentPickerPresenter.shared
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
        .sheet(item: $picker.request, onDismiss: { picker.finish(nil) }) { request in
            ProbePicker(search: request.search)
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

private struct ProbePicker: View {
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

struct ProbeControls: View {
    @ObservedObject private var player = AetherPlayer.shared
    @ObservedObject private var playback = PlaybackManager.shared
    @ObservedObject private var pip = PIPManager.shared
    private let controller = PlayerController.shared
    @State private var isShown = true

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { isShown.toggle() }
            VStack(spacing: 16) {
                if isShown {
                    HStack {
                        Button("Close", systemImage: "xmark") { controller.perform(.stop) }
                        Spacer()
                        Menu("Audio", systemImage: "waveform") { tracks(player.audioTracks) { .selectAudio(id: $0) } }
                        Menu("Subtitles", systemImage: "captions.bubble") {
                            Button("Off") { controller.perform(.selectSubtitle(id: PlayerTrack.subtitlesOff)) }
                            tracks(player.subtitleTracks) { .selectSubtitle(id: $0) }
                        }
                        Button("Picture in Picture", systemImage: "pip.enter") { controller.perform(.togglePiP) }
                            .disabled(!pip.isPossible)
                        Button("Landscape", systemImage: "rotate.right") { controller.perform(.toggleFullscreen) }
                    }
                }
                Spacer()
                if let message = playback.preparationMessage {
                    ProgressView()
                    Text(message)
                    if let action = playback.preparationAction { Button(action.title) { action.perform() } }
                }
                Spacer()
                if isShown {
                    PlaybackTimeReader(player.time) { seconds in
                        HStack {
                            Text(Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
                            Slider(value: Binding(get: { min(seconds, max(player.duration, 1)) },
                                                  set: { controller.perform(.seek(to: $0)) }),
                                   in: 0...max(player.duration, 1))
                        }
                        .monospacedDigit()
                    }
                    HStack(spacing: 40) {
                        Button("Back", systemImage: "gobackward.10") { controller.perform(.seekBackward) }
                        Button("Play", systemImage: player.isPaused ? "play.fill" : "pause.fill") { controller.perform(.togglePause) }
                        Button("Forward", systemImage: "goforward.10") { controller.perform(.seekForward) }
                    }
                    .font(.title)
                }
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(.white)
            .shadow(radius: 4)
            .padding()
        }
    }

    private func tracks(_ tracks: [PlayerTrack], _ action: @escaping (Int) -> PlayerAction) -> some View {
        ForEach(tracks) { track in Button(track.displayName) { controller.perform(action(track.id)) } }
    }
}
