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
                            // By place: `ViewThatFits` ends the app when two have the same id.
                            let details = summary.details
                            ForEach(details.indices, id: \.self) { Text(details[$0]).fixedSize() }
                        }
                        .font(.caption)
                        .monospacedDigit()
                        // Grey is hard to read on glass over a picture.
                        .foregroundStyle(.primary.opacity(0.8))
                        .layoutPriority(1)
                    }
                    .lineLimit(1)
                    ProgressView(value: Double(summary.percent ?? 0) / 100)
                        .tint(summary.waitsFor != nil ? Color.secondary : .accentColor)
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
    var details: [String] { DownloadState.details(percent: percent, waitsFor: waitsFor, rate: rate, timeLeft: timeLeft) }
}
