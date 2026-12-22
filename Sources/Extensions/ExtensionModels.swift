//
//  ExtensionModels.swift
//  BocchiPlayer
//
//  Shiru's torrent-source extension format so the sources
//  people already use with Shiru work here unchanged.
//

import Foundation

/// A JSON value, for extension settings and manifests.
nonisolated enum JSONValue: Codable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var stringArray: [String]? {
        if case .array(let a) = self { return a.compactMap(\.string) }
        return nil
    }
}

/// One choice of a dropdown or multi-select setting.
nonisolated struct SourceSettingOption: Codable, Hashable, Sendable {
    var label: String
    var value: String
}

/// A setting an extension declares; its value reaches the extension as `this.settings[key]`.
nonisolated struct SourceSetting: Codable, Hashable, Sendable, Identifiable {
    var key: String
    /// text, toggle, dropdown, multiselect
    var type: String
    var label: String
    var description: String?
    var secret: Bool?
    var required: Bool?
    var placeholder: String?
    var options: [SourceSettingOption]?
    var `default`: JSONValue?

    var id: String { key }
}

/// An extension as its manifest (index.json) describes it.
nonisolated struct SourceConfig: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var version: String
    /// Where the code is: a URL, `gh:user/repo/path`, `npm:package`, or a path next to the manifest.
    var main: FlexibleStrings
    /// Where the manifest is, to check for updates.
    var update: FlexibleStrings?
    var type: String?
    var nsfw: Bool?
    var unregulated: Bool?
    var speed: String?
    var accuracy: String?
    var settings: [SourceSetting]?
    var deprecated: Bool?
    var description: String?
    var icon: String?
}

/// A string, or a list of fallbacks.
nonisolated struct FlexibleStrings: Codable, Hashable, Sendable {
    var values: [String]

    init(_ values: [String]) { self.values = values }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { values = [s] } else { values = try c.decode([String].self) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if values.count == 1 { try c.encode(values[0]) } else { try c.encode(values) }
    }
}

/// An extension the user added, with its code's URL resolved and its settings' values.
nonisolated struct InstalledSource: Codable, Hashable, Sendable, Identifiable {
    var config: SourceConfig
    /// The manifest it came from (to check for updates and to remove a repository's sources together).
    var manifestURL: String
    /// The code's URLs, absolute, in fallback order.
    var codeURLs: [String]
    var enabled: Bool
    var settings: [String: JSONValue]

    var id: String { config.id }

    /// The values the extension sees: what the user set, else each setting's default.
    var effectiveSettings: [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for setting in config.settings ?? [] {
            if let value = settings[setting.key] ?? setting.default { out[setting.key] = value }
        }
        return out
    }
}

/// What an extension's `single`, `batch` and `movie` return, one per torrent.
nonisolated struct TorrentResult: Codable, Hashable, Sendable, Identifiable {
    var title: String
    var link: String
    var hash: String
    var seeders: Int
    var leechers: Int
    var downloads: Int
    var size: Int64
    var date: Date?
    /// high, medium, low
    var accuracy: String?
    /// batch, best, alt
    var type: String?
    /// The extension that found it.
    var sourceId: String = ""
    /// A batch its source marks as the best release (`type` only says one of the two).
    var isBestBatch = false

    /// How its source marks it: 2 for the best release, 1 for an alternative to that.
    var mark: Int { type == "best" || isBestBatch ? 2 : type == "alt" ? 1 : 0 }
    var id: String { hash.lowercased() }
    var isBatch: Bool { type == "batch" }

    enum CodingKeys: String, CodingKey { case title, link, hash, seeders, leechers, downloads, size, date, accuracy, type, sourceId }

    init(title: String, link: String, hash: String, seeders: Int, leechers: Int = 0, downloads: Int = 0, size: Int64 = 0,
         date: Date? = nil, accuracy: String? = nil, type: String? = nil, sourceId: String = "") {
        self.title = title; self.link = link; self.hash = hash; self.seeders = seeders; self.leechers = leechers
        self.downloads = downloads; self.size = size; self.date = date; self.accuracy = accuracy; self.type = type
        self.sourceId = sourceId
    }

    /// Extensions send numbers as numbers or strings, and dates as ISO strings or timestamps.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ k: CodingKeys) -> Int {
            if let v = try? c.decode(Double.self, forKey: k) { return Int(v) }
            if let s = try? c.decode(String.self, forKey: k) { return Int(Double(s) ?? 0) }
            return 0
        }
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        link = (try? c.decode(String.self, forKey: .link)) ?? ""
        hash = ((try? c.decode(String.self, forKey: .hash)) ?? "").lowercased()
        seeders = int(.seeders)
        leechers = int(.leechers)
        downloads = int(.downloads)
        if let v = try? c.decode(Double.self, forKey: .size) { size = Int64(v) }
        else if let s = try? c.decode(String.self, forKey: .size) { size = Int64(Double(s) ?? 0) }
        else { size = 0 }
        if let s = try? c.decode(String.self, forKey: .date) {
            date = ISO8601DateFormatter.flexible(s)
        } else if let n = try? c.decode(Double.self, forKey: .date) {
            date = Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n)
        } else {
            date = nil
        }
        accuracy = try? c.decode(String.self, forKey: .accuracy)
        type = try? c.decode(String.self, forKey: .type)
        sourceId = (try? c.decode(String.self, forKey: .sourceId)) ?? ""
    }
}

/// What an extension is asked: Shiru's `TorrentQuery`.
nonisolated struct TorrentQuery: Encodable, Sendable {
    var anilistId: Int
    var media: ALMedia
    var mappingsA: AniZipMappings?
    var mappingsE: AniZipEpisode?
    var anidbAid: Int?
    var anidbEid: Int?
    var tvdbAid: Int?
    var tvdbEid: Int?
    var imdbAid: String?
    var mvdbAid: String?
    var season: Int?
    var absoluteEpisode: Int?
    var titles: [String]
    var episode: Int?
    var episodeCount: Int?
    /// "2160", "1080", "720", "540", "480" or "".
    var resolution: String
    /// AetherEngine plays every codec, so nothing is excluded.
    var exclusions: [String] = []
}

extension ISO8601DateFormatter {
    nonisolated static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        // "Fri, 09 Jan 2026 12:00:00 GMT"
        let r = DateFormatter()
        r.locale = Locale(identifier: "en_US_POSIX")
        r.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return r.date(from: s)
    }
}
