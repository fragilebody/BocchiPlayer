//
//  TorrentStallWatchTests.swift
//  BocchiPlayerTests
//
//  The streaming torrent's "no data" warning: said once after the threshold, and once when data
//  comes back.
//

import Foundation
import Testing
@testable import BocchiPlayer

struct TorrentStallWatchTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func aStallIsReportedOnceAndItsEndOnce() {
        var watch = TorrentStallWatch()
        #expect(watch.update(hash: "a", rate: 500, done: false, now: start) == nil)
        #expect(watch.update(hash: "a", rate: 0, done: false, now: start + 1) == nil)
        #expect(watch.update(hash: "a", rate: 0, done: false, now: start + 15) == nil)
        #expect(watch.update(hash: "a", rate: 0, done: false, now: start + 21) == .stalled)
        #expect(watch.update(hash: "a", rate: 0, done: false, now: start + 60) == nil)
        #expect(watch.update(hash: "a", rate: 800, done: false, now: start + 61) == .resumed)
        #expect(watch.update(hash: "a", rate: 800, done: false, now: start + 62) == nil)
    }

    @Test func doneOrPausedTorrentsAreNeverStalled() {
        var watch = TorrentStallWatch()
        #expect(watch.update(hash: "a", rate: 0, done: true, now: start) == nil)
        #expect(watch.update(hash: "a", rate: 0, done: true, now: start + 100) == nil)
        #expect(!watch.isStalled)
    }

    @Test func anotherTorrentStartsAfresh() {
        var watch = TorrentStallWatch()
        _ = watch.update(hash: "a", rate: 0, done: false, now: start)
        #expect(watch.update(hash: "a", rate: 0, done: false, now: start + 25) == .stalled)
        // A new stream: its own clock, and no "data again" for the old one.
        #expect(watch.update(hash: "b", rate: 0, done: false, now: start + 26) == nil)
        #expect(watch.update(hash: "b", rate: 100, done: false, now: start + 27) == nil)
        #expect(watch.update(hash: nil, rate: 0, done: false, now: start + 100) == nil)
    }
}
