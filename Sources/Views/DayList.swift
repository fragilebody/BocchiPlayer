//
//  DayList.swift
//  BocchiPlayer
//
//  What Schedule and History are made of: a day's date in a column on the left, as in Calendar, with
//  that day's episodes as cards beside it.
//

import SwiftUI
import KitaCore

/// A day and what it holds.
struct DayRow<Content: View>: View {
    let day: Date
    /// Said over the number instead of the weekday ("Yesterday").
    var name: String? = nil
    /// A line under the last day would separate it from nothing.
    var isLast = false
    @ViewBuilder let content: Content

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        // The date is laid over the cards' margin.
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, DayList.dateWidth + DayList.columnSpacing)
            .overlay(alignment: .topLeading) { date }
            // Part of the row, so scrolling to it leaves the gap above it.
            .padding(.vertical, DayList.spacing)
            .overlay(alignment: .bottom) {
                // Faint, and only as wide as the cards, as a list's lines leave out its icons.
                if !isLast { Divider().opacity(0.6).padding(.leading, DayList.dateWidth + DayList.columnSpacing) }
            }
    }

    private var date: some View {
        VStack(spacing: 2) {
            Text(name ?? day.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption.weight(.medium))
                .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .fixedSize()
            Text(day.formatted(.dateTime.day()))
                .font(.title2.weight(isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(width: 32, height: 32)
                .background { if isToday { Circle().fill(.tint) } }
        }
        .frame(width: DayList.dateWidth)
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityAddTraits(.isHeader)
    }
}

enum DayList {
    static let spacing: CGFloat = 14
    static let dateWidth: CGFloat = 52
    static let columnSpacing: CGFloat = 12
}

/// A day's cards, as many side by side as fit.
struct DayCards<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
            ForEach(items) { card($0) }
        }
    }
}

/// An anime's cover with a line about one of its episodes.
struct DayCard<MenuItems: View>: View {
    let media: ALMedia
    let detail: String
    var status: ALListStatus? = nil
    /// How far into the episode it was left, 0…1.
    var progress: Double? = nil
    var isDimmed = false
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems
    @Environment(\.titleLanguage) private var titleLanguage
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AnimeCover(media: media)
                    .frame(width: 56, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text(media.title.display(titleLanguage))
                        .font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let status {
                        Label(status.label, systemImage: status.systemImage).font(.caption2).foregroundStyle(.tint)
                    }
                    if let progress {
                        ProgressView(value: min(max(progress, 0), 1))
                            .progressViewStyle(.linear)
                            .controlSize(.mini)
                            .frame(maxWidth: 140)
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.quaternary.opacity(isHovered ? 0.8 : 0.4), in: RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius))
            .opacity(isDimmed ? 0.7 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { menu() }
    }
}

nonisolated extension ALMedia {
    /// "Ep 11 of 12"; nothing for a film.
    func episodeLabel(_ episode: Int?) -> String? {
        guard let episode, !isMovie else { return nil }
        return episodes.map { "Ep \(episode) of \($0)" } ?? "Ep \(episode)"
    }
}
