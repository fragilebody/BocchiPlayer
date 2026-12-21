//
//  SeanimeManifest.swift
//  BocchiPlayer
//
//  Seanime's extension format (seanime/internal/extension/extension.go), for its online-streaming and
//  anime-torrent providers: a manifest names the code (`payload` inline, or `payloadURI`) and the
//  settings it reads through `$getUserPreference`. And what the providers answer: an online-streaming
//  provider's `search`, `findEpisodes`, `findEpisodeServer` and `getSettings`
//  (hibike/onlinestream/types.go), an anime-torrent provider's `smartSearch`, `search`,
//  `getTorrentInfoHash`, `getTorrentMagnetLink` and `getSettings` (hibike/torrent/types.go).
//

import Foundation

/// A Seanime extension manifest.
nonisolated struct SeanimeManifest: Codable, Hashable, Sendable {
    static let onlineStreamType = "onlinestream-provider"
    static let animeTorrentType = "anime-torrent-provider"
    /// The kinds BocchiPlayer runs; any other (manga providers, plugins, custom sources) is refused.
    static let supportedTypes: Set<String> = [onlineStreamType, animeTorrentType]

    var id: String
    var name: String
    var version: String
    /// Where the manifest itself is, to check for updates.
    var manifestURI: String?
    /// "javascript" or "typescript".
    var language: String?
    /// "onlinestream-provider", "anime-torrent-provider", "manga-provider", "plugin"…
    var type: String
    var description: String?
    var author: String?
    /// A URL.
    var icon: String?
    var website: String?
    var lang: String?
    /// The code, inline. Kept out of the saved list: the code is saved to a file of its own.
    var payload: String?
    var payloadURI: String?
    var userConfig: SeanimeUserConfig?

    var isTypeScript: Bool { (language ?? "").lowercased() == "typescript" }
    var isAnimeTorrentProvider: Bool { type == Self.animeTorrentType }
    var isOnlineStreamProvider: Bool { type == Self.onlineStreamType }

    /// Is this JSON object a Seanime manifest (rather than a Shiru one)?
    static func looksLikeManifest(_ object: [String: JSONValue]) -> Bool {
        object["type"]?.string != nil && (object["payload"] != nil || object["payloadURI"] != nil)
    }
}

nonisolated struct SeanimeUserConfig: Codable, Hashable, Sendable {
    var version: Int?
    var requiresConfig: Bool?
    var fields: [SeanimeConfigField]?
}

/// A setting a Seanime extension declares: text, switch or select. Seanime keeps every value as a string.
nonisolated struct SeanimeConfigField: Codable, Hashable, Sendable {
    var type: String
    var name: String
    var label: String?
    var options: [SeanimeConfigOption]?
    var `default`: String?

    enum CodingKeys: String, CodingKey { case type, name, label, options, `default` }

    init(type: String, name: String, label: String? = nil, options: [SeanimeConfigOption]? = nil, default value: String? = nil) {
        self.type = type; self.name = name; self.label = label; self.options = options; self.default = value
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        label = try? c.decode(String.self, forKey: .label)
        options = try? c.decode([SeanimeConfigOption].self, forKey: .options)
        // Seanime's own type is a string; a hand-written manifest may give a bool or a number.
        if let s = try? c.decode(String.self, forKey: .default) { self.default = s }
        else if let b = try? c.decode(Bool.self, forKey: .default) { self.default = b ? "true" : "false" }
        else if let n = try? c.decode(Double.self, forKey: .default) {
            self.default = String(lossyNumber: n)
        } else { self.default = nil }
    }

    /// The same setting in the form Settings ▸ Sources already shows.
    var sourceSetting: SourceSetting {
        let kind: String
        switch type {
        case "switch": kind = "toggle"
        case "select": kind = "dropdown"
        default: kind = "text"
        }
        return SourceSetting(key: name, type: kind, label: label ?? name, description: nil, secret: nil, required: nil,
                             placeholder: nil, options: options?.map { SourceSettingOption(label: $0.label ?? $0.value, value: $0.value) },
                             default: self.default.map { kind == "toggle" ? .bool($0 == "true") : .string($0) })
    }
}

nonisolated struct SeanimeConfigOption: Codable, Hashable, Sendable {
    var value: String
    var label: String?
}

/// A Seanime provider the user added.
nonisolated struct InstalledStreamProvider: Codable, Hashable, Sendable, Identifiable {
    var manifest: SeanimeManifest
    /// The address it was added from.
    var manifestURL: String
    var enabled: Bool
    /// What the user set, by field name.
    var values: [String: String]

    var id: String { manifest.id }
    var isTorrentProvider: Bool { manifest.isAnimeTorrentProvider }

    var fields: [SeanimeConfigField] { manifest.userConfig?.fields ?? [] }

    /// What `$getUserPreference` answers: what the user set, else each field's default.
    var effectiveValues: [String: String] {
        var out: [String: String] = [:]
        for field in fields {
            if let value = values[field.name] ?? field.default { out[field.name] = value }
        }
        return out
    }

    /// What the user typed into text settings, which may be an API key or a private address. Short
    /// numbers ("1080") are left out: hiding them would only garble the logs.
    var secretValues: [String] {
        fields.filter { $0.sourceSetting.type == "text" }.compactMap { field in
            guard let value = values[field.name], value != field.default, !(value.count < 6 && value.allSatisfy(\.isNumber)) else { return nil }
            // An address is used with paths after it.
            return value.hasSuffix("/") ? String(value.dropLast()) : value
        }
    }

    /// Seanime fills `{{name}}` in the code with each field's value before running it.
    static func substitutingPlaceholders(in code: String, fields: [SeanimeConfigField], values: [String: String]) -> String {
        var out = code
        for field in fields {
            guard let value = values[field.name] ?? field.default else { continue }
            out = out.replacingOccurrences(of: "{{\(field.name)}}", with: value)
        }
        return out
    }
}

// MARK: - What providers answer

/// `getSettings()`.
nonisolated struct StreamProviderSettings: Codable, Hashable, Sendable {
    var episodeServers: [String]
    var supportsDub: Bool

    init(episodeServers: [String], supportsDub: Bool) {
        self.episodeServers = episodeServers; self.supportsDub = supportsDub
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episodeServers = (try? c.decode([String].self, forKey: .episodeServers)) ?? []
        supportsDub = (try? c.decode(Bool.self, forKey: .supportsDub)) ?? false
    }
}

/// One of `search(opts)`'s answers.
nonisolated struct StreamSearchResult: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    var url: String
    /// sub, dub, both
    var subOrDub: String

    init(id: String, title: String, url: String = "", subOrDub: String = "sub") {
        self.id = id; self.title = title; self.url = url; self.subOrDub = subOrDub
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeLossyString(.id)
        title = (try? c.decodeLossyString(.title)) ?? ""
        url = (try? c.decodeLossyString(.url)) ?? ""
        subOrDub = (try? c.decodeLossyString(.subOrDub)) ?? "sub"
    }
}

/// One of `findEpisodes(id)`'s answers; given back to `findEpisodeServer` as it came.
nonisolated struct StreamEpisode: Codable, Hashable, Sendable, Identifiable {
    var id: String
    /// -1 when it isn't a whole number: 12.5 is a recap or a special, never episode 12.
    var number: Int
    var url: String
    var title: String?
    /// The object exactly as the provider gave it, extra fields included.
    var raw: JSONValue?

    enum CodingKeys: String, CodingKey { case id, number, url, title }

    init(id: String, number: Int, url: String = "", title: String? = nil) {
        self.id = id; self.number = number; self.url = url; self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeLossyString(.id)
        let given = (try? c.decode(Double.self, forKey: .number)) ?? Double((try? c.decode(String.self, forKey: .number)) ?? "") ?? 0
        number = Int(exactly: given) ?? -1
        url = (try? c.decodeLossyString(.url)) ?? ""
        title = try? c.decodeLossyString(.title)
        raw = try? JSONValue(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        if let raw { return try raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .number)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(title, forKey: .title)
    }
}

/// `findEpisodeServer(episode, server)`.
nonisolated struct StreamEpisodeServer: Codable, Hashable, Sendable {
    var server: String
    var headers: [String: String]
    var videoSources: [StreamVideoSource]
    /// BocchiPlayer's addition to Seanime's format: font files the subtitles use (a release's
    /// attachments), for every video. Seanime ignores the field.
    var fonts: [String]

    init(server: String, headers: [String: String] = [:], videoSources: [StreamVideoSource], fonts: [String] = []) {
        self.server = server; self.headers = headers; self.videoSources = videoSources; self.fonts = fonts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = (try? c.decodeLossyString(.server)) ?? ""
        headers = (try? c.decode([String: JSONValue].self, forKey: .headers))?.compactMapValues(\.string) ?? [:]
        videoSources = (try? c.decode([LossyElement<StreamVideoSource>].self, forKey: .videoSources))?.compactMap(\.value) ?? []
        fonts = c.decodeFontList(.fonts)
    }
}

nonisolated struct StreamVideoSource: Codable, Hashable, Sendable {
    var url: String
    /// mp4, m3u8, unknown
    var type: String
    var quality: String
    var label: String?
    var subtitles: [StreamSubtitle]
    /// Font files for this video's subtitles (BocchiPlayer's addition, as on `StreamEpisodeServer`).
    var fonts: [String]

    init(url: String, type: String, quality: String, label: String? = nil, subtitles: [StreamSubtitle] = [], fonts: [String] = []) {
        self.url = url; self.type = type; self.quality = quality; self.label = label; self.subtitles = subtitles; self.fonts = fonts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeLossyString(.url)
        type = (try? c.decodeLossyString(.type)) ?? "unknown"
        quality = (try? c.decodeLossyString(.quality)) ?? ""
        label = try? c.decodeLossyString(.label)
        subtitles = (try? c.decode([LossyElement<StreamSubtitle>].self, forKey: .subtitles))?.compactMap(\.value) ?? []
        fonts = c.decodeFontList(.fonts)
    }
}

nonisolated struct StreamSubtitle: Codable, Hashable, Sendable {
    var id: String
    var url: String
    var language: String
    var isDefault: Bool

    init(id: String = "", url: String, language: String, isDefault: Bool = false) {
        self.id = id; self.url = url; self.language = language; self.isDefault = isDefault
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeLossyString(.id)) ?? ""
        url = try c.decodeLossyString(.url)
        language = (try? c.decodeLossyString(.language)) ?? ""
        isDefault = (try? c.decode(Bool.self, forKey: .isDefault)) ?? false
    }
}

// MARK: - What anime-torrent providers answer

/// An anime-torrent provider's `getSettings()`.
nonisolated struct TorrentProviderSettings: Codable, Hashable, Sendable {
    var canSmartSearch: Bool
    /// batch, episodeNumber, resolution, query, bestReleases
    var smartSearchFilters: [String]
    var supportsAdult: Bool
    /// main, special
    var type: String

    init(canSmartSearch: Bool = false, smartSearchFilters: [String] = [], supportsAdult: Bool = false, type: String = "main") {
        self.canSmartSearch = canSmartSearch; self.smartSearchFilters = smartSearchFilters
        self.supportsAdult = supportsAdult; self.type = type
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        canSmartSearch = (try? c.decode(Bool.self, forKey: .canSmartSearch)) ?? false
        smartSearchFilters = (try? c.decode([JSONValue].self, forKey: .smartSearchFilters))?.compactMap(\.string) ?? []
        supportsAdult = (try? c.decode(Bool.self, forKey: .supportsAdult)) ?? false
        type = (try? c.decodeLossyString(.type)) ?? "main"
    }

    func supports(_ filter: String) -> Bool { canSmartSearch && smartSearchFilters.contains(filter) }
}

/// One of an anime-torrent provider's results (`AnimeTorrent`). Kept as the provider gave it too, to
/// hand back to `getTorrentInfoHash` / `getTorrentMagnetLink`.
nonisolated struct AnimeTorrent: Codable, Hashable, Sendable {
    var name: String
    /// RFC 3339.
    var date: String
    var size: Int64
    var seeders: Int
    var leechers: Int
    var downloadCount: Int
    /// The torrent's page.
    var link: String
    var downloadUrl: String
    var magnetLink: String
    var infoHash: String
    var resolution: String
    var isBatch: Bool
    /// -1 when the provider doesn't know.
    var episodeNumber: Int
    /// The provider numbered it between episodes (12.5): a recap or a special.
    var isBetweenEpisodes = false
    var releaseGroup: String
    var isBestRelease: Bool
    /// Found by AniDB ids, or otherwise known to be this anime.
    var confirmed: Bool
    var raw: JSONValue?

    enum CodingKeys: String, CodingKey {
        case name, date, size, seeders, leechers, downloadCount, link, downloadUrl, magnetLink, infoHash
        case resolution, isBatch, episodeNumber, releaseGroup, isBestRelease, confirmed
    }

    init(name: String, date: String = "", size: Int64 = 0, seeders: Int = 0, leechers: Int = 0, downloadCount: Int = 0,
         link: String = "", downloadUrl: String = "", magnetLink: String = "", infoHash: String = "", resolution: String = "",
         isBatch: Bool = false, episodeNumber: Int = -1, releaseGroup: String = "", isBestRelease: Bool = false, confirmed: Bool = false) {
        self.name = name; self.date = date; self.size = size; self.seeders = seeders; self.leechers = leechers
        self.downloadCount = downloadCount; self.link = link; self.downloadUrl = downloadUrl; self.magnetLink = magnetLink
        self.infoHash = infoHash; self.resolution = resolution; self.isBatch = isBatch; self.episodeNumber = episodeNumber
        self.releaseGroup = releaseGroup; self.isBestRelease = isBestRelease; self.confirmed = confirmed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) -> Double? {
            if let n = try? c.decode(Double.self, forKey: key) { return n }
            return (try? c.decode(String.self, forKey: key)).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        func count(_ key: CodingKeys) -> Int { number(key).flatMap { Int(lossyNumber: $0) } ?? 0 }
        func text(_ key: CodingKeys) -> String { (try? c.decodeLossyString(key)) ?? "" }
        func flag(_ key: CodingKeys) -> Bool {
            if let b = try? c.decode(Bool.self, forKey: key) { return b }
            return text(key).lowercased() == "true"
        }
        name = text(.name)
        date = text(.date)
        size = Int64(count(.size))
        seeders = count(.seeders)
        leechers = count(.leechers)
        downloadCount = count(.downloadCount)
        link = text(.link)
        downloadUrl = text(.downloadUrl)
        magnetLink = text(.magnetLink)
        infoHash = text(.infoHash).lowercased()
        resolution = text(.resolution)
        isBatch = flag(.isBatch)
        let episode = number(.episodeNumber)
        episodeNumber = episode.flatMap { Int(exactly: $0) } ?? -1
        isBetweenEpisodes = episode.map { $0.isFinite && $0 != $0.rounded() } ?? false
        releaseGroup = text(.releaseGroup)
        isBestRelease = flag(.isBestRelease)
        confirmed = flag(.confirmed)
        raw = try? JSONValue(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        if let raw { return try raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name); try c.encode(date, forKey: .date); try c.encode(size, forKey: .size)
        try c.encode(seeders, forKey: .seeders); try c.encode(leechers, forKey: .leechers)
        try c.encode(downloadCount, forKey: .downloadCount); try c.encode(link, forKey: .link)
        try c.encode(downloadUrl, forKey: .downloadUrl); try c.encode(magnetLink, forKey: .magnetLink)
        try c.encode(infoHash, forKey: .infoHash); try c.encode(resolution, forKey: .resolution)
        try c.encode(isBatch, forKey: .isBatch); try c.encode(episodeNumber, forKey: .episodeNumber)
        try c.encode(releaseGroup, forKey: .releaseGroup); try c.encode(isBestRelease, forKey: .isBestRelease)
        try c.encode(confirmed, forKey: .confirmed)
    }
}

/// An element of a list that is dropped, rather than failing the list, when it doesn't decode.
nonisolated struct LossyElement<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// Numbers from an extension can be anything a script makes: NaN, infinite, or too large for an Int,
/// which `Int(_:)` would crash on.
extension Int {
    /// `number` without its fraction, or nil when no Int holds it.
    nonisolated init?(lossyNumber number: Double) { self.init(exactly: number.rounded(.towardZero)) }
}

extension String {
    /// "5" for 5.0, "5.5" for 5.5.
    nonisolated init(lossyNumber number: Double) { self = Int(exactly: number).map { String($0) } ?? "\(number)" }
}

extension KeyedDecodingContainer {
    /// A list of font addresses: strings, or objects with a `url` (or `file`). Anything else is skipped.
    nonisolated func decodeFontList(_ key: Key) -> [String] {
        guard let list = try? decode([JSONValue].self, forKey: key) else { return [] }
        return list.compactMap { entry in
            switch entry {
            case .string(let url): return url
            case .object(let object): return object["url"]?.string ?? object["file"]?.string
            default: return nil
            }
        }
        .filter { $0.hasPrefix("https://") || $0.hasPrefix("http://") }
    }

    /// Extensions send ids as strings or numbers.
    nonisolated func decodeLossyString(_ key: Key) throws -> String {
        if let s = try? decode(String.self, forKey: key) { return s }
        if let n = try? decode(Double.self, forKey: key) { return String(lossyNumber: n) }
        if let b = try? decode(Bool.self, forKey: key) { return b ? "true" : "false" }
        throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "No string for \(key.stringValue)"))
    }
}
