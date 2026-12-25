//
//  TouchStreamPicker.swift
//  BocchiPlayer (iOS)
//
//  Which online stream an episode plays from: each provider with its servers and qualities.
//

import SwiftUI
import KitaCore

struct TouchStreamPicker: View {
    let request: StreamPickerPresenter.Request
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var dub: Bool
    @State private var models: [StreamProviderModel] = []

    init(request: StreamPickerPresenter.Request) {
        self.request = request
        _dub = State(initialValue: StreamResolver.shared.wantsDub(mediaId: request.media.id))
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Audio", selection: $dub) {
                    Text("Sub").tag(false)
                    Text("Dub").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                ForEach(models) { model in
                    ProviderSection(model: model) { StreamPickerPresenter.shared.play($0, media: request.media, episode: request.episode) }
                }
            }
            .overlay {
                if models.isEmpty {
                    ContentUnavailableView("No Streaming Providers", systemImage: "play.tv",
                                           description: Text("Add one or turn one on in Settings ▸ Sources."))
                }
            }
            .navigationTitle(request.media.title.display(titleLanguage))
            .navigationSubtitle(request.media.isMovie ? "Movie" : "Episode \(request.episode)")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .close) { StreamPickerPresenter.shared.request = nil }
                }
            }
        }
        .onChange(of: dub, initial: true) { reload() }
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

private struct ProviderSection: View {
    @ObservedObject var model: StreamProviderModel
    let play: (StreamCandidate) -> Void
    @State private var isSearching = false
    @State private var query = ""

    var body: some View {
        Section {
            if let status = model.status { HStack(spacing: 8) { ProgressView(); Text(status).foregroundStyle(.secondary) } }
            if let problem = model.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            ForEach(Array(model.servers.enumerated()), id: \.offset) { _, server in
                ServerRow(name: server.name, state: server.state, candidate: candidate, play: play)
            }
            Menu {
                ForEach(model.results) { result in
                    Button { model.use(result) } label: {
                        if result.id == model.match?.id { Label(result.title, systemImage: "checkmark") } else { Text(result.title) }
                    }
                }
                Button("Search…", systemImage: "magnifyingglass") { isSearching = true }
            } label: {
                LabeledContent("Match") { Text(model.match?.title ?? "None").lineLimit(1) }
            }
        } header: {
            Text(model.provider.manifest.name)
        }
        .alert("Search \(model.provider.manifest.name)", isPresented: $isSearching) {
            TextField("Title", text: $query)
            Button("Search") { if !query.isEmpty { model.search(query) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func candidate(_ answer: StreamEpisodeServer, _ video: StreamVideoSource, _ name: String) -> StreamCandidate {
        StreamCandidate(providerId: model.provider.id, providerName: model.provider.manifest.name,
                        server: answer.server.isEmpty ? name : answer.server, headers: answer.headers,
                        video: video, dub: model.dub, fonts: answer.fonts)
    }
}

private struct ServerRow: View {
    let name: String
    let state: StreamProviderModel.ServerState
    let candidate: (StreamEpisodeServer, StreamVideoSource, String) -> StreamCandidate
    let play: (StreamCandidate) -> Void

    var body: some View {
        switch state {
        case .waiting: LabeledContent(name) { Text("Waiting").foregroundStyle(.secondary) }
        case .loading: LabeledContent(name) { ProgressView() }
        case .failed(let why): LabeledContent(name) { Text(why).lineLimit(2) }
        case .ready(let answer):
            VStack(alignment: .leading, spacing: 8) {
                Text(name)
                FlowLayout(spacing: 8) {
                    ForEach(Array(answer.videoSources.enumerated()), id: \.offset) { _, video in
                        Button(StreamMatcher.qualityLabel(of: video)) { play(candidate(answer, video, name)) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                }
            }
        }
    }
}
