//
//  LibraryStore.swift
//  BocchiPlayer
//
//  What the Library remembers: the folders and files the user added, what they took off the list, the
//  anime they chose for files, and every video found with the episode it is. Files whose drive isn't
//  connected are known from here. Nothing in this file touches the videos themselves.
//

import Foundation

/// A video on disk, as last seen.
nonisolated struct LibraryRecord: Codable, Equatable, Sendable {
    /// The library folder it was found in; its own path when it was added by itself.
    var root: String
    var size: Int64
    /// When it came to be there.
    var added: Date
    var match: FileIdentifier.Match?
    /// Kept on disk by a torrent that hasn't finished it.
    var isUnfinished: Bool?
    /// When its anime was last looked for and not found.
    var triedAt: Date?
}

@MainActor
final class LibraryStore {
    private struct Stored: Codable {
        var folders: [String] = []
        var files: [String] = []
        var removed: Set<String> = []
        var choices: [String: Int] = [:]
        var records: [String: LibraryRecord] = [:]
    }

    /// What a choice of "none of these" is kept as.
    static let noAnime = 0

    private let file: URL?
    private var state = Stored()

    /// - Parameter file: nil keeps it in memory only (tests).
    init(file: URL? = LibraryStore.defaultFile) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            state = try JSONDecoder().decode(Stored.self, from: data)
        } catch {
            // Written over at the next change, so a copy is kept to look at.
            try? data.write(to: file.appendingPathExtension("unreadable"))
        }
    }

    nonisolated static var defaultFile: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("library-files.json")
    }

    /// Folders the user added, in order.
    var folders: [String] { state.folders }
    /// Videos the user added by themselves.
    var files: [String] { state.files }
    /// Videos taken off the list that are still in a library folder.
    var removed: Set<String> { state.removed }
    var records: [String: LibraryRecord] { state.records }

    // MARK: - Adding and removing

    func add(folders: [String], files: [String]) {
        for folder in folders {
            if !state.folders.contains(folder) { state.folders.append(folder) }
            // Added again, it shows everything it holds.
            state.removed = state.removed.filter { !Self.isInside($0, folder) }
        }
        for file in files {
            if !state.files.contains(file) { state.files.append(file) }
            state.removed.remove(file)
        }
        save()
    }

    /// Takes a folder and what was found in it off the list.
    func removeFolder(_ folder: String) {
        state.folders.removeAll { $0 == folder }
        state.records = state.records.filter { $0.value.root != folder }
        state.removed = state.removed.filter { !Self.isInside($0, folder) }
        save()
    }

    /// Takes videos off the list. The files stay where they are.
    func removeFiles(_ paths: Set<String>) {
        for path in paths {
            // It may be in a library folder too, or left by a torrent: the next scan would list it again.
            state.removed.insert(path)
            state.records[path] = nil
        }
        state.files.removeAll { paths.contains($0) }
        save()
    }

    /// The files are gone. Unlike `removeFiles`, one that comes back is listed again.
    func forget(_ paths: Set<String>) {
        state.records = state.records.filter { !paths.contains($0.key) }
        save()
    }

    func setRecords(_ records: [String: LibraryRecord]) {
        guard records != state.records else { return }
        state.records = records
        save()
    }

    // MARK: - Choices

    /// The anime the user chose for files of this name (`noAnime`: none).
    func choice(path: String, name: FileName) -> Int? { state.choices[Self.choiceKey(path: path, name: name)] }

    func choose(_ mediaId: Int, path: String, name: FileName) {
        state.choices[Self.choiceKey(path: path, name: name)] = mediaId
        save()
    }

    /// Files of one show share a choice; one that names no show has its own.
    static func choiceKey(path: String, name: FileName) -> String { name.show?.key ?? "path:" + path }

    // MARK: - Internals

    nonisolated static func isInside(_ path: String, _ folder: String) -> Bool {
        path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}
