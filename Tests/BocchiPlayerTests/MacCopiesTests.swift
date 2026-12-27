//
//  MacCopiesTests.swift
//  BocchiPlayerTests
//
//  Copying episodes from the Mac, over a real connection on this machine.
//

import Foundation
import os
import Testing
@testable import BocchiPlayer

@MainActor
@Suite(.serialized)
struct MacCopiesTests {
    /// The iPhone's side, with folders of its own.
    @MainActor private final class Phone {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacCopies-\(UUID().uuidString)")
        let library: TorrentLibrary
        var copies: MacCopies!
        /// What the Mac shares. None while it is away.
        var shared: [SharedFile] = []
        var space: Int64 = 1 << 40
        var finished: [String: SharedFile] = [:]
        var failures: [String] = []
        /// What was on disk each time the Mac was called.
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        private let mac: DeviceFilesTests.Mac

        init(_ mac: DeviceFilesTests.Mac) throws {
            self.mac = mac
            shared = [mac.file]
            library = TorrentLibrary(folder: root, paths: StoredPaths(home: nil))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            relaunch()
        }

        var folder: URL { root.appendingPathComponent("Downloads/\(MacCopies.folderName)") }
        var stateFile: URL { root.appendingPathComponent("mac-copies.json") }
        var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

        func relaunch() {
            let (endpoint, keys, calls, root) = (mac.endpoint, mac.keys, calls, root)
            copies = MacCopies(stateFile: stateFile, surroundings: .init(
                downloads: { root.appendingPathComponent("Downloads") }, library: library,
                find: { [unowned self] wanted in
                    shared.first { $0.id == wanted.id }.map { file in
                        (file, {
                            let noted = (try? String(contentsOf: root.appendingPathComponent("left-files.json"), encoding: .utf8)) ?? ""
                            let parts = (try? FileManager.default.subpathsOfDirectory(atPath: root.path))?.contains { $0.hasSuffix(".part") } ?? false
                            calls.withLock { $0.append("\(noted.contains("A private name.mkv")) \(parts)") }
                            return DeviceConnection(to: endpoint, keys)
                        })
                    }
                },
                finished: { [unowned self] in finished[$0] = $1 }, space: { [unowned self] in space }, failed: { [unowned self] in failures.append($0) },
                pause: .milliseconds(50)))
        }

        func wait(for condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test func aCopyIsTheFileUnderItsName() async throws {
        let mac = try await DeviceFilesTests.Mac(), phone = try Phone(mac)
        #expect(phone.copies.copy([mac.file]))
        #expect(phone.copies.percent(mediaId: 7, episode: 1) == 0)
        #expect(phone.copies.rows.map(\.mediaId) == [7])
        try await phone.wait { phone.copies.copies.isEmpty }
        let url = phone.folder.appendingPathComponent("A private name.mkv")
        #expect(try Data(contentsOf: url) == mac.bytes)
        #expect(phone.files == ["A private name.mkv"])
        #expect(phone.finished == [url.path: mac.file])
        #expect(phone.library.leftFiles == [url.path: .init(mediaId: 7, isComplete: true)])
        #expect(phone.copies.rows.isEmpty && phone.failures.isEmpty)
        #expect(try JSONDecoder().decode([MacCopies.Copy].self, from: Data(contentsOf: phone.stateFile)).isEmpty)
    }

    /// The clean-up at launch deletes what nothing accounts for.
    @Test func aCopyIsNotedBeforeItsFirstByte() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 5_000_000), phone = try Phone(mac)
        phone.copies.copy([mac.file])
        try await phone.wait { phone.copies.copies.isEmpty }
        // Asked for the name, then for the bytes: noted by then, on disk, with an empty file at most.
        #expect(phone.calls.withLock { $0 } == ["false false", "true true"])
        let names = TorrentManager.names(ofFiles: phone.library.leftFiles.keys, in: phone.root.appendingPathComponent("Downloads"))
        #expect(names == [MacCopies.folderName])
    }

    @Test func aCopyGoesOnAfterARelaunch() async throws {
        let mac = try await DeviceFilesTests.Mac(), phone = try Phone(mac)
        phone.shared = []
        phone.copies.copy([mac.file])
        try await phone.wait { phone.copies.isWaiting }
        #expect(phone.copies.rows.first?.waitsFor == .mac)
        // As if it had been closed in the middle. The first bytes are other ones, to see that they are kept.
        let begun = Data(repeating: 1, count: 3_000_000)
        try begun.write(to: phone.folder.appendingPathComponent("A private name.mkv.part"))
        try JSONEncoder().encode([MacCopies.Copy(file: mac.file, name: "A private name.mkv")]).write(to: phone.stateFile)
        phone.relaunch()
        phone.copies.start()
        #expect(phone.copies.percent(mediaId: 7, episode: 1) == 33)
        try await phone.wait { phone.copies.isWaiting }
        phone.shared = [mac.file]
        phone.copies.goOn()
        try await phone.wait { phone.copies.copies.isEmpty }
        #expect(try Data(contentsOf: phone.folder.appendingPathComponent("A private name.mkv")) == begun + mac.bytes.dropFirst(begun.count))
    }

    @Test func aFileThatChangedOnTheMacIsCopiedAnew() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 2_000_000), phone = try Phone(mac)
        try Data(repeating: 1, count: 900_000).write(to: phone.folder.appendingPathComponent("A private name.mkv.part"))
        var before = mac.file
        before.added = .distantPast
        try JSONEncoder().encode([MacCopies.Copy(file: before, name: "A private name.mkv")]).write(to: phone.stateFile)
        phone.copies.start()
        try await phone.wait { phone.copies.copies.isEmpty }
        #expect(try Data(contentsOf: phone.folder.appendingPathComponent("A private name.mkv")) == mac.bytes)
    }

    @Test func aStoppedCopyLeavesNothing() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 30_000_000), phone = try Phone(mac)
        phone.copies.copy([mac.file])
        try await phone.wait { phone.files == ["A private name.mkv.part"] }
        phone.copies.stop { $0.mediaId == 7 }
        #expect(phone.copies.copies.isEmpty && phone.library.leftFiles.isEmpty)
        try await Task.sleep(for: .seconds(1))
        #expect(phone.files.isEmpty && phone.finished.isEmpty && phone.failures.isEmpty)
        // It can be asked for again.
        phone.copies.copy([mac.file])
        try await phone.wait { phone.copies.copies.isEmpty }
        #expect(phone.files == ["A private name.mkv"])
    }

    @Test func oneTheMacCannotReadDoesNotHoldUpTheOthers() async throws {
        let mac = try await DeviceFilesTests.Mac(), phone = try Phone(mac)
        let gone = mac.folder.appendingPathComponent("Gone.mkv")
        let lost = SharedFile(id: mac.keys.fileID(gone.path), mediaId: 7, episode: 2, size: 5000, added: .now, quality: "1080p", kind: "mkv")
        mac.sharer.share([(lost, gone), (mac.file, mac.folder.appendingPathComponent("A private name.mkv"))])
        phone.shared = [lost, mac.file]
        phone.copies.copy([lost, mac.file])
        try await phone.wait { !phone.finished.isEmpty }
        #expect(phone.failures.isEmpty && phone.copies.copies.map(\.file.episode) == [2])
        // And isn't tried for ever.
        try await phone.wait { phone.copies.copies.isEmpty }
        #expect(phone.failures.count == 1 && phone.files == ["A private name.mkv"])
        #expect(phone.library.leftFiles.count == 1)
    }

    @Test func withoutRoomNothingBegins() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 1000), phone = try Phone(mac)
        phone.space = MacCopies.spareSpace
        #expect(!phone.copies.copy([mac.file]))
        #expect(phone.copies.copies.isEmpty && phone.failures.count == 1 && phone.files.isEmpty)
    }

    /// Another episode of that name, say from another folder on the Mac.
    @Test func aNameThatIsTakenGetsANumber() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 1000), phone = try Phone(mac)
        try Data("mine".utf8).write(to: phone.folder.appendingPathComponent("A private name.mkv"))
        phone.copies.copy([mac.file])
        try await phone.wait { phone.copies.copies.isEmpty }
        #expect(phone.files == ["A private name 2.mkv", "A private name.mkv"])
        #expect(try Data(contentsOf: phone.folder.appendingPathComponent("A private name.mkv")) == Data("mine".utf8))
    }

    @Test(arguments: [("../../etc/passwd", "passwd.mkv"), ("[Group] Show - 05.mp4", "[Group] Show - 05.mp4"), (".hidden.mkv", "hidden.mkv"),
                      ("a/b.mkv", "b.mkv"), ("", "Episode.mkv"), ("..", "Episode.mkv"), ("movie.exe", "movie.exe.mkv")])
    func onlyANameIsTaken(given: String, name: String) {
        #expect(MacCopies.safeName(given, kind: "mkv") == name)
        #expect(MacCopies.safeName(String(repeating: "é", count: 300) + ".mkv", kind: "mkv").utf8.count < 240)
    }

    @Test func onlyASharedFilesNameIsSaid() async throws {
        let mac = try await DeviceFilesTests.Mac(size: 1000), link = mac.link()
        defer { link.close() }
        try await link.open()
        #expect(try await link.name(of: mac.file.id) == "A private name.mkv")
        await #expect(throws: DeviceLink.Refused.self) { try await link.name(of: "/etc/hosts") }
    }
}
