//
//  OpenMagnetSheet.swift
//  BocchiPlayer
//

import SwiftUI
import TorrentKit

/// File ▸ Open Magnet Link…: plays a torrent without going through an anime's page.
struct OpenMagnetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    private var isValid: Bool { TorrentEngine.infoHash(ofMagnet: link.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Open Magnet Link")
                .font(.headline)
            Text("Plays the largest video in the torrent.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Magnet link", text: $link, prompt: Text("magnet:?xt=urn:btih:…"), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .padding(.top, 6)
                .onSubmit(play)
        }
        .padding(20)
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Play", action: play)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .onAppear {
            if let pasted = NSPasteboard.general.string(forType: .string), pasted.hasPrefix("magnet:") { link = pasted }
        }
    }

    private func play() {
        guard isValid else { return }
        dismiss()
        BocchiRouter.shared.play(magnet: link)
    }
}
