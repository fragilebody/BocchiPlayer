//
//  StreamPicker.swift
//  BocchiPlayer
//
//  "Choose Stream…" on an anime's page: what each streaming provider has for an episode, server by
//  server, with the match each provider made (and a way to change it) and a Sub/Dub switch.
//

import SwiftUI
import KitaCore

struct StreamPickerSheet: View {
    let request: StreamPickerPresenter.Request
    @State private var dub: Bool
    @State private var models: [StreamProviderModel] = []

    init(request: StreamPickerPresenter.Request) {
        self.request = request
        _dub = State(initialValue: StreamResolver.shared.wantsDub(mediaId: request.media.id))
    }

    var body: some View {
        VStack(spacing: 0) {
            PickerSheetHeader(media: request.media, episode: request.episode) {
                Picker("Audio", selection: $dub) {
                    Text("Sub").tag(false)
                    Text("Dub").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Group {
                if models.isEmpty {
                    ContentUnavailableView("No Streaming Providers", systemImage: "play.tv",
                                           description: Text("Add one or turn one on in Settings ▸ Sources."))
                } else {
                    Form {
                        ForEach(models) { model in
                            StreamProviderSection(model: model) { candidate in
                                StreamPickerPresenter.shared.play(candidate, media: request.media, episode: request.episode)
                            }
                        }
                    }
                    .formStyle(.grouped)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, minHeight: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { StreamPickerPresenter.shared.request = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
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
        Section {
            if isSearching {
                HStack {
                    TextField("Search", text: $query, prompt: Text("Search \(model.provider.manifest.name)"))
                        .labelsHidden()
                        .onSubmit { if !query.isEmpty { model.search(query) } }
                    Button("Done") { isSearching = false }
                }
            }
            if let status = model.status {
                HStack(spacing: 8) {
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
        } header: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.provider.manifest.name)
                    if let match = model.match {
                        Text(match.title).font(.subheadline).fontWeight(.regular).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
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
        }
    }

    @ViewBuilder
    private func serverRow(_ name: String, _ state: StreamProviderModel.ServerState) -> some View {
        LabeledContent {
            switch state {
            case .waiting:
                Text("Waiting").foregroundStyle(.tertiary)
            case .loading:
                ProgressView().controlSize(.small)
            case .failed(let why):
                Text(why).lineLimit(2).help(why)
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
        } label: {
            Text(name).lineLimit(1)
        }
    }

    private func label(_ video: StreamVideoSource) -> String {
        let quality = video.quality.isEmpty ? (video.label ?? "Play") : video.quality
        return StreamMatcher.isHLS(video) || video.type == "mp4" ? quality : "\(quality) (\(video.type))"
    }
}
