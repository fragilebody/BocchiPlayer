//
//  LibraryFoldersSheet.swift
//  BocchiPlayer
//

import SwiftUI
import KitaCore

/// File ▸ Library Folders…: the folders whose videos the Library shows.
struct LibraryFoldersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?
    private let library = LibraryModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Library Folders").font(.headline)
            Text("Videos in these folders show up in the Library, also when they are added later.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List(selection: $selection) {
                row(library.downloadFolder, note: "Downloads", isConnected: LibraryScanner.isReachable(library.downloadFolder)).selectionDisabled()
                ForEach(library.folders) { folder in
                    row(folder.path, note: nil, isConnected: folder.isConnected).tag(folder.path)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)]) }
                                .disabled(!folder.isConnected)
                            Button("Remove") { library.removeFolder(folder.path) }
                        }
                }
            }
            .frame(height: 200)
            .padding(.top, 6)
            HStack(spacing: 6) {
                Button { LibraryActions.add() } label: { Image(systemName: "plus").frame(width: 14, height: 14) }
                    .help("Add videos or folders")
                    .accessibilityLabel("Add")
                Button { if let selection { library.removeFolder(selection) }; selection = nil } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                    .help("Take the folder off this list. Its files stay where they are.")
                    .accessibilityLabel("Remove")
                    .disabled(selection == nil)
                Spacer()
                Text("Removing a folder doesn't delete its files.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 520)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func row(_ path: String, note: String?, isConnected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent)
                Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let label = isConnected ? note : "Not connected" { Text(label).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .opacity(isConnected ? 1 : 0.5)
    }
}
