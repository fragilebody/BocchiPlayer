//
//  SourcesSettingsTab.swift
//  BocchiPlayer
//
//  Settings ▸ Sources: the torrent-source extensions (Shiru's format) and how a torrent is picked.
//

import SwiftUI
import KitaCore

/// Like Safari's Extensions settings: the sources in a list of their own height, the selected
/// one's details and settings beside it, and how a torrent is picked below. The tab is sized to
/// its content; only the list and the details scroll, inside their box, when they hold a lot.
struct SourcesSettingsTab: View {
    @ObservedObject private var store = ExtensionStore.shared
    @ObservedObject private var settings = BocchiSettings.shared
    @State private var selection: String?
    @State private var message: String?
    @State private var isAddingSource = false

    private static let boxHeight: CGFloat = 250
    private static let listWidth: CGFloat = 200

    private var selected: InstalledSource? {
        store.sources.first { $0.id == selection } ?? store.sources.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                sourceList
                Divider()
                Group {
                    if let selected {
                        SourceDetail(source: selected, problem: store.problems[selected.id])
                            // Its own fields per source: a value typed for one is saved to that one.
                            .id(selected.id)
                    } else {
                        Text("BocchiPlayer finds torrents through sources you add, in the same format as Shiru's extensions. Click + to add one.")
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
                    if let id = selected?.id { store.remove(id); selection = nil }
                } label: { Image(systemName: "minus").frame(width: 14) }
                    .disabled(selected == nil)
                    .help("Remove the selected source")
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                Button("Check for Updates") {
                    Task {
                        let updated = await store.checkForUpdates()
                        message = updated.isEmpty ? "Everything is up to date." : "Updated \(updated.joined(separator: ", "))."
                    }
                }
                .disabled(store.sources.isEmpty)
            }
            .padding(.top, 8)

            Divider().padding(.vertical, 18)

            SettingsGrid {
                GridRow {
                    RowLabel("Picking a torrent")
                    Toggle("Play the best match automatically", isOn: $settings.autoSelectTorrent)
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
        List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
            ForEach(store.sources) { source in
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
                .tag(source.id)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: Self.listWidth)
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
                    SourceSettingsFields(source: source)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Adds a repository or folder of sources.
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
            Text("A Shiru extension repository or folder: gh:user/repo, npm:package, a link to its index.json, or a folder on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Address", text: $address, prompt: Text("gh:user/repo"))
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
                let count = try await store.add(address.trimmingCharacters(in: .whitespaces))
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
            if let icon, let image = Self.image(icon) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "shippingbox").resizable().scaledToFit().foregroundStyle(.secondary).padding(4)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 5))
    }

    /// A data: URL or bare base64.
    static func image(_ icon: String) -> NSImage? {
        let b64 = icon.range(of: "base64,").map { String(icon[$0.upperBound...]) } ?? icon
        return Data(base64Encoded: b64).flatMap(NSImage.init(data:))
    }
}

/// An extension's own settings, in the details beside the list.
private struct SourceSettingsFields: View {
    let source: InstalledSource
    @ObservedObject private var store = ExtensionStore.shared

    private var current: InstalledSource { store.sources.first { $0.id == source.id } ?? source }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(source.config.settings ?? []) { setting in
                field(setting)
                if let note = setting.description, setting.type != "toggle" {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func field(_ setting: SourceSetting) -> some View {
        let value = current.effectiveSettings[setting.key]
        switch setting.type {
        case "toggle":
            Toggle(setting.label, isOn: Binding(get: { value?.bool ?? false },
                                                set: { store.setSetting(.bool($0), key: setting.key, for: source.id) }))
                .help(setting.description ?? "")
        case "dropdown":
            Picker(setting.label, selection: Binding(get: { value?.string ?? "" },
                                                     set: { store.setSetting(.string($0), key: setting.key, for: source.id) })) {
                ForEach(setting.options ?? [], id: \.value) { Text($0.label).tag($0.value) }
            }
        case "multiselect":
            VStack(alignment: .leading) {
                Text(setting.label)
                ForEach(setting.options ?? [], id: \.value) { option in
                    Toggle(option.label, isOn: Binding(
                        get: { (value?.stringArray ?? []).contains(option.value) },
                        set: { on in
                            var list = value?.stringArray ?? []
                            if on { list.append(option.value) } else { list.removeAll { $0 == option.value } }
                            store.setSetting(.array(list.map(JSONValue.string)), key: setting.key, for: source.id)
                        }))
                    .toggleStyle(.checkbox)
                }
            }
        default:
            // Saved when editing ends: each save writes the source list and hands the settings to its code.
            CommittingText(value?.string ?? "", commit: { store.setSetting(.string($0), key: setting.key, for: source.id) }) { text in
                if setting.secret == true {
                    SecureField(setting.label, text: text, prompt: setting.placeholder.map(Text.init))
                } else {
                    TextField(setting.label, text: text, prompt: setting.placeholder.map(Text.init))
                }
            }
        }
    }
}
