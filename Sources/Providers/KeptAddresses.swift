//
//  KeptAddresses.swift
//  BocchiPlayer
//
//  Where a service has an anime's picture, kept on disk, and that it has none. One request for everyone asking
//  about an anime, and a pause when the service is down, so pages don't wait for it one after another.
//

import Foundation
import os
import KitaCore

actor KeptAddresses {
    /// What a service said: an address, or that there is none.
    nonisolated struct Answer: Sendable {
        var address: String?
        /// Whether it is only used shortly, as something better may come.
        var isStandIn = false
    }

    nonisolated struct Ages: Sendable { var found, missing, standIn: TimeInterval }

    private struct Kept: Codable {
        var fetched: Date
        var banner: String?
        var question: String?
        var isStandIn: Bool?
    }

    private let name: String
    private let file: URL?
    private let ages: Ages
    private let now: @Sendable () -> Date
    private lazy var kept: [Int: Kept] = read()
    private var inFlight: [String: Task<Kept?, Never>] = [:]
    private var pausedUntil = Date.distantPast

    init(name: String, file: URL?, ages: Ages, now: @escaping @Sendable () -> Date) {
        self.name = name
        self.file = file
        self.ages = ages
        self.now = now
    }

    /// The picture of the anime `id`; nil when that isn't known: the service can't be reached and nothing is kept.
    /// - Parameters:
    ///   - question: What is asked. An answer to another question about the anime counts as old. Nil takes any,
    ///     and asks the same as last time when that is old.
    ///   - use: As for TMDB. An old address comes at once, and `renewed` is told when there is another.
    ///   - waitsWhenAskedAnew: Whether the answer to another question doesn't come at once.
    ///   - waitsForNone: Whether an old "there is none" to a question doesn't come at once either.
    func answer(_ id: Int, question: String? = nil, _ use: TMDBClient.Use, waitsWhenAskedAnew: Bool = false, waitsForNone: @Sendable (_ question: String?) -> Bool = { _ in true },
                fetch: @escaping @Sendable (_ question: String?) async throws -> Answer) async -> Answer? {
        let known = kept[id], question = question ?? known?.question
        let old = known.map { Answer(address: $0.banner) }
        if use.keptOnly { return old }
        if use.policy == .fresh, let known {
            if isFresh(known), question == known.question { return old }
            if use.prefersKept, known.banner != nil || !waitsForNone(question), !waitsWhenAskedAnew || question == known.question {
                Task {
                    if let new = await ask(id, question, fetch), new.banner != known.banner { use.renewed() }
                }
                return old
            }
        }
        if use.policy == .fresh, now() < pausedUntil { return old }
        return await ask(id, question, fetch).map { Answer(address: $0.banner) } ?? old
    }

    private func isFresh(_ kept: Kept) -> Bool {
        let age = kept.isStandIn == true ? ages.standIn : kept.banner == nil ? ages.missing : ages.found
        return now().timeIntervalSince(kept.fetched) < age
    }

    /// Goes on when a caller stops waiting.
    /// - Returns: Nil when the service didn't answer.
    private func ask(_ id: Int, _ question: String?, _ fetch: @escaping @Sendable (String?) async throws -> Answer) async -> Kept? {
        let key = "\(id) \(question ?? "")"
        if let running = inFlight[key] { return await running.value }
        let task = Task { () -> Kept? in
            do {
                let answer = try await fetch(question)
                let new = Kept(fetched: now(), banner: answer.address, question: question, isStandIn: answer.isStandIn ? true : nil)
                kept[id] = new
                pausedUntil = .distantPast
                write()
                return new
            } catch {
                pausedUntil = now().addingTimeInterval(BocchiConstants.Cache.picturePause)
                Log.network.error("\(self.name, privacy: .public) \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return await task.value
    }

    // MARK: - Keeping

    func clear() {
        kept = [:]
        pausedUntil = .distantPast
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func read() -> [Int: Kept] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([Int: Kept].self, from: data)) ?? [:]
    }

    private func write() {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
