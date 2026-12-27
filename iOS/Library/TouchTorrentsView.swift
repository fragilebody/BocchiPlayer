//
//  TouchTorrentsView.swift
//  BocchiPlayer (iOS)
//
//  The torrents: how far each is, and pausing or removing it.
//

import SwiftUI
import KitaCore
import TorrentKit

struct TouchTorrentsView: View {
    @ObservedObject private var manager = TorrentManager.shared
    @State private var removing: TorrentRemoval?
    @State private var unkeeping: TorrentManager.Row?

    var body: some View {
        List {
            CopySection()
            ForEach(manager.rows) { row in
                TorrentLine(row: row)
                .contentShape(.rect)
                .contextMenu {
                    pauseButton(row)
                    keepButton(row)
                    if let mediaId = row.mediaId {
                        Button("Show Anime", systemImage: "info.circle") { BocchiNavigation.shared.show(mediaId: mediaId) }
                    }
                    Button("Copy Magnet Link", systemImage: "link") { UIPasteboard.general.string = row.magnet }
                    Button("Remove…", systemImage: "trash", role: .destructive) { ask(row) }
                }
                .swipeActions(allowsFullSwipe: false) {
                    // Not a destructive one: the row would go before the user has answered.
                    Button("Remove", systemImage: "trash") { ask(row) }.tint(.red)
                    pauseButton(row)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if manager.rows.isEmpty, MacCopies.shared.copies.isEmpty {
                ContentUnavailableView("No Torrents", systemImage: BocchiSection.torrents.systemImage,
                                       description: Text("Torrents you stream or keep show up here."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Open Magnet Link…", systemImage: "plus") { BocchiRouter.shared.isShowingOpenMagnet = true }
            }
        }
        .alert(removing?.title ?? "", item: $removing) { removal in
            if removal.hasFiles {
                Button("Remove Torrent and Files", role: .destructive) { remove(removal, deleteFiles: true) }
                Button("Remove Torrent Only") { remove(removal, deleteFiles: false) }
            } else {
                Button("Remove Torrent", role: .destructive) { remove(removal, deleteFiles: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        .alert("Stop keeping “\(unkeeping?.name ?? "")”?", item: $unkeeping) { row in
            Button("Stop Keeping", role: .destructive) { manager.setKeep(false, row.hash) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its files are deleted the next time the app opens.") }
    }

    private func pauseButton(_ row: TorrentManager.Row) -> some View {
        // One that waits for Wi-Fi goes on by itself.
        let isPaused = row.status.isPaused && !row.isWaiting
        return Button(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play" : "pause") {
            if isPaused { manager.resume(row.hash) } else { manager.pause(row.hash) }
        }
    }

    private func keepButton(_ row: TorrentManager.Row) -> some View {
        Toggle("Keep on Disk", systemImage: "square.and.arrow.down", isOn: Binding(get: { row.keep }, set: { keep in
            if !keep, !BocchiSettings.shared.keepFiles { unkeeping = row } else { manager.setKeep(keep, row.hash) }
        }))
    }

    private func ask(_ row: TorrentManager.Row) { removing = TorrentRemoval(rows: [row], hasFiles: manager.knowsFiles(row.hash)) }

    private func remove(_ removal: TorrentRemoval, deleteFiles: Bool) {
        for row in removal.rows { manager.remove(row.hash, deleteFiles: deleteFiles) }
    }
}

/// What is copied from the user's Mac, by anime.
private struct CopySection: View {
    private let copies = MacCopies.shared

    var body: some View {
        let ids = copies.copies.map(\.file.mediaId).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        if !ids.isEmpty {
            Section("From Your Mac") {
                ForEach(ids, id: \.self) { id in
                    CopyLine(mediaId: id, files: copies.copies.map(\.file).filter { $0.mediaId == id })
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Stop", systemImage: "xmark") { copies.stop { $0.mediaId == id } }.tint(.red)
                        }
                        .contextMenu {
                            Button("Show Anime", systemImage: "info.circle") { BocchiNavigation.shared.show(mediaId: id) }
                            Button("Stop Copying", systemImage: "xmark.circle", role: .destructive) { copies.stop { $0.mediaId == id } }
                        }
                }
            }
        }
    }
}

private struct CopyLine: View {
    let mediaId: Int
    let files: [SharedFile]
    private let copies = MacCopies.shared

    var body: some View {
        let done = files.reduce(0) { $0 + (copies.done[$1.id] ?? 0) }, size = files.reduce(0) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 7) {
            Text(AnimeCatalog.shared.cached(mediaId)?.title.display(BocchiSettings.titleLanguage) ?? "Anime").font(.subheadline).lineLimit(2)
            ProgressView(value: Double(done) / Double(max(size, 1))).tint(copies.isWaiting ? Color.secondary : .accentColor)
            HStack(spacing: 10) {
                Text(copies.isWaiting ? "Waiting for your Mac" : files.count == 1 ? "Episode \(files[0].episode)" : "\(files.count) episodes left")
                Spacer(minLength: 0)
                Text("\(done.formatted(.byteCount(style: .file))) of \(size.formatted(.byteCount(style: .file)))")
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct TorrentLine: View {
    let row: TorrentManager.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(row.name).font(.subheadline).lineLimit(2).truncationMode(.middle)
            ProgressView(value: row.status.progress).tint(row.tint)
            HStack(spacing: 10) {
                Text(row.stateLabel).foregroundStyle(row.status.errorMessage == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red)).lineLimit(2)
                Spacer(minLength: 0)
                if row.status.downloadRate > 0 { rate(row.status.downloadRate, "arrow.down", "Down") }
                if row.status.uploadRate > 0 { rate(row.status.uploadRate, "arrow.up", "Up") }
                if row.status.totalWanted > 0 { Text(row.status.totalWanted.formatted(.byteCount(style: .file))) }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func rate(_ bytes: Int, _ symbol: String, _ label: String) -> some View {
        // Not a label: a list makes room for its icon and starts the line between rows after it.
        HStack(spacing: 2) {
            Image(systemName: symbol).imageScale(.small)
            Text("\(Int64(bytes).formatted(.byteCount(style: .file)))/s")
        }
        .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) \(Int64(bytes).formatted(.byteCount(style: .file))) per second")
    }
}

/// Plays a torrent without going through an anime's page.
struct TouchMagnetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    private var isValid: Bool { TorrentEngine.infoHash(ofMagnet: link.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Magnet link", text: $link, prompt: Text("magnet:?xt=urn:btih:…"), axis: .vertical)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { if let pasted = $0.first { link = pasted } }
                        .buttonBorderShape(.capsule)
                } footer: {
                    Text("Plays the largest video in the torrent.")
                }
            }
            .navigationTitle("Open Magnet Link")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .close) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Play") {
                        dismiss()
                        BocchiRouter.shared.play(magnet: link)
                    }
                    .disabled(!isValid)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
