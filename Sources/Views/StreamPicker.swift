//
//  StreamPicker.swift
//  BocchiPlayer
//
//  "Choose Stream…" on an anime's page: what each streaming provider has for an episode, server by
//  server, with the match each provider made (and a way to change it) and a Sub/Dub switch.
//

import SwiftUI
import Combine
import KitaCore

@MainActor
final class StreamPickerPresenter: ObservableObject {
    static let shared = StreamPickerPresenter()

    struct Request: Identifiable {
        let id = UUID()
        let media: ALMedia
        let episode: Int
    }

    @Published var request: Request?

    func choose(media: ALMedia, episode: Int) {
        request = Request(media: media, episode: episode)
    }

    /// Plays `candidate` for the episode; the anime streams from its provider from now on.
    func play(_ candidate: StreamCandidate, media: ALMedia, episode: Int) {
        request = nil
        StreamResolver.shared.override(candidate, mediaId: media.id, episode: episode)
        Task { await TorrentPickerPresenter.startEpisode(media: media, episode: episode) }
    }
}

/// One provider's findings for the sheet.
@MainActor
final class StreamProviderModel: ObservableObject, Identifiable {
    enum ServerState {
        case waiting
        case loading
        case ready(StreamEpisodeServer)
        case failed(String)
    }

    let provider: InstalledStreamProvider
    let media: ALMedia
    let episode: Int
    nonisolated var id: String { provider.manifest.id }

    @Published var dub: Bool
    @Published var status: String?
    @Published var problem: String?
    @Published var match: StreamResolver.Match?
    @Published var results: [StreamSearchResult] = []
    @Published var servers: [(name: String, state: ServerState)] = []
    @Published var supportsDub = true
    private var work: Task<Void, Never>?

    init(provider: InstalledStreamProvider, media: ALMedia, episode: Int, dub: Bool) {
        self.provider = provider
        self.media = media
        self.episode = episode
        self.dub = dub
    }

    func start() {
        work?.cancel()
        work = Task { await run() }
    }

    func stop() { work?.cancel() }

    /// Uses another of the search results as the anime, and looks again.
    func use(_ result: StreamSearchResult) {
        StreamResolver.shared.setMatch(result, provider: provider.id, mediaId: media.id, dub: dub)
        start()
    }

    /// Searches the provider for `text` instead of the anime's titles.
    func search(_ text: String) {
        work?.cancel()
        work = Task {
            status = "Searching for “\(text)”…"
            problem = nil
            do {
                results = try await StreamResolver.shared.search(provider, media: media, query: text, dub: dub)
                status = nil
                if results.isEmpty { problem = "Nothing found for “\(text)”." }
            } catch {
                status = nil
                problem = ExtensionRuntime.describe(error)
            }
        }
    }

    private func run() async {
        let resolver = StreamResolver.shared
        problem = nil
        servers = []
        match = nil
        do {
            status = "Loading…"
            let settings = try await SeanimeRuntime.shared.settings(for: provider)
            supportsDub = settings.supportsDub
            if dub && !settings.supportsDub {
                status = nil
                problem = "This provider has no dubs."
                return
            }
            status = "Searching…"
            if results.isEmpty {
                results = (try? await resolver.search(provider, media: media, dub: dub)) ?? []
            }
            guard let found = try await resolver.match(provider, media: media, dub: dub) else {
                status = nil
                problem = results.isEmpty ? "The anime was not found." : "No result is clearly this anime. Pick it under Change Match."
                return
            }
            match = found
            status = "Finding episode \(episode)…"
            let list = try await resolver.episodes(provider, matchId: found.id)
            guard let entry = StreamMatcher.episode(episode, in: list, isMovie: media.isMovie) else {
                status = nil
                problem = "No episode \(episode) (\(list.count) listed)."
                return
            }
            let names = settings.episodeServers.isEmpty ? ["default"] : settings.episodeServers
            servers = names.map { ($0, .waiting) }
            status = nil
            for (index, name) in names.enumerated() {
                try Task.checkCancellation()
                servers[index].state = .loading
                do {
                    let answer = try await SeanimeRuntime.shared.findEpisodeServer(provider, episode: entry, server: name)
                    servers[index].state = answer.videoSources.isEmpty ? .failed("No video") : .ready(answer)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    servers[index].state = .failed(ExtensionRuntime.describe(error))
                }
            }
            // Nothing worked: the kept list may be stale, so opening this again asks for a new one.
            let isAnyReady = servers.contains { if case .ready = $0.state { return true } else { return false } }
            if !isAnyReady { resolver.forgetEpisodes(provider.id, matchId: found.id) }
        } catch is CancellationError {
        } catch {
            status = nil
            problem = ExtensionRuntime.describe(error)
        }
    }
}

struct StreamPickerSheet: View {
    let request: StreamPickerPresenter.Request
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var dub: Bool
    @State private var models: [StreamProviderModel] = []

    init(request: StreamPickerPresenter.Request) {
        self.request = request
        _dub = State(initialValue: StreamResolver.shared.wantsDub(mediaId: request.media.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.media.title.display(settings.titleLanguage)).font(.headline)
                    Text(request.media.isMovie ? "Movie" : "Episode \(request.episode)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Audio", selection: $dub) {
                    Text("Sub").tag(false)
                    Text("Dub").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if models.isEmpty {
                Text("No streaming provider is turned on. Add one in Settings ▸ Sources.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(models) { model in
                            StreamProviderSection(model: model) { candidate in
                                StreamPickerPresenter.shared.play(candidate, media: request.media, episode: request.episode)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { StreamPickerPresenter.shared.request = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(minWidth: 640, minHeight: 440)
        .onAppear(perform: reload)
        .onChange(of: dub) { reload() }
        .onDisappear { models.forEach { $0.stop() } }
    }

    private func reload() {
        models.forEach { $0.stop() }
        models = StreamProviderStore.shared.enabledStreamingProviders.map {
            StreamProviderModel(provider: $0, media: request.media, episode: request.episode, dub: dub)
        }
        models.forEach { $0.start() }
    }
}

private struct StreamProviderSection: View {
    @ObservedObject var model: StreamProviderModel
    let play: (StreamCandidate) -> Void
    @State private var query = ""
    @State private var isSearching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(model.provider.manifest.name).font(.headline)
                if let match = model.match {
                    Text(match.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                Menu("Change Match") {
                    ForEach(model.results) { result in
                        Button {
                            model.use(result)
                        } label: {
                            if result.id == model.match?.id { Label(result.title, systemImage: "checkmark") } else { Text(result.title) }
                        }
                    }
                    if !model.results.isEmpty { Divider() }
                    Button("Search…") { isSearching = true }
                }
                .fixedSize()
            }
            if isSearching {
                HStack {
                    TextField("Search \(model.provider.manifest.name)", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if !query.isEmpty { model.search(query) } }
                    Button("Done") { isSearching = false }
                }
            }
            if let status = model.status {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                }
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(model.servers.enumerated()), id: \.offset) { _, server in
                serverRow(server.name, server.state)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    @ViewBuilder
    private func serverRow(_ name: String, _ state: StreamProviderModel.ServerState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).frame(width: 140, alignment: .leading).lineLimit(1)
            switch state {
            case .waiting:
                Text("Waiting").foregroundStyle(.tertiary)
            case .loading:
                ProgressView().controlSize(.small)
            case .failed(let why):
                Text(why).foregroundStyle(.secondary).lineLimit(2).help(why)
            case .ready(let answer):
                HStack(spacing: 6) {
                    ForEach(Array(answer.videoSources.enumerated()), id: \.offset) { _, video in
                        Button(label(video)) {
                            play(StreamCandidate(providerId: model.provider.id, providerName: model.provider.manifest.name,
                                                 server: answer.server.isEmpty ? name : answer.server, headers: answer.headers,
                                                 video: video, dub: model.dub, fonts: answer.fonts))
                        }
                        .help(video.subtitles.isEmpty ? "No subtitle files" : "\(video.subtitles.count) subtitle file\(video.subtitles.count == 1 ? "" : "s")")
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func label(_ video: StreamVideoSource) -> String {
        let quality = video.quality.isEmpty ? (video.label ?? "Play") : video.quality
        return StreamMatcher.isHLS(video) || video.type == "mp4" ? quality : "\(quality) (\(video.type))"
    }
}
