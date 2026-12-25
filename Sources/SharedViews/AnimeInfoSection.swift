//
//  AnimeInfoSection.swift
//  BocchiPlayer
//
//  What AniList knows of an anime, below its episodes.
//

import SwiftUI
import KitaCore

/// Facts in a grid, then genres and tags.
struct AnimeInfoSection: View {
    let media: ALMedia
    let onGenre: (String) -> Void
    @ObservedObject private var settings = BocchiSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Details").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                ForEach(facts, id: \.0) { label, value in
                    GridRow {
                        Text(label).foregroundStyle(.secondary)
                        Text(value).textSelection(.enabled)
                    }
                }
            }
            .font(.callout)

            if let genres = media.genres, !genres.isEmpty {
                FlowTags(tags: genres, onTap: onGenre)
            }
            let tags = (media.tags ?? []).filter { !settings.hideSpoilerTags || ($0.isMediaSpoiler != true && $0.isGeneralSpoiler != true) }
            if !tags.isEmpty {
                FlowTags(tags: tags.prefix(16).map(\.name), style: .secondary, onTap: nil)
            }
        }
    }

    private var facts: [(String, String)] {
        var out: [(String, String)] = []
        if let format = AniListMapper.formatLabel(media.format) { out.append(("Format", format)) }
        if let episodes = media.episodes { out.append(("Episodes", "\(episodes)" + (media.duration.map { " · \($0) min" } ?? ""))) }
        if let status = AniListMapper.statusLabel(media.status) { out.append(("Status", status)) }
        if let next = media.nextAiringEpisode, let at = next.airingAt {
            let date = Date(timeIntervalSince1970: TimeInterval(at))
            out.append(("Next Episode", "Episode \(next.episode), \(date.formatted(date: .abbreviated, time: .shortened))"))
        }
        if let season = media.season, let year = media.seasonYear { out.append(("Season", "\(AnimeSeason.label(season)) \(year)")) }
        if let studios = media.studios?.nodes, !studios.isEmpty { out.append(("Studio", studios.map(\.name).joined(separator: ", "))) }
        if let source = media.source { out.append(("Source", source.replacingOccurrences(of: "_", with: " ").capitalized)) }
        if let score = media.averageScore { out.append(("Score", "\(score)%")) }
        let other = [media.title.romaji, media.title.english, media.title.native].compactMap { $0 }
            .filter { $0 != media.title.display(settings.titleLanguage) }
        if !other.isEmpty { out.append(("Also Known As", other.joined(separator: "\n"))) }
        return out
    }
}

struct FlowTags: View {
    enum Style { case primary, secondary }
    let tags: [String]
    var style: Style = .primary
    let onTap: ((String) -> Void)?

    init(tags: [String], style: Style = .primary, onTap: ((String) -> Void)?) {
        self.tags = tags
        self.style = style
        self.onTap = onTap
    }

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                Button { onTap?(tag) } label: {
                    Text(tag)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.quaternary.opacity(style == .primary ? 1 : 0.5), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(onTap == nil)
            }
        }
    }
}

/// Wraps its children onto as many lines as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width.isFinite ? width : x, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
