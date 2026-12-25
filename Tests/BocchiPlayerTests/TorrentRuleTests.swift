//
//  TorrentRuleTests.swift
//  BocchiPlayerTests
//
//  When torrents may run on iOS, how paths outlive an update there, and what is shown of a background download.
//

import Foundation
import Testing
@testable import BocchiPlayer
import KitaCore
import TorrentKit

@Suite struct TorrentRuleTests {
    private func allowed(_ rule: TorrentRule) -> [TorrentRule.Use] { TorrentRule.Use.allCases.filter(rule.allows) }

    @Test func onWiFi() {
        #expect(allowed(TorrentRule()) == TorrentRule.Use.allCases)
        #expect(allowed(TorrentRule(isAppOpen: false)) == [.streaming])
        #expect(allowed(TorrentRule(isAppOpen: false, hasTask: true)) == [.streaming, .fileList, .keeping])
    }

    @Test func onMobileData() {
        #expect(allowed(TorrentRule(network: .mobile)).isEmpty)
        #expect(allowed(TorrentRule(network: .unknown, allowsMobileData: true)).isEmpty && !TorrentRule(network: .unknown, allowsMobileData: true).runs(for: []))
        #expect(allowed(TorrentRule(isAppOpen: false, network: .mobile, hasTask: true)).isEmpty)
        #expect(allowed(TorrentRule(network: .mobile, allowsMobileData: true)) == [.streaming, .fileList])
        // Picture in picture.
        #expect(allowed(TorrentRule(isAppOpen: false, network: .mobile, allowsMobileData: true)) == [.streaming])
        #expect(allowed(TorrentRule(isAppOpen: false, network: .mobile, allowsMobileData: true, hasTask: true)) == [.streaming, .fileList])
    }

    @Test func theSessionRunsForWhatMayRun() {
        // Open, it is ready for the next torrent.
        #expect(TorrentRule().runs(for: []) && TorrentRule(network: .mobile, allowsMobileData: true).runs(for: []))
        #expect(!TorrentRule(network: .mobile).runs(for: [.streaming]))
        #expect(!TorrentRule(isAppOpen: false).runs(for: [.keeping, .sharing]))
        #expect(TorrentRule(isAppOpen: false).runs(for: [.sharing, .streaming]))
        #expect(TorrentRule(isAppOpen: false, hasTask: true).runs(for: [.keeping]))
        #expect(!TorrentRule(isAppOpen: false, hasTask: true).runs(for: [.sharing, .rest]))
    }
}

@Suite struct StoredPathsTests {
    private let old = StoredPaths(home: "/var/mobile/Containers/Data/Application/OLD"), new = StoredPaths(home: "/var/mobile/Containers/Data/Application/NEW")

    @Test func whatIsInTheAppsFolderMovesWithIt() {
        let stored = old.stored("/var/mobile/Containers/Data/Application/OLD/Library/Show - 01.mkv")
        #expect(new.path(stored) == "/var/mobile/Containers/Data/Application/NEW/Library/Show - 01.mkv")
        // As the system writes it at times.
        #expect(old.stored("/private/var/mobile/Containers/Data/Application/OLD/Library/Show - 01.mkv") == stored)
        #expect(new.current("/private/var/mobile/Containers/Data/Application/NEW/Documents/a.mkv") == "/var/mobile/Containers/Data/Application/NEW/Documents/a.mkv")
        #expect(new.current("/private/var/mobile/Containers/Data/Application/NEW") == new.home)
    }

    @Test func otherPathsStay() {
        // Another app's, which begins the same.
        for path in ["/private/var/mobile/Library/Mobile Documents/Show", "/var/mobile/Containers/Data/Application/OLDER/a.mkv"] {
            #expect(old.stored(path) == path && old.path(path) == path && old.current(path) == path)
        }
        let mac = StoredPaths(home: nil)
        #expect(mac.stored("/Users/kita/a.mkv") == "/Users/kita/a.mkv" && mac.path("/Users/kita/a.mkv") == "/Users/kita/a.mkv")
    }

    /// Everything the Library remembers about files is by path.
    @MainActor @Test func theLibraryKnowsItsFilesAfterAnUpdate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stored-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("library-files.json")
        let before = LibraryStore(file: file, paths: StoredPaths(home: "/old"), needsBookmarks: false)
        before.add(folders: ["/old/Documents/Shows", "/elsewhere"], files: ["/old/Documents/b.mkv"])
        before.choose(7, path: "/old/Documents/b.mkv", name: FileName(path: "b.mkv"))
        before.setRecords(["/old/Library/Downloads/a.mkv": LibraryRecord(root: "/old/Library/Downloads", size: 1, added: Date(timeIntervalSinceReferenceDate: 5))])
        before.removeFiles(["/old/Library/Downloads/c.mkv"])

        let after = LibraryStore(file: file, paths: StoredPaths(home: "/new"), needsBookmarks: false)
        #expect(after.folders == ["/new/Documents/Shows", "/elsewhere"] && after.files == ["/new/Documents/b.mkv"])
        #expect(after.choice(path: "/new/Documents/b.mkv", name: FileName(path: "b.mkv")) == 7)
        #expect(after.records["/new/Library/Downloads/a.mkv"]?.root == "/new/Library/Downloads")
        #expect(after.removed == ["/new/Library/Downloads/c.mkv"])
    }

    /// A folder picked in Files is found again after a relaunch, also when it was renamed since.
    @MainActor @Test func aPickedFolderIsFollowed() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("picked-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Shows"), renamed = root.appendingPathComponent("Anime")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("library-files.json"), paths = StoredPaths(home: "/app")
        let before = LibraryStore(file: file, paths: paths, needsBookmarks: true)
        let path = try #require(before.open(folder))
        before.add(folders: [path], files: [])
        before.setRecords([path + "/a.mkv": LibraryRecord(root: path, size: 1, added: Date(timeIntervalSinceReferenceDate: 5))])
        try FileManager.default.moveItem(at: folder, to: renamed)

        let after = LibraryStore(file: file, paths: paths, needsBookmarks: true)
        await after.reopen()
        let now = try #require(after.folders.first)
        #expect((now as NSString).lastPathComponent == "Anime" && after.closed.isEmpty)
        #expect(after.records[now + "/a.mkv"]?.root == now)

        // A server that doesn't answer holds up nothing, and is looked through once it does.
        let slow = LibraryStore(file: file, paths: paths, needsBookmarks: true)
        let answers = DispatchSemaphore(value: 0)
        slow.resolve = { bookmark in
            answers.wait()
            return LibraryStore.resolve(bookmark)
        }
        var isTold = false
        slow.onLateAnswer = { isTold = true }
        #expect(slow.closed == [now])
        await slow.reopen(waitingAtMost: .milliseconds(50))
        #expect(slow.closed == [now] && !isTold)
        answers.signal()
        for _ in 0..<200 where !isTold { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isTold && slow.closed.isEmpty)

        // Deleted for good, it isn't one that will be back.
        try FileManager.default.removeItem(at: renamed)
        let last = LibraryStore(file: file, paths: paths, needsBookmarks: true)
        await last.reopen()
        #expect(last.closed.isEmpty)
        last.removeFolder(now)
        #expect(last.folders.isEmpty && last.records.isEmpty)
    }
}

@Suite struct DownloadStateTests {
    private func row(_ hash: String, _ done: Int64, of total: Int64, keep: Bool = true, isPaused: Bool = false, waitsFor: TorrentManager.Row.Wait? = nil, rate: Int = 0,
                     isNarrowed: Bool = false) -> TorrentManager.Row {
        let status = TorrentStatus(name: hash, state: done == total && total > 0 ? .seeding : .downloading, isPaused: isPaused,
                                   progress: total > 0 ? Double(done) / Double(total) : 0, downloadRate: rate, totalWanted: total)
        return TorrentManager.Row(hash: hash, name: hash, status: status, keep: keep, savePath: URL(fileURLWithPath: "/"), waitsFor: waitsFor, isNarrowed: isNarrowed)
    }

    @Test func itIsAboutWhatIsKeptAndUnfinished() {
        let rows = [row("a", 20, of: 100), row("done", 50, of: 50), row("streamed", 1, of: 9, keep: false), row("paused", 1, of: 9, isPaused: true)]
        let state = DownloadState(rows)
        #expect(state.hashes == ["a"] && state.only?.hash == "a" && state.done == 20 && state.total == 100)
        #expect(state.subtitle == "20%" && !state.isDone)
    }

    /// Bytes don't go back when one of two is finished.
    @Test func aFinishedOneStillCounts() {
        let first = DownloadState([row("a", 90, of: 100), row("b", 0, of: 100)])
        #expect(first.unfinished == 2 && first.only == nil && first.done == 90)
        let second = DownloadState([row("a", 100, of: 100), row("b", 10, of: 100)], following: first.hashes)
        #expect(second.done == 110 && second.total == 200 && second.only?.hash == "b")
        #expect(DownloadState([row("a", 100, of: 100), row("b", 100, of: 100)], following: second.hashes).isDone)
    }

    @Test func itSaysWhatItWaitsFor() {
        #expect(DownloadState([row("a", 0, of: 0)]).subtitle == "Getting the file list")
        #expect(DownloadState([row("a", 50, of: 100, isPaused: true, waitsFor: .wifi)]).subtitle == "50% · Waiting for Wi-Fi")
        // One episode was streamed on mobile data; the rest of the batch waits.
        #expect(!DownloadState([row("a", 100, of: 100, isPaused: true, waitsFor: .wifi, isNarrowed: true)]).isDone)
    }

    @Test func timeLeft() {
        #expect(DownloadState.timeLeft(bytes: 60_000_000, rate: 6_000_000) == "1 min left")
        #expect(DownloadState.timeLeft(bytes: 1_300_000_000, rate: 6_000_000) == "4 min left")
        #expect(DownloadState.timeLeft(bytes: 7_200_000_000, rate: 1_000_000) == "2 hr left")
        #expect(DownloadState.timeLeft(bytes: 4_800_000_000, rate: 1_000_000) == "1 hr 20 min left")
        // Nothing comes in, or it takes days.
        #expect(DownloadState.timeLeft(bytes: 1_000_000, rate: 0) == nil)
        #expect(DownloadState.timeLeft(bytes: 1_000_000_000, rate: 2000) == nil)
    }

    /// One waits, the other downloads: that is what counts, and the time left is only about it.
    @Test func itOnlyWaitsWhenAllDo() {
        let running = row("a", 20, of: 100, rate: 5), waiting = row("b", 0, of: 500, isPaused: true, waitsFor: .wifi)
        let mixed = DownloadState([waiting, running])
        #expect(mixed.waitsFor == nil && mixed.rate == 5 && mixed.left == 80 && mixed.unfinished == 2)
        #expect(DownloadState([waiting, waiting]).waitsFor == .wifi)
        #expect(DownloadState([row("a", 50, of: 100, isPaused: true, waitsFor: .connection)]).subtitle == "50% · No connection")
        #expect(DownloadState([row("done", 9, of: 9)]).waitsFor == nil)
    }

    /// Two that are the same ended the app, on every launch: a download at 0% without data.
    @Test func noTwoDetailsAreTheSame() {
        for percent in [nil, 0, 34] {
            for wait in [nil, .wifi, .connection] as [TorrentManager.Row.Wait?] {
                for rate in [nil, "6 MB/s"] {
                    for timeLeft in [nil, "4 min left"] {
                        let details = DownloadState.details(percent: percent, waitsFor: wait, rate: rate, timeLeft: timeLeft)
                        #expect(!details.isEmpty && Set(details).count == details.count && !details.contains(""))
                    }
                }
            }
        }
        #expect(DownloadState.details(percent: 0, waitsFor: nil, rate: nil, timeLeft: nil) == ["0%"])
        #expect(DownloadState.details(percent: 34, waitsFor: nil, rate: "6 MB/s", timeLeft: "4 min left")
            == ["34% · 6 MB/s · 4 min left", "34% · 4 min left", "34%"])
    }

    @Test func eachAnimesDownload() {
        func of(_ rows: [TorrentManager.Row]) -> AnimeDownload? {
            AnimeDownload.all(rows.map { var row = $0; row.mediaId = 7; return row })[7]
        }
        #expect(of([row("a", 20, of: 100), row("b", 0, of: 100, isPaused: true)]) == AnimeDownload(state: .downloading, percent: 10))
        #expect(of([row("a", 50, of: 100, isPaused: true)]) == AnimeDownload(state: .paused, percent: 50))
        #expect(of([row("a", 50, of: 100, isPaused: true, waitsFor: .wifi)]) == AnimeDownload(state: .waiting(.wifi), percent: 50))
        #expect(of([row("a", 0, of: 0)]) == AnimeDownload(state: .downloading, percent: nil))
        #expect(of([row("done", 9, of: 9), row("streamed", 1, of: 9, keep: false)]) == nil)
        // At launch the files are looked through before it is known that they are all there.
        var checking = row("a", 0, of: 100)
        checking.status = TorrentStatus(name: "a", state: .checkingFiles, totalWanted: 100)
        #expect(of([checking]) == nil)
        #expect(AnimeDownload.all([row("a", 20, of: 100)]).isEmpty)
    }
}
