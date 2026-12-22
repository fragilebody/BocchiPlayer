//
//  SourcesSettingsTab.swift
//  BocchiPlayer
//
//  Settings ▸ Sources: the torrent sources (Shiru's extensions and Seanime's anime-torrent
//  providers), the online-streaming providers (Seanime's), and how an episode's video is picked.
//

import SwiftUI
import KitaCore

/// Like Safari's Extensions settings: the sources in a list of their own height, the selected
/// one's details and settings beside it, and how a torrent is picked below. The tab is sized to
/// its content; only the list and the details scroll, inside their box, when they hold a lot.
struct SourcesSettingsTab: View {
    @ObservedObject private var store = ExtensionStore.shared
    @ObservedObject private var streams = StreamProviderStore.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var selection: String?
    @State private var message: String?
    @State private var isAddingSource = false

    private static let boxHeight: CGFloat = 250
    private static let listWidth: CGFloat = 200

    /// List tags: "t:<id>" for a Shiru torrent source, "s:<id>" for a Seanime provider of either kind.
    private var selectedTag: String? {
        if let selection, selectedSource(selection) != nil || selectedProvider(selection) != nil { return selection }
        if let first = store.sources.first { return "t:" + first.id }
        return streams.providers.first.map { "s:" + $0.id }
    }

    private func selectedSource(_ tag: String?) -> InstalledSource? {
        guard let tag, tag.hasPrefix("t:") else { return nil }
        return store.sources.first { $0.id == tag.dropFirst(2) }
    }

    private func selectedProvider(_ tag: String?) -> InstalledStreamProvider? {
        guard let tag, tag.hasPrefix("s:") else { return nil }
        return streams.providers.first { $0.id == tag.dropFirst(2) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                sourceList
                Divider()
                Group {
                    if let selected = selectedSource(selectedTag) {
                        SourceDetail(source: selected, problem: store.problems[selected.id])
                            // Its own fields per source: a value typed for one is saved to that one.
                            .id("t:" + selected.id)
                    } else if let provider = selectedProvider(selectedTag) {
                        StreamProviderDetail(provider: provider, problem: streams.problems[provider.id])
                            .id("s:" + provider.id)
                    } else {
                        Text("BocchiPlayer finds torrents through sources you add, Shiru's extensions or Seanime's anime-torrent providers, and streams through Seanime's online-streaming providers. Click + to add one.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(24)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: Self.boxHeight)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))

            HStack(spacing: 8) {
                Button { isAddingSource = true } label: { Image(systemName: "plus").frame(width: 14) }
                    .help("Add sources")
                Button {
                    if let source = selectedSource(selectedTag) { store.remove(source.id) }
                    if let provider = selectedProvider(selectedTag) { streams.remove(provider.id) }
                    selection = nil
                } label: { Image(systemName: "minus").frame(width: 14) }
                    .disabled(selectedTag == nil)
                    .help("Remove the selected source")
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                Button("Check for Updates") {
                    Task {
                        let updated = await store.checkForUpdates() + streams.checkForUpdates()
                        message = updated.isEmpty ? "Everything is up to date." : "Updated \(updated.joined(separator: ", "))."
                    }
                }
                .disabled(store.sources.isEmpty && streams.providers.isEmpty)
            }
            .padding(.top, 8)

            Divider().padding(.vertical, 18)

            SettingsGrid {
                GridRow {
                    RowLabel("Play episodes from")
                    Picker("Play episodes from", selection: $settings.episodeSource) {
                        ForEach(EpisodeSource.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    RowLabel()
                    Note("An anime you stream keeps streaming, and one you pick a torrent for keeps using torrents. Online streams follow the Quality and Audio choices below: Japanese audio plays subbed.")
                }
                GridRow {
                    RowLabel("Picking a torrent")
                    Toggle("Play the best match automatically", isOn: $settings.autoSelectTorrent)
                }
                GridRow {
                    RowLabel()
                    Note("Best goes by audio, seeders, quality and release group, then by the order of your sources. Drag a source up to prefer it. Streaming providers are tried from the top.")
                }
                GridRow {
                    RowLabel("Quality")
                    Picker("Quality", selection: $settings.preferredResolution) {
                        Text("Any").tag("")
                        ForEach(["2160", "1080", "720", "540", "480"], id: \.self) { Text("\($0)p").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    RowLabel("Audio")
                    Picker("Audio", selection: $settings.preferredAudio) {
                        ForEach(["jpn", "eng", "spa", "por", "fre", "ger", "ita", "rus", "chi", "kor"], id: \.self) { code in
                            Text(TorrentRanker.languageName(code)).tag(code)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    RowLabel("Release groups")
                    CommittingText(settings.preferredGroups, commit: { settings.preferredGroups = $0 }) { text in
                        TextField("Release groups", text: text, prompt: Text("SubsPlease, Erai-raws"))
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }
                GridRow {
                    RowLabel()
                    Note("Preferred groups, in order, separated by commas.")
                }
            }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isAddingSource) {
            AddSourceSheet { count in
                message = count == 1 ? "Added 1 source." : "Added \(count) sources."
            }
        }
    }

    private var sourceList: some View {
        List(selection: Binding(get: { selectedTag }, set: { selection = $0 })) {
            Section("Torrent sources") {
                ForEach(torrentRows) { row in
                    switch row {
                    case .shiru(let source): sourceRow(source)
                    case .seanime(let provider): providerRow(provider, help: provider.enabled ? "Searched" : "Not searched", format: "Seanime")
                    }
                }
                .onMove { offsets, target in
                    var rows = torrentRows
                    rows.move(fromOffsets: offsets, toOffset: target)
                    settings.torrentSourceOrder = rows.map(\.id)
                }
            }
            Section("Streaming providers") {
                ForEach(streams.streamingProviders, id: \.listTag) { providerRow($0, help: $0.enabled ? "Used" : "Not used") }
                    .onMove { streams.moveStreamingProviders(from: $0, to: $1) }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: Self.listWidth)
    }

    /// A torrent source of either format. Identified by what its results carry: a Shiru source and a Seanime
    /// provider can share an id (both AnimeTosho ones are "animetosho-new"), and the same id twice in a list
    /// draws one row twice.
    private enum TorrentRow: Identifiable {
        case shiru(InstalledSource), seanime(InstalledStreamProvider)

        @MainActor var id: String {
            switch self {
            case .shiru(let source): ShiruTorrentSource(source: source).id
            case .seanime(let provider): SeanimeTorrentSource(provider: provider).id
            }
        }
    }

    private var torrentRows: [TorrentRow] {
        TorrentSources.sorted(store.sources.map(TorrentRow.shiru) + streams.torrentProviders.map(TorrentRow.seanime),
                              by: settings.torrentSourceOrder) { $0.id }
    }

    private func sourceRow(_ source: InstalledSource) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { source.enabled }, set: { store.setEnabled($0, source.id) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .help(source.enabled ? "Searched" : "Not searched")
            SourceIcon(icon: source.config.icon, size: 20)
            Text(source.config.name).lineLimit(1)
            Spacer(minLength: 0)
            if store.problems[source.id] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .tag(source.listTag)
    }

    /// A Seanime provider of either kind.
    /// `format` tells it apart from Shiru sources listed with it (a site can have both).
    private func providerRow(_ provider: InstalledStreamProvider, help: String, format: String? = nil) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { provider.enabled }, set: { streams.setEnabled($0, provider.id) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .help(help)
            SourceIcon(icon: provider.manifest.icon, size: 20)
            Text(provider.manifest.name).lineLimit(1)
            Spacer(minLength: 0)
            if let format {
                Text(format).font(.caption2).foregroundStyle(.secondary).fixedSize()
            }
            if streams.problems[provider.id] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .tag(provider.listTag)
    }
}

/// The selected source: what it is, whether it's searched, and its own settings.
private struct SourceDetail: View {
    let source: InstalledSource
    let problem: String?
    @ObservedObject private var store = ExtensionStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    SourceIcon(icon: source.config.icon, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(source.config.name).font(.headline)
                            if source.config.nsfw == true { Text("NSFW").font(.caption2.bold()).foregroundStyle(.red) }
                            if source.config.unregulated == true {
                                Image(systemName: "exclamationmark.shield").foregroundStyle(.orange)
                                    .help("Anyone can upload to this source without an account.")
                            }
                        }
                        Text("Version \(source.config.version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Search this source", isOn: Binding(get: { source.enabled }, set: { store.setEnabled($0, source.id) }))
                if let description = source.config.description {
                    Text(description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let fields = source.config.settings, !fields.isEmpty {
                    Divider()
                    SourceSettingsFields(settings: fields,
                                         value: { key in store.sources.first { $0.id == source.id }?.effectiveSettings[key] },
                                         set: { value, key in store.setSetting(value, key: key, for: source.id) })
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The selected streaming provider: what it is, whether it's used, and its own settings.
private struct StreamProviderDetail: View {
    let provider: InstalledStreamProvider
    let problem: String?
    @ObservedObject private var streams = StreamProviderStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    SourceIcon(icon: provider.manifest.icon, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.manifest.name).font(.headline)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(provider.isTorrentProvider ? "Search for torrents with this provider" : "Stream from this provider", isOn: Binding(get: { provider.enabled }, set: { streams.setEnabled($0, provider.id) }))
                if let description = provider.manifest.description, !description.isEmpty {
                    Text(description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let website = provider.manifest.website.flatMap(URL.init(string:)), website.scheme?.hasPrefix("http") == true {
                    Link(website.host ?? website.absoluteString, destination: website).font(.callout)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !provider.fields.isEmpty {
                    Divider()
                    SourceSettingsFields(settings: provider.fields.map(\.sourceSetting),
                                         value: { key in
                                             guard let current = streams.provider(provider.id) else { return nil }
                                             let raw = current.effectiveValues[key]
                                             let type = current.fields.first { $0.name == key }?.type
                                             return raw.map { type == "switch" ? .bool($0 == "true") : .string($0) }
                                         },
                                         set: { value, key in
                                             let text: String?
                                             switch value {
                                             case .bool(let on): text = on ? "true" : "false"
                                             case .string(let string): text = string
                                             default: text = nil
                                             }
                                             streams.setValue(text, key: key, for: provider.id)
                                         })
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var subtitle: String {
        var parts = [provider.isTorrentProvider ? "Seanime torrent provider" : "Seanime streaming provider",
                     "Version \(provider.manifest.version)"]
        if let author = provider.manifest.author, !author.isEmpty { parts.append("by \(author)") }
        if let lang = provider.manifest.lang, !lang.isEmpty, lang != "multi" { parts.append(lang.uppercased()) }
        return parts.joined(separator: " · ")
    }
}

/// Adds a repository or folder of Shiru sources, or Seanime online-streaming or anime-torrent provider manifests.
private struct AddSourceSheet: View {
    let onAdded: (Int) -> Void
    @ObservedObject private var store = ExtensionStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isAdding = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Sources").font(.headline)
            Text("A Shiru extension repository or folder (gh:user/repo, npm:package, a link to its index.json, or a folder on this Mac), or a link to a Seanime online-streaming or anime-torrent provider's manifest.json.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Address", text: $address, prompt: Text("gh:user/repo or https://…/manifest.json"))
                .labelsHidden()
                .onSubmit(add)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isAdding { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add", action: add).keyboardShortcut(.defaultAction).disabled(address.isEmpty || isAdding)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func add() {
        guard !address.isEmpty, !isAdding else { return }
        isAdding = true
        error = nil
        Task {
            defer { isAdding = false }
            do {
                let trimmed = address.trimmingCharacters(in: .whitespaces)
                if let count = try await StreamProviderStore.shared.addIfSeanime(trimmed) {
                    // Made once now, so a provider that doesn't load shows why in the list.
                    for provider in StreamProviderStore.shared.providers {
                        if provider.isTorrentProvider {
                            _ = try? await SeanimeRuntime.shared.torrentSettings(for: provider)
                        } else {
                            _ = try? await SeanimeRuntime.shared.settings(for: provider)
                        }
                    }
                    onAdded(count)
                    dismiss()
                    return
                }
                let count = try await store.add(trimmed)
                for source in store.sources { try? await ExtensionRuntime.shared.ensureLoaded(source) }
                onAdded(count)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct SourceIcon: View {
    let icon: String?
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let icon, let web = Self.webRequest(icon, size: size) {
                CachedImage(web) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() } else { placeholder }
                }
            } else if let icon, let image = Self.image(icon) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 5))
    }

    private var placeholder: some View {
        Image(systemName: "shippingbox").resizable().scaledToFit().foregroundStyle(.secondary).padding(4)
    }

    /// Seanime's icons are web addresses.
    static func webRequest(_ icon: String, size: CGFloat) -> ArtworkRequest? {
        guard icon.hasPrefix("http://") || icon.hasPrefix("https://"), let url = URL(string: icon) else { return nil }
        return ArtworkRequest(account: "extensions", ownerId: icon, kind: "icon", tag: icon, width: Int(size * 2), url: url)
    }

    /// A data: URL or bare base64.
    static func image(_ icon: String) -> NSImage? {
        let b64 = icon.range(of: "base64,").map { String(icon[$0.upperBound...]) } ?? icon
        return Data(base64Encoded: b64).flatMap(NSImage.init(data:))
    }
}

/// An extension's own settings, in the details beside the list.
private struct SourceSettingsFields: View {
    let settings: [SourceSetting]
    let value: (String) -> JSONValue?
    let set: (JSONValue, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(settings) { setting in
                field(setting)
                if let note = setting.description, setting.type != "toggle" {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func field(_ setting: SourceSetting) -> some View {
        let current = value(setting.key)
        switch setting.type {
        case "toggle":
            Toggle(setting.label, isOn: Binding(get: { current?.bool ?? false }, set: { set(.bool($0), setting.key) }))
                .help(setting.description ?? "")
        case "dropdown":
            Picker(setting.label, selection: Binding(get: { current?.string ?? "" }, set: { set(.string($0), setting.key) })) {
                ForEach(setting.options ?? [], id: \.value) { Text($0.label).tag($0.value) }
            }
        case "multiselect":
            VStack(alignment: .leading) {
                Text(setting.label)
                ForEach(setting.options ?? [], id: \.value) { option in
                    Toggle(option.label, isOn: Binding(
                        get: { (current?.stringArray ?? []).contains(option.value) },
                        set: { on in
                            var list = current?.stringArray ?? []
                            if on { list.append(option.value) } else { list.removeAll { $0 == option.value } }
                            set(.array(list.map(JSONValue.string)), setting.key)
                        }))
                    .toggleStyle(.checkbox)
                }
            }
        default:
            // Saved when editing ends: each save writes the list and hands the settings to the code.
            CommittingText(current?.string ?? "", commit: { set(.string($0), setting.key) }) { text in
                if setting.secret == true {
                    SecureField(setting.label, text: text, prompt: setting.placeholder.map(Text.init))
                } else {
                    TextField(setting.label, text: text, prompt: setting.placeholder.map(Text.init))
                }
            }
        }
    }
}

private extension InstalledSource {
    var listTag: String { "t:" + id }
}

private extension InstalledStreamProvider {
    var listTag: String { "s:" + id }
}
