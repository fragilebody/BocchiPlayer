//
//  SeasonPosters.swift
//  BocchiPlayer
//
//  Which of a show's posters at TMDB is of a season. TMDB often has every season in one, with the posters of all of
//  them unlabelled. AniList's cover is of the season, but small: the poster with the same artwork is the one.
//

import CoreGraphics
import Foundation
import ImageIO
import KitaCore
import os
import Vision

nonisolated struct SeasonPosters: Sendable {
    /// What a picture looks like, as numbers; nil when it can't be read.
    typealias Look = @Sendable (Data) -> [Float]?

    /// Of 110 popular seasons, 83 had a poster at up to 0.476, all with the same artwork; no other came below 0.557.
    static let limit: Float = 0.5
    /// So close that the others needn't be looked at. Two seasons drawn in one style can come near `limit`.
    static let sure: Float = 0.42

    private let session: URLSession
    private let look: Look
    /// Those of the last shows, as their other seasons are often opened next.
    private let known = OSAllocatedUnfairLock(initialState: [String: [Float]]())
    private static let knownLimit = 400
    /// By the cover.
    private let running = OSAllocatedUnfairLock(initialState: [String: Task<String?, any Error>]())
    /// Vision blocks its thread and needs others to go on: on Swift's own threads, a few dozen pictures at once took all
    /// of them and waited for each other for good.
    private static let queue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(session: URLSession = .uncached, look: @escaping Look = Self.look) {
        self.session = session
        self.look = look
    }

    /// The one of `posters` with the artwork of `cover`, or nil. Throws when pictures are missing that could have been it.
    /// A page and its card ask at once: they share the work, which goes on when one stops waiting.
    @concurrent func match(_ cover: String, among posters: [String]) async throws -> String? {
        guard !posters.isEmpty else { return nil }
        let task = running.withLock { running in
            if let task = running[cover] { return task }
            let task = Task.detached(priority: .userInitiated) {
                defer { self.running.withLock { $0[cover] = nil } }
                return try await find(cover, among: posters)
            }
            running[cover] = task
            return task
        }
        return try await task.value
    }

    private func find(_ cover: String, among posters: [String]) async throws -> String? {
        let start = ContinuousClock.now
        let isFound = OSAllocatedUnfairLock(initialState: false)
        let wanted = Task { try await look(at: cover) }
        let (best, looked) = try await withThrowingTaskGroup(of: (String, [Float]?).self) { group in
            // Smaller ones look too different from a cover made as small: right ones were then as far off as wrong ones.
            for path in posters {
                group.addTask { (path, try? await look(at: "\(TMDBImage.base)w154\(path)", unless: isFound)) }
            }
            let own = try await wanted.value
            var best: (path: String, distance: Float)?, looked = 0
            for try await (path, look) in group {
                guard let look else { continue }
                looked += 1
                let distance = Self.distance(look, own)
                if distance < best?.distance ?? .infinity { best = (path, distance) }
                if distance < Self.sure { break }
            }
            isFound.withLock { $0 = true }
            group.cancelAll()
            return (best, looked)
        }
        let took = (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds], width: .narrow))
        Log.network.info("Season's poster: \(looked, privacy: .public) of \(posters.count, privacy: .public) looked at in \(took, privacy: .public), closest \(best?.distance ?? .infinity, privacy: .public)")
        if let best, best.distance < Self.limit { return best.path }
        if looked < posters.count { throw URLError(.resourceUnavailable) }
        return nil
    }

    /// Connects to TMDB's pictures while their list is asked for: that takes as long as a picture.
    func connect() {
        guard let url = URL(string: TMDBImage.base) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        Task { [request] in _ = try? await session.data(for: request) }
    }

    func clear() { known.withLock { $0.removeAll() } }

    /// - Parameter isFound: Those still waiting for their turn are then left out.
    private func look(at address: String, unless isFound: OSAllocatedUnfairLock<Bool>? = nil) async throws -> [Float] {
        if let look = known.withLock({ $0[address] }) { return look }
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let answer = await withCheckedContinuation { done in
            let work = BlockOperation { done.resume(returning: isFound?.withLock { $0 } == true ? nil : look(data)) }
            // Nothing can be compared before the cover.
            if isFound == nil { work.queuePriority = .high }
            Self.queue.addOperation(work)
        }
        guard let answer else { throw URLError(.cannotDecodeContentData) }
        known.withLock {
            if $0.count >= Self.knownLimit { $0.removeAll() }
            $0[address] = answer
        }
        return answer
    }

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return .infinity }
        return zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot()
    }

    static let look: Look = { data in
        autoreleasepool {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 138] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            let request = VNGenerateImageFeaturePrintRequest()
            // `limit` is for this one.
            request.revision = VNGenerateImageFeaturePrintRequestRevision2
            request.imageCropAndScaleOption = .scaleFill
            try? VNImageRequestHandler(cgImage: image).perform([request])
            guard let print = request.results?.first, print.elementType == .float else { return nil }
            return print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
    }
}
