//
//  SourceSearch.swift
//  BocchiPlayer
//
//  A running search for an episode's torrents. Every source is asked at once and hands over what it
//  finds as it comes, so a slow one (or a slow part, like looking for batches) holds nothing up: the
//  picker opens with the first torrents that play, and the rest join the list.
//

import Foundation
import Combine
import os
import KitaCore
import TorrentKit

@MainActor
final class SourceSearch: ObservableObject {
    /// How long the others get once something playable was found, so quick answers come in together.
    nonisolated static let settle: Duration = .seconds(1)

    /// The best first.
    @Published private(set) var results: [TorrentResult] = []
    /// Sources that failed, with why.
    @Published private(set) var problems: [String] = []
    /// Every source is done.
    @Published private(set) var isComplete = false
    /// Every source has found something or is done. Automatic play waits for this, or the quickest source
    /// would always win from the preferred one. (A part without results says nothing: a source that doesn't
    /// do batches answers that at once, while it still looks for the episode.)
    @Published private(set) var allAnswered = false
    /// Puts batches before single episodes.
    var batchesFirst = false { didSet { rank() } }
    /// Info-hashes that go last: torrents that gave nothing.
    var avoiding: Set<String> { didSet { if avoiding != oldValue { rank() } } }

    var best: TorrentResult? { results.first { $0.seeders > 0 } }

    private let sources: [any TorrentSearchSource]
    private let request: TorrentSearchRequest
    private let count: ([TorrentResult]) async -> [TorrentResult]
    /// What each source found, in the sources' order.
    private var found: [[TorrentResult]]
    private var unanswered: Set<Int>
    private var task: Task<Void, Never>?
    private var firstResult: CheckedContinuation<Void, Never>?
    /// It was cut short: what some sources found is missing.
    private(set) var isCancelled = false

    /// Starts asking.
    /// - Parameter count: Gives results their live seeder counts; the trackers' when nil.
    init(_ sources: [any TorrentSearchSource], _ request: TorrentSearchRequest, avoiding: Set<String> = [],
         count: (([TorrentResult]) async -> [TorrentResult])? = nil) {
        self.sources = sources
        self.avoiding = avoiding
        self.request = request
        self.count = count ?? Self.countedByTrackers
        found = sources.map { _ in [] }
        unanswered = Set(sources.indices)
        // Not a task group: with main-actor children awaited on the main actor, an optimized build let
        // the group's wait end before the sources answered, and a late answer then crashed the app.
        let asking = sources.indices.map { index in Task { await self.ask(index) } }
        task = Task {
            for source in asking { await source.value }
            isComplete = true
            Log.playback.notice("Search done: \(self.results.count) torrents; problems: \(self.problems.joined(separator: "; "), privacy: .public)")
            firstResult?.resume()
            firstResult = nil
        }
    }

    /// Waits until there is something to play and the others had a moment too, or every source is done.
    func untilReady() async {
        if best == nil, !isComplete { await withCheckedContinuation { firstResult = $0 } }
        guard !isComplete, let task else { return }
        _ = await withTimeLimit(Self.settle) { await task.value }
    }

    /// Waits for every source.
    func untilComplete() async { await task?.value }

    /// What still comes in is ignored: a torrent was picked, or the picker closed.
    func cancel() { if !isComplete { isCancelled = true } }

    private func ask(_ index: Int) async {
        let source = sources[index]
        do {
            try await source.search(request) { results in
                Log.playback.notice("\(source.name, privacy: .public): \(results.count) results")
                guard !results.isEmpty, !self.isCancelled else { return }
                let counted = await self.count(TorrentRanker.dedupe(results))
                guard !self.isCancelled else { return }
                self.found[index] += counted
                self.rank()
                self.answered(index)
            }
        } catch {
            problems.append("\(source.name): \(ExtensionRuntime.describe(error))")
        }
        answered(index)
    }

    private func answered(_ index: Int) {
        unanswered.remove(index)
        if unanswered.isEmpty, !allAnswered { allAnswered = true }
    }

    private func rank() {
        var ranked = TorrentRanker.ranked(TorrentRanker.dedupe(found.flatMap { $0 }), preferences: request.preferences, sources: sources.map(\.id),
                                          avoiding: avoiding)
        if batchesFirst { ranked = ranked.filter(\.isBatch) + ranked.filter { !$0.isBatch } }
        results = ranked
        guard best != nil else { return }
        firstResult?.resume()
        firstResult = nil
    }

    private static func countedByTrackers(_ results: [TorrentResult]) async -> [TorrentResult] {
        let started = ContinuousClock.now
        let counts = await TrackerScraper.scrape(infoHashes: results.map(\.hash), timeout: .seconds(6))
        Log.playback.notice("Trackers counted \(counts.count) of \(results.count) torrents in \((ContinuousClock.now - started).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))), privacy: .public)")
        return TorrentRanker.applyScrape(results, counts.mapValues { ($0.seeders, $0.leechers, $0.downloads) })
    }
}
