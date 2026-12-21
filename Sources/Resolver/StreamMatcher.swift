//
//  StreamMatcher.swift
//  BocchiPlayer
//
//  The choices made when streaming from a Seanime provider: which search result is the anime
//  (Seanime's `GetBestSearchResult`: the smallest Levenshtein distance to any of its titles, with no
//  minimum), which entry is the episode, and which video is the quality wanted.
//

import Foundation

nonisolated enum StreamMatcher {
    /// The result closest to one of the anime's titles. A single result is always taken, as in Seanime.
    static func bestResult(_ results: [StreamSearchResult], titles: [String]) -> StreamSearchResult? {
        let wanted = titles.map(normalized).filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return results.first }
        var best: (result: StreamSearchResult, distance: Int)?
        for result in results {
            let name = normalized(result.title)
            let distance = wanted.map { levenshtein(name, $0) }.min() ?? .max
            if best == nil || distance < best!.distance { best = (result, distance) }
        }
        return best?.result
    }

    /// The anime's titles to match against: romaji, English, the others, synonyms.
    static func titles(of media: ALMedia) -> [String] {
        var seen = Set<String>()
        return ([media.title.romaji, media.title.english, media.title.userPreferred, media.title.native].compactMap { $0 } + (media.synonyms ?? []))
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The entry numbered `episode`. A movie (or anything with one entry, asked for episode 1) takes it.
    static func episode(_ number: Int, in episodes: [StreamEpisode], isMovie: Bool) -> StreamEpisode? {
        if let exact = episodes.first(where: { $0.number == number }) { return exact }
        if (isMovie || episodes.count == 1) && number == 1 { return episodes.first }
        return nil
    }

    /// The video at the preferred resolution ("1080"), else an adaptive one (auto, default, a master
    /// playlist), else the highest, else the first.
    static func video(_ sources: [StreamVideoSource], preferred resolution: String) -> StreamVideoSource? {
        let playable = sources.filter { !$0.url.isEmpty }
        guard !playable.isEmpty else { return nil }
        if let wanted = Int(resolution.filter(\.isNumber)),
           let match = playable.first(where: { height(of: $0) == wanted }) { return match }
        if let adaptive = playable.first(where: isAdaptive) { return adaptive }
        let ranked = playable.filter { height(of: $0) != nil }.sorted { (height(of: $0) ?? 0) > (height(of: $1) ?? 0) }
        return ranked.first ?? playable.first
    }

    static func isAdaptive(_ source: StreamVideoSource) -> Bool {
        let quality = source.quality.lowercased()
        return quality.contains("auto") || quality.contains("default") || quality.contains("adaptive")
            || quality.contains("master") || source.url.lowercased().contains("master.m3u8")
    }

    /// "1080p", "720", "FHD 1080p" → the number of lines.
    static func height(of source: StreamVideoSource) -> Int? {
        let text = source.quality.lowercased()
        if text.contains("4k") || text.contains("2160") { return 2160 }
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return numbers.first { [240, 360, 480, 540, 576, 720, 1080, 1440, 2160].contains($0) }
    }

    /// Whether a video is HLS: by its declared type, else by its address.
    static func isHLS(_ source: StreamVideoSource) -> Bool {
        let type = source.type.lowercased()
        if type == "m3u8" || type == "hls" { return true }
        if type == "mp4" { return false }
        return URL(string: source.url)?.path.lowercased().hasSuffix(".m3u8") ?? false
    }

    // MARK: - Distance

    static func normalized(_ title: String) -> String {
        title.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
