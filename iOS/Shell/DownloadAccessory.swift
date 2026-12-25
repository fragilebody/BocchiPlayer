//
//  DownloadAccessory.swift
//  BocchiPlayer (iOS)
//
//  The bar over the tabs while something is kept on disk: what, and how far it is. Leads to the torrents.
//

import SwiftUI
import KitaCore

struct DownloadAccessory: ViewModifier {
    private let downloads = ShownDownloads.shared

    func body(content: Content) -> some View {
        content.tabViewBottomAccessory(isEnabled: downloads.isDownloading) { DownloadBar() }
    }
}

private struct DownloadBar: View {
    private let downloads = ShownDownloads.shared

    var body: some View {
        let summary = downloads.summary
        Button(action: TouchNavigation.shared.showTorrents) {
            HStack(spacing: 10) {
                picture(summary.media)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(summary.title).font(.footnote.weight(.semibold))
                        Spacer(minLength: 0)
                        ViewThatFits(in: .horizontal) {
                            ForEach(summary.details, id: \.self) { Text($0).fixedSize() }
                        }
                        .font(.caption)
                        .monospacedDigit()
                        // Grey is hard to read on glass over a picture.
                        .foregroundStyle(.primary.opacity(0.8))
                        .layoutPriority(1)
                    }
                    .lineLimit(1)
                    ProgressView(value: Double(summary.percent ?? 0) / 100)
                        .tint(summary.isWaiting ? Color.secondary : .accentColor)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 18)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The bar has one height.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityShowsLargeContentViewer { Label(summary.title, systemImage: "arrow.down.circle") }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Keeping \(summary.title) on disk")
        .accessibilityValue(summary.details.first ?? "")
        .accessibilityHint("Shows the torrents")
    }

    @ViewBuilder private func picture(_ media: ALMedia?) -> some View {
        if let media {
            AnimeCover(media: media).frame(width: 24, height: 36).clipShape(.rect(cornerRadius: 4))
        } else {
            Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(.tint).frame(width: 28)
        }
    }
}

private extension ShownDownloads.Summary {
    /// "34% · 6 MB/s · 4 min left", then with less of it for when there is no room.
    var details: [String] {
        let percent = percent.map { "\($0)%" }
        if isWaiting { return [[percent, "Waiting for Wi-Fi"], ["Waiting for Wi-Fi"]].map(Self.line) }
        guard let percent else { return ["Starting…"] }
        return [[percent, rate, timeLeft], [percent, timeLeft], [percent]].map(Self.line)
    }

    private static func line(_ parts: [String?]) -> String { parts.compactMap(\.self).joined(separator: " · ") }
}
