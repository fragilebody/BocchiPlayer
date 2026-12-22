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
        .accessibilityLabel(DayList.spokenDate(day))
        .accessibilityAddTraits(.isHeader)
    }
}

enum DayList {
    static let spacing: CGFloat = 14
    static let dateWidth: CGFloat = 52
    static let columnSpacing: CGFloat = 12

    /// "Today, Monday, December 21"
    static func spokenDate(_ day: Date, calendar: Calendar = .current) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if calendar.isDateInToday(day) { return "Today, \(date)" }
        return calendar.isDateInYesterday(day) ? "Yesterday, \(date)" : date
    }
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
        let title = media.title.display(titleLanguage)
        Button(action: action) {
            HStack(spacing: 12) {
                AnimeCover(media: media)
                    .frame(width: 56, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                DayCardCaption(title: title, detail: detail, status: status, progress: progress)
            }
            .padding(8)
            .background(.quaternary.opacity(isHovered ? 0.8 : 0.4), in: RoundedRectangle(cornerRadius: AppConstants.Layout.cardCornerRadius))
            .opacity(isDimmed ? 0.7 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isOver in
            isHovered = isOver
            PagePreloader.shared.pointer(isOver: isOver, .media(media.id))
        }
        .contextMenu { menu() }
        .accessibilityLabel([title, detail, status?.label].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A day card's lines, centered beside the cover. Drawn in one piece, as the posters' are
/// (`AnimeCardCaption`): dozens come into view each second of scrolling.
private struct DayCardCaption: View {
    let title: String
    let detail: String
    let status: ALListStatus?
    let progress: Double?
    @Environment(\.colorScheme) private var colorScheme

    private typealias Caption = AnimeCardCaption
    private static let spacing: CGFloat = 4
    private static let statusFont = NSFont.preferredFont(forTextStyle: .caption2)
    private static var statusIcons: [ALListStatus: NSImage] = [:]

    var body: some View {
        Canvas { context, size in
            let titleLines: CGFloat = Caption.wraps(title, Caption.titleFont, width: size.width) ? 2 : 1
            let titleHeight = titleLines * Caption.lineHeights.title
            let detailHeight = Caption.lineHeights.detail
            var height = titleHeight + Self.spacing + detailHeight
            if status != nil { height += Self.spacing + detailHeight }
            if progress != nil { height += 2 * Self.spacing + 4 }
            var y = ((size.height - height) / 2).rounded()
            Caption.withAppKit(context, colorScheme) {
                Caption.draw(title, Caption.titleFont, .labelColor, in: CGRect(x: 0, y: y, width: size.width, height: titleHeight + 3))
                y += titleHeight + Self.spacing
                Caption.draw(detail, Caption.detailFont, .secondaryLabelColor, in: CGRect(x: 0, y: y, width: size.width, height: detailHeight + 3))
                y += detailHeight + Self.spacing
                if let status {
                    if let icon = Self.icon(status) {
                        icon.draw(in: CGRect(x: 0, y: y + ((detailHeight - icon.size.height) / 2).rounded(), width: icon.size.width, height: icon.size.height),
                                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                    Caption.draw(status.label, Self.statusFont, .controlAccentColor, in: CGRect(x: 18, y: y, width: size.width - 18, height: detailHeight + 3))
                    y += detailHeight + Self.spacing
                }
            }
            if let progress {
                let track = CGRect(x: 0, y: y + Self.spacing, width: min(size.width, 140), height: 4)
                context.fill(Capsule().path(in: track), with: .color(.primary.opacity(0.12)))
                let done = max(track.height, track.width * min(max(progress, 0), 1))
                context.fill(Capsule().path(in: CGRect(origin: track.origin, size: CGSize(width: done, height: track.height))), with: .color(.accentColor))
            }
        }
        .frame(height: 84)
    }

    private static func icon(_ status: ALListStatus) -> NSImage? {
        if let made = statusIcons[status] { return made }
        let look = NSImage.SymbolConfiguration(textStyle: .caption2).applying(.init(paletteColors: [.controlAccentColor]))
        let icon = NSImage(systemSymbolName: status.systemImage, accessibilityDescription: nil)?.withSymbolConfiguration(look)
        statusIcons[status] = icon
        return icon
    }
}

nonisolated extension ALMedia {
    /// "Ep 11 of 12"; nothing for a film.
    func episodeLabel(_ episode: Int?) -> String? {
        guard let episode, !isMovie else { return nil }
        return episodes.map { "Ep \(episode) of \($0)" } ?? "Ep \(episode)"
    }
}
