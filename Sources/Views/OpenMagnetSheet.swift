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
        VStack(alignment: .leading, spacing: 12) {
            Text("Open Magnet Link")
                .font(.headline)
            TextField("magnet:?xt=urn:btih:…", text: $link, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .frame(width: 460)
                .onSubmit(play)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Play", action: play)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .padding(20)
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
