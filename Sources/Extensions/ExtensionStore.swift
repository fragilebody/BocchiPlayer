//
//  ExtensionStore.swift
//  BocchiPlayer
//
//  The torrent sources the user added (Settings ▸ Sources), as Shiru's extension manager keeps them
//  (common/modules/extensions/manager.js): a manifest URL (`https://…/index.json`,
//  `gh:user/repo/path`, `npm:package`, a local folder) lists one or more sources, or other manifests.
//

import Foundation
import Combine
import os
import KitaCore

nonisolated enum ExtensionError: LocalizedError, Equatable {
    case badURL(String)
    case manifest(String)
    case noSources
    case failedToLoad(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .badURL(let url): return "\(url) is not a source address. Use https://…, gh:user/repo or npm:package."
        case .manifest(let why): return "The source list could not be read: \(why)"
        case .noSources: return "That address lists no torrent sources."
        case .failedToLoad(let why): return why
        case .timedOut: return "The source took too long to answer."
        }
    }
}

@MainActor
final class ExtensionStore: ObservableObject {
    static let shared = ExtensionStore()

    @Published private(set) var sources: [InstalledSource] = []
    /// Why a source could not be loaded, by id.
    @Published var problems: [String: String] = [:]

    private let file: URL?
    /// The list was there and couldn't be read: that it is empty doesn't mean the user removed them.
    private(set) var hasLostTrack = false

    init(file: URL? = ExtensionStore.defaultFile) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            sources = try JSONDecoder().decode([InstalledSource].self, from: Data(contentsOf: file))
        } catch {
            hasLostTrack = true
            Log.network.error("The sources couldn't be read: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated static var defaultFile: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("extensions.json")
    }

    var enabledSources: [InstalledSource] {
        sources.filter { $0.enabled && ($0.config.nsfw != true || BocchiSettings.showAdult) && ($0.config.type ?? "torrent") == "torrent" }
    }

    /// The folders on this Mac a source's modules may be read from: its manifest's folder and its
    /// code's, when it was added from disk. None for a source from the web.
    nonisolated static func localFolders(of source: InstalledSource) -> [URL] {
        var folders: [URL] = []
        if isLocal(source.manifestURL), let manifest = manifestFetchURL(source.manifestURL), manifest.isFileURL {
            folders.append(manifest.deletingLastPathComponent())
        }
        for code in source.codeURLs {
            if let url = URL(string: code), url.isFileURL { folders.append(url.deletingLastPathComponent()) }
        }
        return folders
    }

    /// `file`, with `..` and symbolic links resolved, is somewhere below one of `folders`.
    nonisolated static func isInside(_ file: URL, folders: [URL]) -> Bool {
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        return folders.contains { folder in
            let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
            return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }

    /// An address on this Mac rather than on the web.
    nonisolated static func isLocal(_ address: String) -> Bool {
        !["http://", "https://", "gh:", "npm:"].contains(where: address.hasPrefix)
    }

    // MARK: - Adding and removing

    /// Adds every source the manifest at `address` lists, or only the one with the id `only`. Returns how many
    /// were added or updated.
    @discardableResult
    func add(_ address: String, only: String? = nil) async throws -> Int {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let configs = try await Self.loadManifest(trimmed, depth: 0).filter { only == nil || $0.0.id == only }
        guard !configs.isEmpty else { throw ExtensionError.noSources }
        for (config, manifestURL) in configs {
            let installed = InstalledSource(config: config, manifestURL: manifestURL,
                                            codeURLs: config.main.values.compactMap { Self.codeURL($0, manifest: manifestURL) },
                                            enabled: sources.first { $0.id == config.id }?.enabled ?? true,
                                            settings: sources.first { $0.id == config.id }?.settings ?? [:])
            if let index = sources.firstIndex(where: { $0.id == config.id }) {
                sources[index] = installed
            } else {
                sources.append(installed)
            }
            ExtensionRuntime.shared.unload(config.id)
        }
        save()
        return configs.count
    }

    #if DEBUG
    /// As if it had been added, without fetching anything.
    func insertForTesting(_ source: InstalledSource) { sources.append(source) }
    #endif

    func remove(_ id: String) {
        sources.removeAll { $0.id == id }
        ExtensionRuntime.shared.unload(id)
        problems[id] = nil
        save()
    }

    func setEnabled(_ enabled: Bool, _ id: String) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].enabled = enabled
        save()
    }

    /// Sets a source up as it is on another device.
    func configure(_ id: String, enabled: Bool, settings: [String: JSONValue]) {
        guard let index = sources.firstIndex(where: { $0.id == id }),
              sources[index].enabled != enabled || sources[index].settings != settings else { return }
        sources[index].enabled = enabled
        sources[index].settings = settings
        save()
        ExtensionRuntime.shared.updateSettings(sources[index])
    }

    func setSetting(_ value: JSONValue?, key: String, for id: String) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].settings[key] = value
        save()
        ExtensionRuntime.shared.updateSettings(sources[index])
    }

    /// Fetches each manifest again and takes newer versions.
    func checkForUpdates() async -> [String] {
        var updated: [String] = []
        for manifest in Set(sources.map(\.manifestURL)) {
            guard let configs = try? await Self.loadManifest(manifest, depth: 0) else { continue }
            for (config, manifestURL) in configs {
                guard let index = sources.firstIndex(where: { $0.id == config.id }),
                      Self.isNewer(config.version, than: sources[index].config.version) else { continue }
                sources[index].config = config
                sources[index].manifestURL = manifestURL
                sources[index].codeURLs = config.main.values.compactMap { Self.codeURL($0, manifest: manifestURL) }
                ExtensionRuntime.shared.unload(config.id)
                updated.append(config.name)
            }
        }
        if !updated.isEmpty { save() }
        return updated
    }

    private func save() {
        guard let file else { return }
        let data = try? JSONEncoder().encode(sources)
        try? data?.write(to: file, options: .atomic)
    }

    // MARK: - Manifests

    /// The sources a manifest lists, each with the manifest it was found in (a repository's entries
    /// point at manifests of their own).
    nonisolated static func loadManifest(_ address: String, depth: Int) async throws -> [(SourceConfig, String)] {
        guard depth < 3 else { return [] }
        guard let url = manifestFetchURL(address) else { throw ExtensionError.badURL(address) }
        let data: Data
        if url.isFileURL {
            do { data = try Data(contentsOf: url) } catch { throw ExtensionError.manifest(error.localizedDescription) }
        } else {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (body, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ExtensionError.manifest("the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            data = body
        }
        guard case .array(let entries)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ExtensionError.manifest("it is not a list of sources")
        }
        var out: [(SourceConfig, String)] = []
        for entry in entries {
            guard case .object(let object) = entry else { continue }
            if object["id"] != nil {
                let json = try JSONEncoder().encode(entry)
                if let config = try? JSONDecoder().decode(SourceConfig.self, from: json) { out.append((config, address)) }
            } else if let mains = object["main"] {
                // A repository entry: its main is another manifest.
                let locations = mains.string.map { [$0] } ?? mains.stringArray ?? []
                for location in locations {
                    guard let resolved = resolve(location, against: address) else { continue }
                    if let found = try? await loadManifest(resolved, depth: depth + 1), !found.isEmpty {
                        out += found
                        break
                    }
                }
            }
        }
        return out
    }

    /// Where to fetch a manifest from: gh: and npm: through esm.sh, a folder's index.json.
    nonisolated static func manifestFetchURL(_ address: String) -> URL? {
        if address.hasPrefix("gh:") || address.hasPrefix("npm:") {
            let isGitHub = address.hasPrefix("gh:")
            let path = String(address.dropFirst(isGitHub ? 3 : 4)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let base = "https://esm.sh" + (isGitHub ? "/gh/" : "/") + path
            return URL(string: base.lowercased().hasSuffix(".json") ? base : base + "/index.json")
        }
        if address.hasPrefix("http://") || address.hasPrefix("https://") { return URL(string: address) }
        let path = address.hasPrefix("file://") ? URL(string: address)?.path ?? "" : (address as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.lowercased() == "json" ? url : url.appendingPathComponent("index.json")
    }

    /// `location` from a manifest, made absolute against the manifest's own address (Shiru's
    /// `resolveUrl`).
    nonisolated static func resolve(_ location: String, against manifest: String) -> String? {
        // A manifest from the web never points at files on this Mac.
        if location.hasPrefix("file:"), !isLocal(manifest) { return nil }
        let schemes = ["http://", "https://", "gh:", "npm:", "file:"]
        if schemes.contains(where: location.hasPrefix) { return location }
        let relative = location.hasPrefix("./") ? String(location.dropFirst(2)) : location
        if manifest.hasPrefix("gh:") || manifest.hasPrefix("npm:") {
            let base = manifest.lowercased().hasSuffix(".json") ? (manifest as NSString).deletingLastPathComponent : manifest
            return collapse(base.hasSuffix("/") ? base + relative : base + "/" + relative)
        }
        if manifest.hasPrefix("http") {
            guard let base = URL(string: manifest) else { return nil }
            let folder = base.pathExtension.isEmpty && base.absoluteString.hasSuffix("/") ? base : base.deletingLastPathComponent()
            return URL(string: relative, relativeTo: folder)?.absoluteURL.absoluteString
        }
        let folder = manifest.lowercased().hasSuffix(".json") ? (manifest as NSString).deletingLastPathComponent : manifest
        return collapse((folder as NSString).appendingPathComponent(relative))
    }

    /// The code's URL: gh: and npm: through esm.sh; a local file gets ".js" when it has no extension.
    nonisolated static func codeURL(_ main: String, manifest: String) -> String? {
        guard let resolved = resolve(main, against: manifest) else { return nil }
        if resolved.hasPrefix("gh:") || resolved.hasPrefix("npm:") {
            let isGitHub = resolved.hasPrefix("gh:")
            return "https://esm.sh" + (isGitHub ? "/gh/" : "/") + resolved.dropFirst(isGitHub ? 3 : 4)
        }
        if resolved.hasPrefix("http") { return resolved }
        let path = resolved.hasPrefix("file:") ? (URL(string: resolved)?.path ?? resolved) : resolved
        return URL(fileURLWithPath: (path as NSString).pathExtension.isEmpty ? path + ".js" : path).absoluteString
    }

    nonisolated static func collapse(_ path: String) -> String {
        var prefix = ""
        var rest = path
        if let range = path.range(of: #"^[a-z]+:(//)?"#, options: .regularExpression) {
            prefix = String(path[range])
            rest = String(path[range.upperBound...])
        }
        var parts: [Substring] = []
        for part in rest.split(separator: "/", omittingEmptySubsequences: true) {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return prefix + (rest.hasPrefix("/") && prefix.isEmpty ? "/" : "") + parts.joined(separator: "/")
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
