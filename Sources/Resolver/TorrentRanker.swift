//
//  TorrentRanker.swift
//  BocchiPlayer
//
//  Merging what the sources found, as Shiru does (handler.js `dedupe`), and ordering it.
//

import Foundation
import Anitomy

nonisolated enum TorrentSort: String, CaseIterable, Identifiable, Sendable {
    case best, seeders, batch, smallest, newest, oldest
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

    /// One result per info-hash, the more accurate source's when two found it, under the name of the source that
    /// comes first (`results` are in the sources' order). Seeder counts of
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
                let first = kept.sourceId, isBest = max(kept.mark, r.mark) == 2
                if better { swap(&kept, &r) }
                kept.sourceId = first
                kept.seeders = max(kept.seeders, r.seeders)
                kept.leechers = max(kept.leechers, r.leechers)
                kept.downloads = max(kept.downloads, r.downloads)
                if kept.size == 0 { kept.size = r.size }
                if kept.date == nil { kept.date = r.date }
                if kept.type == nil { kept.type = r.type }
                kept.isBestBatch = isBest && kept.isBatch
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

    /// - Parameter results: The best first (`ranked`), which is also what decides between equals.
    static func sorted(_ results: [TorrentResult], by sort: TorrentSort) -> [TorrentResult] {
        let visible = results.filter { $0.seeders > 0 }
        return switch sort {
        case .best: visible
        case .seeders: visible.sorted { $0.seeders > $1.seeders }
        case .batch: visible.filter(\.isBatch) + visible.filter { !$0.isBatch }
        case .smallest: visible.sorted { $0.size < $1.size }
        case .newest: visible.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        case .oldest: visible.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        }
    }

    /// The best first, the order Best shows and automatic play picks from. What counts, in turn: the preferred
    /// audio language (else dual audio), enough seeders to play well, the preferred quality, the preferred release
    /// groups, the user's order of the sources, what the source marks as best, and the seeders.
    /// - Parameters:
    ///   - sources: The sources' ids, the preferred first.
    ///   - avoiding: Info-hashes of torrents that gave nothing. They come after all others.
    static func ranked(_ results: [TorrentResult], preferences: SourcePreferences, sources: [String] = [],
                       avoiding: Set<String> = []) -> [TorrentResult] {
        let language = languageName(preferences.audioLanguage).lowercased()
        let groups = preferences.releaseGroups.map { $0.lowercased() }
        /// Smaller is better, the first difference decides.
        func key(_ r: TorrentResult) -> [Int] {
            let title = r.title.lowercased()
            var audio = 0
            if preferences.audioLanguage != "jpn", r.seeders > 1 {
                audio = title.contains(language) ? -2 : title.contains("dual") ? -1 : 0
            }
            let group = groups.isEmpty ? nil : Anitomy.parse(r.title).releaseGroup?.lowercased()
            return [!avoiding.isEmpty && avoiding.contains(infoHash(of: r)) ? 1 : 0,
                    audio,
                    r.seeders > 9 ? 0 : r.seeders > 1 ? 1 : r.seeders > 0 ? 2 : 3,
                    isOtherResolution(title, than: preferences.resolution) ? 1 : 0,
                    group.flatMap { group in groups.firstIndex { group.contains($0) } } ?? groups.count,
                    sources.firstIndex(of: r.sourceId) ?? sources.count,
                    -r.mark,
                    -r.seeders]
        }
        return results.map { ($0, key($0)) }.sorted { $0.1.lexicographicallyPrecedes($1.1) }.map(\.0)
    }

    /// Whether a title (lowercased) names a quality, and not the one asked for. Many batches name none.
    private static func isOtherResolution(_ title: String, than wanted: String) -> Bool {
        guard !wanted.isEmpty else { return false }
        let named = title.matches(of: /(?:\b|x)(2160|1080|720|576|540|480)(?:p|i)?\b|\b(4k)\b/).map { $0.1.map(String.init) ?? "2160" }
        return !named.isEmpty && !named.contains(wanted)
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

    /// The info-hash of `r` as the torrent session writes it.
    static func infoHash(of r: TorrentResult) -> String {
        infoHash(fromMagnet: magnet(for: r, trackers: [])) ?? r.hash.lowercased()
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
