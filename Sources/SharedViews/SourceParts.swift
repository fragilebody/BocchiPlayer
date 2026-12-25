//
//  SourceParts.swift
//  BocchiPlayer
//
//  The sources in Settings: their icons, their own settings, and adding one.
//

import SwiftUI
import KitaCore

struct SourceIcon: View {
    let icon: String?
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let icon, let web = Self.webRequest(icon, size: size) {
                CachedImage(web) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() } else { placeholder }
                }
            } else if let icon, let image = Self.image(icon) {
                Image(platformImage: image).resizable().scaledToFit()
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
    static func image(_ icon: String) -> PlatformImage? {
        let b64 = icon.range(of: "base64,").map { String(icon[$0.upperBound...]) } ?? icon
        return Data(base64Encoded: b64).flatMap(PlatformImage.init(data:))
    }
}

private extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// An extension's own settings, one below the other in what holds them.
struct SourceSettingsFields: View {
    let settings: [SourceSetting]
    let value: (String) -> JSONValue?
    let set: (JSONValue, String) -> Void

    var body: some View {
        ForEach(settings) { setting in
            VStack(alignment: .leading, spacing: 8) {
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
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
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

extension SourceSettingsFields {
    init(source: InstalledSource, fields: [SourceSetting], store: ExtensionStore) {
        self.init(settings: fields,
                  value: { key in store.sources.first { $0.id == source.id }?.effectiveSettings[key] },
                  set: { value, key in store.setSetting(value, key: key, for: source.id) })
    }

    init(provider: InstalledStreamProvider, streams: StreamProviderStore) {
        self.init(settings: provider.fields.map(\.sourceSetting),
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

/// A torrent source of either format. Identified by what its results carry: a Shiru source and a Seanime
/// provider can share an id (both AnimeTosho ones are "animetosho-new"), and the same id twice in a list
/// draws one row twice.
enum TorrentSourceEntry: Identifiable {
    case shiru(InstalledSource), seanime(InstalledStreamProvider)

    var id: String {
        switch self {
        case .shiru(let source): ShiruTorrentSource(source: source).id
        case .seanime(let provider): SeanimeTorrentSource(provider: provider).id
        }
    }

    /// Those installed, in the user's order.
    static func all(_ store: ExtensionStore, _ streams: StreamProviderStore, order: [String]) -> [TorrentSourceEntry] {
        TorrentSources.sorted(store.sources.map(TorrentSourceEntry.shiru) + streams.torrentProviders.map(TorrentSourceEntry.seanime),
                              by: order) { $0.id }
    }

    /// Adds what is at `address`: a list of Shiru sources, or a Seanime provider.
    /// - Returns: How many were added.
    static func add(_ address: String) async throws -> Int {
        let store = ExtensionStore.shared, streams = StreamProviderStore.shared
        let address = address.trimmingCharacters(in: .whitespaces)
        if let count = try await streams.addIfSeanime(address) {
            // Made once now, so a provider that doesn't load shows why in the list.
            for provider in streams.providers {
                if provider.isTorrentProvider {
                    _ = try? await SeanimeRuntime.shared.torrentSettings(for: provider)
                } else {
                    _ = try? await SeanimeRuntime.shared.settings(for: provider)
                }
            }
            return count
        }
        let count = try await store.add(address)
        for source in store.sources { try? await ExtensionRuntime.shared.ensureLoaded(source) }
        return count
    }
}
