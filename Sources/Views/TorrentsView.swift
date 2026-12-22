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
    typealias Row = TorrentManager.Row

    @ObservedObject private var manager = TorrentManager.shared
    @Environment(\.isPageCovered) private var isCovered
    @State private var selection: Set<String> = []
    /// Empty keeps the manager's own order: what is downloading first.
    @State private var sortOrder: [KeyPathComparator<Row>] = []
    /// The torrents the user is asked about: whether to remove them, and with their files or not.
    @State private var removing: Removal?
    /// The ones that would lose their files at the next launch, if the user agrees.
    @State private var unkeeping: [Row] = []

    var body: some View {
        Group {
            if manager.rows.isEmpty {
                ContentUnavailableView("No Torrents", systemImage: "arrow.up.arrow.down.circle",
                                       description: Text("Torrents you stream or keep on disk show up here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
        }
        .navigationTitle("Torrents")
        .navigationSubtitle(subtitle)
        .toolbar { if !isCovered { toolbar } }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .confirmationDialog(removing?.title ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { removal in
            if removal.hasFiles {
                Button(removal.isOne ? "Remove Torrent and Files" : "Remove Torrents and Files", role: .destructive) {
                    remove(removal, deleteFiles: true)
                }
                Button(removal.isOne ? "Remove Torrent Only" : "Remove Torrents Only") { remove(removal, deleteFiles: false) }
            } else {
                Button(removal.isOne ? "Remove Torrent" : "Remove Torrents", role: .destructive) { remove(removal, deleteFiles: true) }
            }
        } message: { Text($0.message) }
        .confirmationDialog(unkeeping.count == 1 ? "Stop keeping “\(unkeeping[0].name)” on disk?" : "Stop keeping \(unkeeping.count) torrents on disk?",
                            isPresented: Binding(get: { !unkeeping.isEmpty }, set: { if !$0 { unkeeping = [] } }),
                            presenting: unkeeping) { rows in
            Button("Stop Keeping", role: .destructive) { rows.forEach { manager.setKeep(false, $0.hash) } }
        } message: { _ in
            Text("The files are deleted the next time you open BocchiPlayer, because Settings ▸ Torrents is set not to keep streamed files.")
        }
        .onAppear { TorrentManager.shared.start() }
    }

    private var table: some View {
        Table(sortOrder.isEmpty ? manager.rows : manager.rows.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if row.keep {
                            Image(systemName: "internaldrive").foregroundStyle(.secondary).help("Kept on disk")
                                .accessibilityLabel("Kept on disk")
                        }
                        Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                    }
                    ProgressView(value: row.status.progress).progressViewStyle(.linear).controlSize(.small).tint(tint(row))
                }
                .padding(.vertical, 2)
            }
            .width(min: 220, ideal: 420)
            TableColumn("Status", value: \.status.progress) { row in
                Text(stateLabel(row)).foregroundStyle(row.status.errorMessage == nil ? .secondary : Color.red)
                    .lineLimit(1).help(stateLabel(row))
            }
            .width(min: 70, ideal: 110)
            TableColumn("Size", value: \.status.totalWanted) { row in number(bytes(row.status.totalWanted)) }
                .width(min: 60, ideal: 80)
            TableColumn("Down", value: \.status.downloadRate) { row in number(rate(row.status.downloadRate)) }
                .width(min: 60, ideal: 80)
            TableColumn("Up", value: \.status.uploadRate) { row in number(rate(row.status.uploadRate)) }
                .width(min: 60, ideal: 80)
            TableColumn("Peers", value: \.status.peers) { row in
                number("\(row.status.seeds)/\(row.status.peers)").help("Seeds / peers")
            }
            .width(min: 45, ideal: 60)
            TableColumn("Ratio", value: \.status.ratio) { row in
                number(row.status.ratio.formatted(.number.precision(.fractionLength(2))))
            }
            .width(min: 40, ideal: 50)
        }
        .contextMenu(forSelectionType: String.self) { hashes in
            menu(rows(hashes))
        } primaryAction: { hashes in
            if let mediaId = rows(hashes).first?.mediaId { BocchiNavigation.shared.show(mediaId: mediaId) }
        }
        .onDeleteCommand { askToRemove(rows(selection)) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        let selected = rows(selection)
        ToolbarItem(placement: .primaryAction) {
            Button { BocchiRouter.shared.isShowingOpenMagnet = true } label: { Label("Open Magnet Link…", systemImage: "plus") }
                .help("Open Magnet Link…")
        }
        ToolbarGroupSpacer()
        ToolbarItemGroup(placement: .primaryAction) {
            if Self.canResume(selected) {
                Button { resume(selected) } label: { Label("Resume", systemImage: "play") }
                    .help("Resume")
            } else {
                Button { pause(selected) } label: { Label("Pause", systemImage: "pause") }
                    .help("Pause")
                    .disabled(selected.isEmpty)
            }
            Button { askToRemove(selected) } label: { Label("Remove…", systemImage: "trash") }
                .help("Remove…")
                .disabled(selected.isEmpty)
        }
    }

    @ViewBuilder
    private func menu(_ rows: [Row]) -> some View {
        if !rows.isEmpty {
            if rows.contains(where: \.status.isPaused) { Button("Resume") { resume(rows) } }
            if rows.contains(where: { !$0.status.isPaused }) { Button("Pause") { pause(rows) } }
            Toggle("Keep on Disk", isOn: Binding(get: { rows.allSatisfy(\.keep) }, set: { setKeep($0, rows) }))
            Divider()
            if let mediaId = Self.anime(of: rows) {
                Button("Show Anime") { BocchiNavigation.shared.show(mediaId: mediaId) }
            }
            Button("Show in Finder") { Self.showInFinder(rows) }
                // The drive isn't connected, or nothing was downloaded yet.
                .disabled(rows.allSatisfy { manager.itemsOnDisk(of: $0.hash).isEmpty })
            Button(rows.count == 1 ? "Copy Magnet Link" : "Copy Magnet Links") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rows.map(Self.magnet).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button("Remove…", role: .destructive) { askToRemove(rows) }
        }
    }

    private func rows(_ hashes: Set<String>) -> [Row] { manager.rows.filter { hashes.contains($0.hash) } }

    /// The button resumes when everything picked is paused, and pauses otherwise.
    static func canResume(_ rows: [Row]) -> Bool { !rows.isEmpty && rows.allSatisfy(\.status.isPaused) }

    private func pause(_ rows: [Row]) { rows.forEach { manager.pause($0.hash) } }
    private func resume(_ rows: [Row]) { rows.forEach { manager.resume($0.hash) } }

    private func askToRemove(_ rows: [Row]) {
        removing = rows.isEmpty ? nil : Removal(rows: rows, hasFiles: rows.contains { manager.knowsFiles($0.hash) })
    }

    private func remove(_ removal: Removal, deleteFiles: Bool) {
        for row in removal.rows { manager.remove(row.hash, deleteFiles: deleteFiles) }
        selection.subtract(removal.rows.map(\.hash))
    }

    /// What the question before removing says.
    struct Removal {
        var rows: [Row]
        /// Whether any of them knows its files. Without, there is nothing to choose.
        var hasFiles: Bool

        var isOne: Bool { rows.count == 1 }

        var title: String { isOne ? "Remove “\(rows[0].name)”?" : "Remove \(rows.count) torrents?" }

        var message: String {
            guard hasFiles else { return "Nothing was downloaded yet." }
            let bytes = rows.reduce(0) { $0 + $1.status.totalWantedDone }
            let size = bytes > 0 ? "\(isOne ? "It has" : "They have") \(bytes.formatted(.byteCount(style: .file))) on disk. " : ""
            return size + (isOne ? "Removing only the torrent stops downloading and sharing it, and leaves its files where they are. "
                                 : "Removing only the torrents stops downloading and sharing them, and leaves their files where they are. ")
                + "Deleted files don't go to the Trash."
        }
    }

    private func setKeep(_ keep: Bool, _ rows: [Row]) {
        if !keep, !BocchiSettings.shared.keepFiles { unkeeping = rows } else { rows.forEach { manager.setKeep(keep, $0.hash) } }
    }

    /// The anime all of `rows` are for.
    static func anime(of rows: [Row]) -> Int? {
        Set(rows.map(\.mediaId)).count == 1 ? rows[0].mediaId : nil
    }

    static func magnet(_ row: Row) -> String {
        TorrentRanker.magnet(hash: row.hash, name: row.name, trackers: TrackerScraper.defaultTrackers)
    }

    static func showInFinder(_ rows: [Row]) {
        let items = rows.flatMap { TorrentManager.shared.itemsOnDisk(of: $0.hash) }
        if !items.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(items) }
    }

    private var subtitle: String {
        let down = manager.rows.reduce(0) { $0 + $1.status.downloadRate }
        let up = manager.rows.reduce(0) { $0 + $1.status.uploadRate }
        return manager.rows.isEmpty ? "" : "\(rate(down)) down, \(rate(up)) up"
    }

    private func number(_ text: String) -> some View {
        Text(text).monospacedDigit().foregroundStyle(.secondary)
    }

    private func tint(_ row: Row) -> Color {
        if row.status.errorMessage != nil { return .red }
        if row.status.isPaused { return .gray }
        return row.status.progress >= 1 ? .green : .accentColor
    }

    private func stateLabel(_ row: Row) -> String {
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

    private func bytes(_ n: Int64) -> String { n > 0 ? n.formatted(.byteCount(style: .file)) : "–" }
    private func rate(_ n: Int) -> String { n > 0 ? Int64(n).formatted(.byteCount(style: .file)) + "/s" : "–" }
}
