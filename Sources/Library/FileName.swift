//
//  FileName.swift
//  BocchiPlayer
//
//  What a video's name, and the folders it is in, say it is: Anitomy's reading, with the folders
//  filling in for files called "S02E05" or "05".
//

import Foundation
import Anitomy

nonisolated struct FileName: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case episode
        /// An opening, a trailer, a menu: of the show, but no episode.
        case extra
        /// An OVA or special. AniList has those as entries of their own, with their own numbers.
        case special
    }

    var title: String?
    var season: Int?
    var episode: Int?
    var year: Int?
    /// "1080p"
    var quality: String?
    var kind: Kind = .episode
    /// Named the way anime is shared. Only then is the title looked up online: a folder may hold
    /// private videos, whose names are nobody's business.
    var isRelease = false

    /// - Parameters:
    ///   - path: The file's path within the library folder it was found in.
    init(path: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return }
        let parsed = Anitomy.parse(name)
        title = Self.cleaned(parsed.title)
        season = parsed.season
        year = parsed.year
        quality = Self.quality(parsed.videoResolution)
        if parsed.episodeRange == nil, let number = parsed.episode, let whole = Int(exactly: number) { episode = whole }
        // "Your.Name.2016.1080p": the year reads as an episode.
        if season == nil, year == nil, let number = episode, (1930...2100).contains(number) {
            year = number
            episode = nil
        }
        kind = Self.kind(name: name, types: parsed.types)
        let ext = (name as NSString).pathExtension.lowercased()
        isRelease = parsed.releaseGroup != nil || quality != nil || season != nil || !parsed.types.isEmpty
            || (episode != nil && Self.releaseExtensions.contains(ext))

        for folder in parts.dropLast().reversed() {
            if let number = Self.seasonNumber(ofFolder: folder) {
                season = season ?? number
                isRelease = true
                continue
            }
            if let folderKind = Self.kind(ofFolder: folder) {
                if kind == .episode { kind = folderKind }
                continue
            }
            guard !Self.placeFolders.contains(folder.lowercased()) else { break }
            // A file that names its show needs no more; else the nearest folder that isn't a season has it.
            guard title == nil else { break }
            let show = Anitomy.parse(folder)
            title = Self.cleaned(show.title) ?? folder
            season = season ?? show.season
            year = year ?? show.year
            quality = quality ?? Self.quality(show.videoResolution)
            isRelease = isRelease || show.releaseGroup != nil || show.videoResolution != nil || Self.releaseExtensions.contains(ext)
            break
        }
    }

    /// The show the name is of. Files that share it are looked up once, and corrected together.
    var show: Show? {
        guard let title else { return nil }
        let key = Self.normalized(title)
        return key.isEmpty ? nil : Show(title: key, season: season, year: year, isSpecial: kind == .special)
    }

    struct Show: Hashable, Sendable {
        var title: String
        var season: Int?
        var year: Int?
        var isSpecial = false

        /// How a correction is kept.
        var key: String {
            [title, season.map { "s\($0)" }, year.map { "y\($0)" }, isSpecial ? "special" : nil].compactMap { $0 }.joined(separator: "|")
        }
    }

    // MARK: - Parts

    /// Containers anime comes in, and phones and cameras don't write.
    private static let releaseExtensions: Set<String> = ["mkv", "avi", "webm"]
    /// Folders that say where videos are kept, not what they are of.
    private static let placeFolders: Set<String> = ["anime", "animes", "video", "videos", "movie", "movies", "film", "films", "tv", "tv shows",
                                                    "shows", "series", "media", "download", "downloads", "torrent", "torrents", "desktop",
                                                    "documents", "library", "home", "new folder", "untitled folder"]
    private static let specialTypes = ["SP", "OVA", "OAD", "SPECIAL"]
    private static let extraTypes = ["NCOP", "NCED", "OP", "ED", "PV", "CM", "PREVIEW", "TRAILER", "MENU"]

    private static func kind(name: String, types: [String]) -> Kind {
        let types = types.map { $0.uppercased() }
        if types.contains(where: { type in specialTypes.contains { type.hasPrefix($0) } }) { return .special }
        if types.contains(where: { type in extraTypes.contains { type.hasPrefix($0) } })
            || name.range(of: #"(?i)creditless|\bNC(OP|ED)\d*\b"#, options: .regularExpression) != nil { return .extra }
        return .episode
    }

    private static func kind(ofFolder name: String) -> Kind? {
        switch name.lowercased().trimmingCharacters(in: .whitespaces) {
        case "extra", "extras", "bonus", "nced", "ncop", "ncop & nced", "creditless", "trailers", "featurettes": return .extra
        case "special", "specials", "ova", "ovas", "season 0", "season 00": return .special
        default: return nil
        }
    }

    static func seasonNumber(ofFolder name: String) -> Int? {
        guard let match = name.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(?i)(?:season|s)[ ._-]*0*([1-9]\d?)/) else { return nil }
        return Int(match.1)
    }

    /// "1920x1080", "1080P" → "1080p"
    static func quality(_ resolution: String?) -> String? {
        guard let resolution = resolution?.lowercased() else { return nil }
        if resolution.contains("4k") { return "2160p" }
        let numbers = resolution.split { !$0.isNumber }.compactMap { Int($0) }
        return (numbers.count > 1 ? numbers[1] : numbers.first).map { "\($0)p" }
    }

    private static func cleaned(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), title.contains(where: \.isLetter) || title.contains(where: \.isNumber)
        else { return nil }
        return title
    }

    static func normalized(_ title: String) -> String { ReleaseWatcher.normalize(title) }
}
