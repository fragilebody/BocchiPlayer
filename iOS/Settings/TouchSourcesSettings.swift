//
//  TouchSourcesSettings.swift
//  BocchiPlayer (iOS)
//
//  Where episodes come from: the sources, their order and settings, and how a torrent is picked.
//

import SwiftUI
import KitaCore

struct TouchSourcesSettings: View {
    @ObservedObject private var store = ExtensionStore.shared
    @ObservedObject private var streams = StreamProviderStore.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var isAdding = false
    @State private var message: String?

    var body: some View {
        let torrents = TorrentSourceEntry.all(store, streams, order: settings.torrentSourceOrder)
        Form {
            Section {
                ForEach(torrents) { entry in
                    switch entry {
                    case .shiru(let source):
                        NavigationLink { ShiruSourcePage(id: source.id) } label: {
                            SourceLine(name: source.config.name, icon: source.config.icon, isOn: source.enabled, hasProblem: store.problems[source.id] != nil)
                        }
                    case .seanime(let provider): providerLink(provider)
                    }
                }
                .onMove { from, to in
                    var ids = torrents.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    settings.torrentSourceOrder = ids
                }
                .onDelete { for index in $0 { remove(torrents[index]) } }
                if torrents.isEmpty { Text("None").foregroundStyle(.secondary) }
            } header: { Text("Torrent Sources") } footer: {
                if torrents.count > 1 { Text("Hold and drag one up to prefer it.") }
            }
            Section("Streaming Providers") {
                ForEach(streams.streamingProviders) { providerLink($0) }
                    .onMove { streams.moveStreamingProviders(from: $0, to: $1) }
                    .onDelete { for id in $0.map({ streams.streamingProviders[$0].id }) { streams.remove(id) } }
                if streams.streamingProviders.isEmpty { Text("None").foregroundStyle(.secondary) }
            }
            Section {
                Button("Add Sources…") { isAdding = true }
                Button("Check for Updates") {
                    Task {
                        let updated = await store.checkForUpdates() + streams.checkForUpdates()
                        message = updated.isEmpty ? "Everything is up to date." : "Updated \(updated.joined(separator: ", "))."
                    }
                }
                .disabled(store.sources.isEmpty && streams.providers.isEmpty)
            } footer: { if let message { Text(message) } }
            Section {
                Picker("Play episodes from", selection: $settings.episodeSource) {
                    ForEach(EpisodeSource.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Play the best match by itself", isOn: $settings.autoSelectTorrent)
                Picker("Quality", selection: $settings.preferredResolution) {
                    Text("Any").tag("")
                    ForEach(["2160", "1080", "720", "540", "480"], id: \.self) { Text("\($0)p").tag($0) }
                }
                Picker("Audio", selection: $settings.preferredAudio) {
                    ForEach(TouchLanguages.codes, id: \.self) { Text(TorrentRanker.languageName($0)).tag($0) }
                }
                CommittingText(settings.preferredGroups, commit: { settings.preferredGroups = $0 }) { text in
                    TextField("Release groups", text: text, prompt: Text("SubsPlease, Erai-raws"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: { Text("Picking") } footer: {
                Text("Best goes by audio, seeders, quality and release group, then by the order of your sources. Release groups are in order, separated by commas.")
            }
        }
        .navigationTitle("Sources")
        .sheet(isPresented: $isAdding) {
            AddSourcePage { message = $0 == 1 ? "Added 1 source." : "Added \($0) sources." }
        }
    }

    private func providerLink(_ provider: InstalledStreamProvider) -> some View {
        NavigationLink { SeanimeProviderPage(id: provider.id) } label: {
            SourceLine(name: provider.manifest.name, icon: provider.manifest.icon, isOn: provider.enabled, hasProblem: streams.problems[provider.id] != nil)
        }
    }

    private func remove(_ entry: TorrentSourceEntry) {
        switch entry {
        case .shiru(let source): store.remove(source.id)
        case .seanime(let provider): streams.remove(provider.id)
        }
    }
}

private struct SourceLine: View {
    let name: String
    let icon: String?
    let isOn: Bool
    let hasProblem: Bool

    var body: some View {
        HStack(spacing: 12) {
            SourceIcon(icon: icon, size: 28)
            Text(name)
            Spacer(minLength: 0)
            if hasProblem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Has a problem") }
            if !isOn { Text("Off").foregroundStyle(.secondary) }
        }
    }
}

private struct ShiruSourcePage: View {
    let id: String
    @ObservedObject private var store = ExtensionStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let source = store.sources.first(where: { $0.id == id }) {
            Form {
                Section {
                    Toggle("Search this source", isOn: Binding(get: { source.enabled }, set: { store.setEnabled($0, id) }))
                    LabeledContent("Version", value: source.config.version)
                } footer: { SourceNotes(description: source.config.description, problem: store.problems[id]) }
                if let fields = source.config.settings, !fields.isEmpty {
                    Section("Settings") { SourceSettingsFields(source: source, fields: fields, store: store) }
                }
                Button("Remove", role: .destructive) { dismiss(); store.remove(id) }
            }
            .navigationTitle(source.config.name)
        }
    }
}

private struct SeanimeProviderPage: View {
    let id: String
    @ObservedObject private var streams = StreamProviderStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let provider = streams.providers.first(where: { $0.id == id }) {
            Form {
                Section {
                    Toggle(provider.isTorrentProvider ? "Search this provider" : "Stream from this provider",
                           isOn: Binding(get: { provider.enabled }, set: { streams.setEnabled($0, id) }))
                    LabeledContent("Version", value: provider.manifest.version)
                    if let author = provider.manifest.author, !author.isEmpty { LabeledContent("Author", value: author) }
                } footer: { SourceNotes(description: provider.manifest.description, problem: streams.problems[id]) }
                if !provider.fields.isEmpty {
                    Section("Settings") { SourceSettingsFields(provider: provider, streams: streams) }
                }
                Button("Remove", role: .destructive) { dismiss(); streams.remove(id) }
            }
            .navigationTitle(provider.manifest.name)
        }
    }
}

private struct SourceNotes: View {
    let description: String?
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let description, !description.isEmpty { Text(description) }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }
}

private struct AddSourcePage: View {
    let onAdded: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isAdding = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("gh:user/repo or https://…/manifest.json"), axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    PasteButton(payloadType: String.self) { if let pasted = $0.first { address = pasted } }
                        .buttonBorderShape(.capsule)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("A Shiru extension repository (gh:user/repo, npm:package, or a link to its index.json), or a link to a Seanime online-streaming or anime-torrent provider's manifest.json.")
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Add Sources")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .close) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding { ProgressView() } else { Button("Add", action: add).disabled(address.isEmpty) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        isAdding = true
        error = nil
        Task {
            defer { isAdding = false }
            do {
                onAdded(try await TorrentSourceEntry.add(address))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
