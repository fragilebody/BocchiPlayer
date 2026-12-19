//
//  TorrentsView.swift
//  BocchiPlayer
//
//  The torrent manager (Shiru's Torrent Manager page): every torrent in the session with its
//  progress, speeds, peers and ratio.
//

import SwiftUI
import KitaCore
import TorrentKit

struct TorrentsView: View {
    @ObservedObject private var manager = TorrentManager.shared
    @State private var selection: Set<String> = []
    @State private var removing: TorrentManager.Row?

    var body: some View {
        Group {
            if manager.rows.isEmpty {
                ContentUnavailableView("No torrents", systemImage: "arrow.up.arrow.down.circle",
                                       description: Text("Torrents you stream or keep on disk show up here."))
            } else {
                Table(manager.rows, selection: $selection) {
                    TableColumn("Name") { row in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if row.keep { Image(systemName: "internaldrive").foregroundStyle(.tint).help("Kept on disk") }
                                Text(row.name).lineLimit(1).truncationMode(.middle)
                            }
                            ProgressView(value: row.status.progress).progressViewStyle(.linear).tint(tint(row))
                        }
                    }
                    .width(min: 260, ideal: 420)
                    TableColumn("State") { row in Text(stateLabel(row)).foregroundStyle(.secondary) }
                        .width(110)
                    TableColumn("Size") { row in Text(bytes(row.status.totalWanted)).monospacedDigit() }
                        .width(80)
                    TableColumn("↓") { row in Text(rate(row.status.downloadRate)).monospacedDigit() }
                        .width(80)
                    TableColumn("↑") { row in Text(rate(row.status.uploadRate)).monospacedDigit() }
                        .width(80)
                    TableColumn("Peers") { row in Text("\(row.status.seeds)/\(row.status.peers)").monospacedDigit().help("Seeds / peers") }
                        .width(60)
                    TableColumn("Ratio") { row in Text(String(format: "%.2f", row.status.ratio)).monospacedDigit() }
                        .width(50)
                }
                .contextMenu(forSelectionType: String.self) { hashes in
                    if let hash = hashes.first, let row = manager.rows.first(where: { $0.hash == hash }) {
                        menu(row)
                    }
                }
            }
        }
        .navigationTitle("Torrents")
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove and Delete Files", role: .destructive) {
                if let row = removing { manager.remove(row.hash, deleteFiles: true) }
            }
            Button("Remove, Keep Files") {
                if let row = removing { manager.remove(row.hash, deleteFiles: false) }
            }
        }
        .onAppear { TorrentManager.shared.start() }
    }

    @ViewBuilder
    private func menu(_ row: TorrentManager.Row) -> some View {
        if row.status.isPaused {
            Button("Resume") { manager.resume(row.hash) }
        } else {
            Button("Pause") { manager.pause(row.hash) }
        }
        Toggle("Keep on Disk", isOn: Binding(get: { row.keep }, set: { manager.setKeep($0, row.hash) }))
        if let mediaId = row.mediaId {
            Button("Show Anime") { BocchiNavigation.shared.show(mediaId: mediaId) }
        }
        Button("Show in Finder") {
            let url = row.savePath.appendingPathComponent(row.name)
            NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: url.path) ? url : row.savePath])
        }
        Button("Copy Magnet Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("magnet:?xt=urn:btih:\(row.hash)", forType: .string)
        }
        Divider()
        Button("Remove…", role: .destructive) { removing = row }
    }

    private func tint(_ row: TorrentManager.Row) -> Color {
        if row.status.errorMessage != nil { return .red }
        if row.status.isPaused { return .gray }
        return row.status.progress >= 1 ? .green : .accentColor
    }

    private func stateLabel(_ row: TorrentManager.Row) -> String {
        if let error = row.status.errorMessage { return error }
        switch row.status.state {
        case .checkingFiles, .checkingResumeData: return "Checking"
        case .downloadingMetadata: return "Getting file list"
        case .downloading: return "\(Int(row.status.progress * 100))%"
        case .finished: return "Finished"
        case .seeding: return "Seeding"
        case .paused: return row.status.progress >= 1 ? "Done" : "Paused"
        }
    }

    private func bytes(_ n: Int64) -> String { n > 0 ? ByteCountFormatter.string(fromByteCount: n, countStyle: .file) : "–" }
    private func rate(_ n: Int) -> String { n > 0 ? ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) + "/s" : "–" }
}
