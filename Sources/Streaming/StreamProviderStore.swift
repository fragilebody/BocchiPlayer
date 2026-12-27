//
//  StreamProviderStore.swift
//  BocchiPlayer
//
//  The Seanime extensions the user added (Settings ▸ Sources): online-streaming providers and
//  anime-torrent providers. Each kind is kept in a file of its own (`stream-providers.json`,
//  `torrent-providers.json`), apart from the Shiru torrent sources' `extensions.json`, so an older
//  build sharing Application Support never meets entries it can't read (or takes a torrent provider
//  for a stream). Each provider's code is saved next to them, so it loads offline and isn't fetched
//  again every launch.
//

import SwiftUI
import Combine
import os
import KitaCore

nonisolated enum StreamProviderError: LocalizedError, Equatable {
    case badURL(String)
    case manifest(String)
    case wrongType(String, String)
    case noProviders
    case payload(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let url): return "\(url) is not a manifest address. Use a link to the extension's manifest.json."
        case .manifest(let why): return "The manifest could not be read: \(why)"
        case .wrongType(let name, let type):
            return "\(name) is a Seanime \(type) extension. BocchiPlayer runs Seanime's online-streaming and anime-torrent providers only."
        case .noProviders: return "That address lists no Seanime online-streaming or anime-torrent providers."
        case .payload(let why): return "The provider's code could not be downloaded: \(why)"
        }
    }
}

@MainActor
final class StreamProviderStore: ObservableObject {
    static let shared = StreamProviderStore()

    @Published private(set) var providers: [InstalledStreamProvider] = []
    /// Why a provider could not be loaded or answered, by id.
    @Published var problems: [String: String] = [:]

    private let folder: URL?
    /// A list was there and couldn't be read: that one is missing doesn't mean the user removed it.
    private(set) var hasLostTrack = false

    init(folder: URL? = StreamProviderStore.defaultFolder) {
        self.folder = folder
        for file in [listFile, torrentListFile].compactMap({ $0 }) {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            do {
                let saved = try JSONDecoder().decode([InstalledStreamProvider].self, from: Data(contentsOf: file))
                providers += saved.filter { provider in !providers.contains { $0.id == provider.id } }
            } catch {
                hasLostTrack = true
                Log.network.error("Stream providers couldn't be read: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated static var defaultFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
    }

    /// The online-streaming providers.
    private var listFile: URL? { folder?.appendingPathComponent("stream-providers.json") }
    /// The anime-torrent providers.
    private var torrentListFile: URL? { folder?.appendingPathComponent("torrent-providers.json") }
    private var codeFolder: URL? { folder?.appendingPathComponent("StreamProviders", isDirectory: true) }

    var streamingProviders: [InstalledStreamProvider] { providers.filter { !$0.isTorrentProvider } }
    var torrentProviders: [InstalledStreamProvider] { providers.filter(\.isTorrentProvider) }
    var enabledStreamingProviders: [InstalledStreamProvider] { streamingProviders.filter(\.enabled) }
    var enabledTorrentProviders: [InstalledStreamProvider] { torrentProviders.filter(\.enabled) }

    func provider(_ id: String) -> InstalledStreamProvider? { providers.first { $0.id == id } }

    /// Where a provider's code is kept.
    func codeFile(for provider: InstalledStreamProvider) -> URL? {
        let safe = provider.id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return codeFolder?.appendingPathComponent(String(safe) + (provider.manifest.isTypeScript ? ".ts" : ".js"))
    }

    func code(for provider: InstalledStreamProvider) -> String? {
        codeFile(for: provider).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    // MARK: - Adding and removing

    /// Adds the providers at `address` when it is a Seanime manifest (or a list of them). Nil when it
    /// isn't one, so the caller can try it as a Shiru source list.
    func addIfSeanime(_ address: String) async throws -> Int? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // Shiru's own address forms.
        if trimmed.hasPrefix("gh:") || trimmed.hasPrefix("npm:") { return nil }
        guard let url = Self.manifestURL(trimmed) else { return nil }
        guard let data = try? await Self.fetch(url) else { return nil }
        guard let manifests = Self.manifests(in: data) else { return nil }
        return try await add(manifests, from: trimmed)
    }

    /// Adds the providers at `address`, which must be a Seanime manifest or a list of them, or only the one with
    /// the id `only`.
    @discardableResult
    func add(_ address: String, only: String? = nil) async throws -> Int {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.manifestURL(trimmed) else { throw StreamProviderError.badURL(trimmed) }
        let data: Data
        do { data = try await Self.fetch(url) } catch { throw StreamProviderError.manifest(error.localizedDescription) }
        guard let manifests = Self.manifests(in: data) else { throw StreamProviderError.noProviders }
        return try await add(manifests.filter { only == nil || $0.id == only }, from: trimmed)
    }

    private func add(_ manifests: [SeanimeManifest], from address: String) async throws -> Int {
        let supported = try Self.supported(manifests)
        // All the code first: a download that fails adds nothing, rather than part of the list.
        var codes: [String] = []
        for manifest in supported { codes.append(try await Self.payload(of: manifest, manifestAddress: address)) }
        for (manifest, code) in zip(supported, codes) { install(manifest, code: code, from: address) }
        save()
        return supported.count
    }

    /// The manifests of a kind BocchiPlayer runs (online-streaming and anime-torrent providers).
    /// Throws when there are none, naming the first other kind found.
    nonisolated static func supported(_ manifests: [SeanimeManifest]) throws -> [SeanimeManifest] {
        let supported = manifests.filter { SeanimeManifest.supportedTypes.contains($0.type) }
        if supported.isEmpty {
            if let other = manifests.first { throw StreamProviderError.wrongType(other.name, other.type) }
            throw StreamProviderError.noProviders
        }
        return supported
    }

    private func install(_ manifest: SeanimeManifest, code: String, from address: String) {
        var stored = manifest
        stored.payload = nil
        let existing = provider(manifest.id)
        let installed = InstalledStreamProvider(manifest: stored, manifestURL: address,
                                                enabled: existing?.enabled ?? true, values: existing?.values ?? [:])
        if let index = providers.firstIndex(where: { $0.id == manifest.id }) {
            providers[index] = installed
        } else {
            providers.append(installed)
        }
        if let folder = codeFolder, let file = codeFile(for: installed) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // A TypeScript provider updated to JavaScript (or back) leaves no stale copy behind.
            for ext in ["ts", "js"] {
                let other = file.deletingPathExtension().appendingPathExtension(ext)
                if other != file { try? FileManager.default.removeItem(at: other) }
            }
            try? Data(code.utf8).write(to: file, options: .atomic)
        }
        problems[manifest.id] = nil
        SeanimeRuntime.shared.unload(manifest.id)
    }

    func remove(_ id: String) {
        if let provider = provider(id), let file = codeFile(for: provider) { try? FileManager.default.removeItem(at: file) }
        providers.removeAll { $0.id == id }
        problems[id] = nil
        SeanimeRuntime.shared.unload(id)
        save()
    }

    func setEnabled(_ enabled: Bool, _ id: String) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[index].enabled = enabled
        save()
    }

    /// Puts the streaming providers in another order: the first is tried first.
    func moveStreamingProviders(from offsets: IndexSet, to target: Int) {
        var streaming = streamingProviders
        streaming.move(fromOffsets: offsets, toOffset: target)
        providers = streaming + torrentProviders
        save()
    }

    /// Puts the streaming providers in the order of `ids`; others keep theirs, at the end.
    func orderStreamingProviders(by ids: [String]) {
        let ordered = TorrentSources.sorted(streamingProviders, by: ids) { $0.id }
        guard ordered.map(\.id) != streamingProviders.map(\.id) else { return }
        providers = ordered + torrentProviders
        save()
    }

    /// Sets a provider up as it is on another device.
    func configure(_ id: String, enabled: Bool, values: [String: String]) {
        guard let index = providers.firstIndex(where: { $0.id == id }),
              providers[index].enabled != enabled || providers[index].values != values else { return }
        providers[index].enabled = enabled
        providers[index].values = values
        save()
        SeanimeRuntime.shared.unload(id)
    }

    /// Saves a setting's value; the provider is made again with it before its next answer.
    func setValue(_ value: String?, key: String, for id: String) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[index].values[key] = value
        save()
        SeanimeRuntime.shared.unload(id)
    }

    /// Fetches each manifest again and takes newer versions. Returns the names updated.
    func checkForUpdates() async -> [String] {
        var updated: [String] = []
        for provider in providers {
            let address = provider.manifest.manifestURI.flatMap { $0.isEmpty ? nil : $0 } ?? provider.manifestURL
            guard let url = Self.manifestURL(address), let data = try? await Self.fetch(url),
                  let manifest = Self.manifests(in: data)?.first(where: { $0.id == provider.id }),
                  ExtensionStore.isNewer(manifest.version, than: provider.manifest.version),
                  let code = try? await Self.payload(of: manifest, manifestAddress: address),
                  // Removed meanwhile: installing would bring it back.
                  self.provider(provider.id) != nil else { continue }
            install(manifest, code: code, from: provider.manifestURL)
            updated.append(manifest.name)
        }
        if !updated.isEmpty { save() }
        return updated
    }

    /// Each kind to its own file. A file with nothing left in it is removed.
    private func save() {
        for (file, list) in [(listFile, streamingProviders), (torrentListFile, torrentProviders)] {
            guard let file else { continue }
            if list.isEmpty, !FileManager.default.fileExists(atPath: file.path) { continue }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try? JSONEncoder().encode(list)
            try? data?.write(to: file, options: .atomic)
        }
    }

    // MARK: - Manifests

    /// A web address, or a file on this Mac (a path, `~/…` or `file://`).
    nonisolated static func manifestURL(_ address: String) -> URL? {
        if address.hasPrefix("http://") || address.hasPrefix("https://") { return URL(string: address) }
        let path = address.hasPrefix("file://") ? URL(string: address)?.path ?? "" : (address as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    nonisolated static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw StreamProviderError.manifest("the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }

    /// The manifests in a document: one manifest object, or a list of them. Nil when it is neither
    /// (a Shiru source list, for example).
    nonisolated static func manifests(in data: Data) -> [SeanimeManifest]? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        let objects: [[String: JSONValue]]
        switch json {
        case .object(let object): objects = [object]
        case .array(let entries): objects = entries.compactMap { if case .object(let o) = $0 { return o }; return nil }
        default: return nil
        }
        let found = objects.filter(SeanimeManifest.looksLikeManifest).compactMap { object -> SeanimeManifest? in
            guard let data = try? JSONEncoder().encode(JSONValue.object(object)) else { return nil }
            return try? JSONDecoder().decode(SeanimeManifest.self, from: data)
        }
        return found.isEmpty ? nil : found
    }

    /// The provider's code: inline, or downloaded from `payloadURI` (absolute, or next to the manifest).
    nonisolated static func payload(of manifest: SeanimeManifest, manifestAddress: String) async throws -> String {
        if let inline = manifest.payload, !inline.isEmpty { return inline }
        guard let location = manifest.payloadURI, !location.isEmpty else {
            throw StreamProviderError.payload("the manifest names no code")
        }
        let base = manifestURL(manifestAddress)
        guard let url = URL(string: location, relativeTo: location.contains("://") ? nil : base)?.absoluteURL else {
            throw StreamProviderError.payload("\(location) is not an address")
        }
        // A manifest from the web never points at files on this Mac.
        if url.isFileURL, base?.isFileURL != true { throw StreamProviderError.payload("\(location) is a local file") }
        do {
            let data: Data
            if url.isFileURL {
                data = try Data(contentsOf: url)
            } else {
                let (body, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                                                                         timeoutInterval: 30))
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw StreamProviderError.payload("the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                }
                data = body
            }
            guard let code = String(data: data, encoding: .utf8), !code.isEmpty else { throw StreamProviderError.payload("it is empty") }
            return code
        } catch let error as StreamProviderError {
            throw error
        } catch {
            throw StreamProviderError.payload(error.localizedDescription)
        }
    }
}
