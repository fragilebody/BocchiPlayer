//
//  TouchDayCard.swift
//  BocchiPlayer (iOS)
//
//  An anime on a day of Schedule or History: its cover with a line about one of its episodes.
//

import SwiftUI
import KitaCore

struct TouchDayCard<MenuItems: View>: View {
    let media: ALMedia
    let detail: String
    var status: ALListStatus?
    /// How far into the episode it was left, 0…1.
    var progress: Double?
    var isDimmed = false
    let action: () -> Void
    @ViewBuilder let menu: MenuItems
    @Environment(\.titleLanguage) private var titleLanguage
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AnimeCover(media: media)
                    .frame(width: 50, height: 75)
                    .clipShape(.rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text(media.title.display(titleLanguage)).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if let status {
                        Label(status.label, systemImage: status.systemImage)
                            .font(.caption2)
                            .labelIconToTitleSpacing(4)
                            .foregroundStyle(.tint)
                    }
                    if let progress { ProgressView(value: progress).frame(maxWidth: 160).padding(.top, 2) }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .opacity(isDimmed && contrast == .standard ? 0.7 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu { menu }
    }
}

/// A day's cards, as many side by side as fit.
struct TouchDayCards<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                ForEach(items) { card($0) }
            }
        } else {
            // Not lazy: inside the page's lazy stack its height kept being guessed anew, and scrolling never settled.
            VStack(alignment: .leading, spacing: 16) { ForEach(items) { card($0) } }
        }
    }
}
