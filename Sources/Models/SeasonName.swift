//
//  SeasonName.swift
//  BocchiPlayer
//
//  Which season of its show an AniList entry is, in words: "Season 4", "Entertainment District Arc", "R2".
//  AniList has no seasons, only entries, and TMDB's logo is the whole show's: on a page with the logo in
//  place of the title nothing else says it.
//

import Foundation

nonisolated enum SeasonName {
    /// - Parameters:
    ///   - titles: The entry's, best first.
    ///   - show: TMDB's name of the show, when other entries belong to it too; nil when the entry has the
    ///     show to itself, or it isn't known.
    ///   - number: The season at TVDB, for a title that doesn't tell ("Love is War?"). Only used with `show`.
    static func of(_ titles: [String], show: String?, number: Int?) -> String? {
        // What the title adds to the show's name. Only the first that has the show's name: with "Gate" the
        // show itself, the Japanese title's subtitle is no season.
        if let show, let rest = titles.lazy.compactMap({ rest(of: $0, after: show) }).first,
           let name = tidy(rest), name.count <= longest {
            return name
        }
        for title in titles {
            if let match = title.firstMatch(of: #/(?i)\bseason\s+(\d{1,2})\b/#) { return "Season \(match.1)" }
            if let match = title.firstMatch(of: #/(?i)\b(\d{1,2})(?:st|nd|rd|th)\s+season\b/#) { return "Season \(match.1)" }
        }
        if show != nil, let number, number > 0 { return "Season \(number)" }
        return nil
    }

    /// What follows `show` in `title`, however either is punctuated: "HAIKYU!! TO THE TOP" after "Haikyu!!".
    static func rest(of title: String, after show: String) -> Substring? {
        var wanted = show.compactMap(plain)[...]
        guard !wanted.isEmpty else { return nil }
        var index = title.startIndex
        while !wanted.isEmpty {
            guard index < title.endIndex else { return nil }
            if let letter = plain(title[index]) {
                guard letter == wanted.first else { return nil }
                wanted.removeFirst()
            }
            index = title.index(after: index)
        }
        // Not in the middle of a word.
        if index < title.endIndex, plain(title[index]) != nil { return nil }
        return title[index...]
    }

    /// A letter or digit without case and accents; nil for anything else.
    private static func plain(_ character: Character) -> String? {
        guard character.isLetter || character.isNumber else { return nil }
        return String(character).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// A longer one is a subtitle, and too much for one line.
    private static let longest = 45

    private static let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—―~〜～:：,.!?！？|/・[]「」\"“”"))

    /// "2", "II", "2nd Season" and "Second Season" are all "Season 2"; a name of its own stays. Nil when
    /// nothing is left: "(2011)" tells which series it is, not which season.
    private static func tidy(_ rest: Substring) -> String? {
        var text = String(rest).replacing(#/^\s*\([^)]*\)/#, with: "")
        // "Season 2 -Arise from the Shadow-"
        text = text.replacing(#/\s+-([^-]+)-\s*$/#) { ": \($0.1)" }
        text = text.trimmingCharacters(in: edges)
        guard !text.isEmpty else { return nil }
        if let number = Int(text) ?? romans[text] { return (2...30).contains(number) ? "Season \(number)" : text }
        if let match = text.prefixMatch(of: #/(?i)(\d{1,2})(?:st|nd|rd|th)\s+season\b/#) {
            return "Season \(match.1)" + text[match.range.upperBound...]
        }
        if let match = text.prefixMatch(of: #/(?i)(first|second|third|fourth|fifth|sixth)\s+season\b/#),
           let number = ordinals.firstIndex(of: match.1.lowercased()) {
            return "Season \(number + 1)" + text[match.range.upperBound...]
        }
        return text
    }

    private static let romans = ["II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth"]
}
