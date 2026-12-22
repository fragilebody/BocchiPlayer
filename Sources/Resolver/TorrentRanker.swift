//
//  TorrentRanker.swift
//  BocchiPlayer
//
//  Merging and ordering what the sources found, as Shiru does (handler.js `dedupe`,
//  TorrentResults.svelte `getBest` and `sortResults`).
//

import Foundation
import Anitomy

nonisolated enum TorrentSort: String, CaseIterable, Identifiable, Sendable {
    case seeders, best, batch, smallest, newest, oldest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .seeders: return "Seeders"
        case .best: return "Best"
        case .batch: return "Batches First"
        case .smallest: return "Smallest"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
        }
    }
}

nonisolated enum TorrentRanker {
    private static let accuracy = ["high": 2, "medium": 1, "low": 0]

    /// One result per info-hash, the more accurate source's when two found it. Seeder counts of
    /// 30,000 or more are fake and become 0.
    static func dedupe(_ results: [TorrentResult]) -> [TorrentResult] {
        var byHash: [String: TorrentResult] = [:]
        var order: [String] = []
        for var r in results {
            r.hash = r.hash.lowercased()
            if r.hash.isEmpty, let hash = infoHash(fromMagnet: r.link) { r.hash = hash }
            guard !r.hash.isEmpty else { continue }
            if r.seeders >= 30_000 { r.seeders = 0 }
            if r.leechers >= 30_000 { r.leechers = 0 }
            if var kept = byHash[r.hash] {
                let better = (accuracy[r.accuracy ?? ""] ?? -1) > (accuracy[kept.accuracy ?? ""] ?? -1)
                if better { swap(&kept, &r) }
                kept.seeders = max(kept.seeders, r.seeders)
                kept.leechers = max(kept.leechers, r.leechers)
                kept.downloads = max(kept.downloads, r.downloads)
                if kept.size == 0 { kept.size = r.size }
                if kept.date == nil { kept.date = r.date }
                if kept.type == nil { kept.type = r.type }
                byHash[kept.hash] = kept
            } else {
                byHash[r.hash] = r
                order.append(r.hash)
            }
        }
        return order.compactMap { byHash[$0] }
    }

    /// Takes the live counts from a scrape (the higher of the two).
    static func applyScrape(_ results: [TorrentResult], _ counts: [String: (seeders: Int, leechers: Int, downloads: Int)]) -> [TorrentResult] {
        results.map { r in
            guard let c = counts[r.hash] else { return r }
            var r = r
            r.seeders = max(r.seeders, c.seeders)
            r.leechers = max(r.leechers, c.leechers)
            r.downloads = max(r.downloads, c.downloads)
            return r
        }
    }

    static func sorted(_ results: [TorrentResult], by sort: TorrentSort) -> [TorrentResult] {
        let visible = results.filter { $0.seeders > 0 }
        return visible.sorted { a, b in
            switch sort {
            case .smallest: return a.size < b.size
            case .best:
                let ra = a.type == "best" ? 2 : a.type == "alt" ? 1 : 0, rb = b.type == "best" ? 2 : b.type == "alt" ? 1 : 0
                return ra != rb ? ra > rb : a.seeders > b.seeders
            case .batch:
                return a.isBatch != b.isBatch ? a.isBatch : a.seeders > b.seeders
            case .newest: return (a.date ?? .distantPast) > (b.date ?? .distantPast)
            case .oldest: return (a.date ?? .distantFuture) < (b.date ?? .distantFuture)
            case .seeders: return a.seeders > b.seeders
            }
        }
    }

    /// The one to play: the preferred audio language with enough seeders, then dual audio, then
    /// what the sources marked best; among those a preferred release group wins.
    static func best(_ results: [TorrentResult], preferences: SourcePreferences) -> TorrentResult? {
        let ordered = sorted(results, by: .seeders)
        guard !ordered.isEmpty else { return nil }
        let language = languageName(preferences.audioLanguage).lowercased()
        func says(_ r: TorrentResult, _ word: String) -> Bool { r.title.lowercased().contains(word) }
        var candidates: [TorrentResult] = []
        func add(_ list: [TorrentResult]) { for r in list where !candidates.contains(r) { candidates.append(r) } }
        if preferences.audioLanguage != "jpn" {
            add(ordered.filter { says($0, language) && $0.seeders > 9 })
            add(ordered.filter { says($0, language) && $0.seeders > 1 })
            add(ordered.filter { says($0, "dual") && $0.seeders > 9 })
            add(ordered.filter { says($0, "dual") && $0.seeders > 1 })
        }
        add(ordered.filter { ($0.type == "best" || $0.type == "alt") && $0.seeders > 9 })
        if !preferences.resolution.isEmpty {
            add(ordered.filter { says($0, preferences.resolution + "p") && $0.seeders > 9 })
        }
        let considered = candidates.isEmpty ? ordered : candidates
        if !preferences.releaseGroups.isEmpty {
            let groups = preferences.releaseGroups.map { $0.lowercased() }
            if let preferred = considered.first(where: { r in
                guard let group = Anitomy.parse(r.title).releaseGroup?.lowercased() else { return false }
                return groups.contains { group.contains($0) }
            }) { return preferred }
        }
        return considered.first
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    static func infoHash(fromMagnet link: String) -> String? {
        guard let match = link.firstMatch(of: /(?i)urn:btih:([0-9a-f]{40}|[a-z2-7]{32})/) else { return nil }
        let value = String(match.1)
        if value.count == 40 { return value.lowercased() }
        return base32ToHex(value)
    }

    static func base32ToHex(_ s: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0
        var bytes: [UInt8] = []
        for c in s.uppercased() {
            guard let index = alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return bytes.count == 20 ? bytes.map { String(format: "%02x", $0) }.joined() : nil
    }

    /// The magnet to add: the result's own, else one made from its hash with the default trackers.
    static func magnet(for r: TorrentResult, trackers: [String]) -> String {
        r.link.hasPrefix("magnet:") ? r.link : magnet(hash: r.hash, name: r.title, trackers: trackers)
    }

    static func magnet(hash: String, name: String, trackers: [String]) -> String {
        var parts = ["xt=urn:btih:\(hash)", "dn=" + (name.addingPercentEncoding(withAllowedCharacters: magnetValueAllowed) ?? "")]
        parts += trackers.map { "tr=" + ($0.addingPercentEncoding(withAllowedCharacters: magnetValueAllowed) ?? $0) }
        return "magnet:?" + parts.joined(separator: "&")
    }

    /// What a magnet's values may carry unescaped: a title's `&`, `=`, `+` or `#` would end or change the value.
    /// ASCII only (`.alphanumerics` would let a Japanese title through unescaped).
    private static let magnetValueAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
