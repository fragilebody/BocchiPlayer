//
//  SeanimeManifest.swift
//  BocchiPlayer
//
//  Seanime's extension format (seanime/internal/extension/extension.go), for its online-streaming
//  providers: a manifest names the code (`payload` inline, or `payloadURI`) and the settings it reads
//  through `$getUserPreference`. And what a provider's `search`, `findEpisodes`, `findEpisodeServer`
//  and `getSettings` answer (seanime/internal/extension/hibike/onlinestream/types.go).
//

import Foundation

/// A Seanime extension manifest.
nonisolated struct SeanimeManifest: Codable, Hashable, Sendable {
    static let onlineStreamType = "onlinestream-provider"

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
            self.default = n == n.rounded() ? String(Int(n)) : String(n)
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

    var fields: [SeanimeConfigField] { manifest.userConfig?.fields ?? [] }

    /// What `$getUserPreference` answers: what the user set, else each field's default.
    var effectiveValues: [String: String] {
        var out: [String: String] = [:]
        for field in fields {
            if let value = values[field.name] ?? field.default { out[field.name] = value }
        }
        return out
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
        if let n = try? c.decode(Double.self, forKey: .number) { number = Int(n) }
        else { number = Int(Double((try? c.decode(String.self, forKey: .number)) ?? "") ?? 0) }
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

/// An element of a list that is dropped, rather than failing the list, when it doesn't decode.
nonisolated struct LossyElement<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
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
        if let n = try? decode(Double.self, forKey: key) { return n == n.rounded() ? String(Int(n)) : String(n) }
        if let b = try? decode(Bool.self, forKey: key) { return b ? "true" : "false" }
        throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "No string for \(key.stringValue)"))
    }
}
