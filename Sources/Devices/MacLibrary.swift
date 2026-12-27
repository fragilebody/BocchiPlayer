//
//  MacLibrary.swift
//  BocchiPlayer
//
//  The episodes on the user's Macs, for playing them here. A Mac counts only while it answers, so Play never
//  waits for one that sleeps.
//

import Accessibility
import Combine
import Foundation
import Network
import Observation
import os
import KitaCore

@MainActor @Observable
final class MacLibrary {
    static let shared = MacLibrary()

    private struct Mac {
        var endpoint: NWEndpoint
        /// By episode (`al:<id>:<n>`), the newest first. Nil while it doesn't answer.
        var files: [String: [SharedFile]]?
    }

    /// By the name it has on the network.
    private var macs: [String: Mac] = [:]
    @ObservationIgnored private var keys: DeviceKeys?
    @ObservationIgnored private var names: Set<String> = []
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var watching: [String: Task<Void, Never>] = [:]
    /// Episodes the user went on with from elsewhere, as the Mac had gone quiet. Until it is heard of again.
    @ObservationIgnored private var skipped: Set<String> = []
    @ObservationIgnored private var silence = MacSilence()
    @ObservationIgnored private var silenceWatch: Task<Void, Never>?
    @ObservationIgnored private var subscription: AnyCancellable?

    /// What a Mac shares changed, or it is back.
    @ObservationIgnored var onChange: (() -> Void)?

    var isReachable: Bool { macs.values.contains { $0.files != nil } }

    /// When it began to look: at launch, and on coming back to the app.
    @ObservationIgnored private var lookedSince = Date.distantPast
    /// How long a Mac that is there takes to answer, and more.
    private static let usualAnswer: TimeInterval = 2.5

    /// Play pressed right after opening the app waits for the Mac's answer. Not later: a Mac that hasn't
    /// answered by then sleeps, or is elsewhere.
    func settle() async {
        while !names.isEmpty, !isReachable, Date().timeIntervalSince(lookedSince) < Self.usualAnswer {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Looks for these devices. The system asks the user about the local network at the first look, so this is
    /// only called once one of them shares its Library.
    func look(for devices: [String], _ keys: DeviceKeys) {
        let names = Set(devices.map(keys.linkName))
        guard names != self.names || keys != self.keys else { return }
        stop()
        guard !names.isEmpty else { return }
        (self.keys, self.names, lookedSince) = (keys, names, Date())
        browse()
        // iOS ends the connections of an app it suspends.
        subscription = NotificationCenter.default.publisher(for: AppEvent.didBecomeActive).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.lookAgain() }
    }

    /// What is known stays until the Mac doesn't answer.
    private func lookAgain() {
        guard let keys else { return }
        lookedSince = Date()
        watching.values.forEach { $0.cancel() }
        watching = macs.keys.reduce(into: [:]) { tasks, name in
            tasks[name] = Task { [weak self] in await self?.watch(name, keys) }
        }
        browse()
    }

    func stop() {
        browser?.cancel()
        browser = nil
        subscription = nil
        skipped = []
        watching.values.forEach { $0.cancel() }
        (watching, macs, names, keys) = ([:], [:], [], nil)
    }

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: DeviceLink.service, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> (String, NWEndpoint)? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return (name, result.endpoint)
            }
            Task { @MainActor in self?.found(found) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed(let error) = state else { return }
            Log.network.error("Looking for the Mac: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard let self, let browser, self.browser === browser else { return }
                self.browse()
            }
        }
        self.browser?.cancel()
        self.browser = browser
        browser.start(queue: .main)
    }

    private func found(_ results: [(name: String, endpoint: NWEndpoint)]) {
        guard let keys else { return }
        for (name, endpoint) in results where names.contains(name) {
            macs[name, default: Mac(endpoint: endpoint)].endpoint = endpoint
            guard watching[name] == nil else { continue }
            watching[name] = Task { [weak self] in await self?.watch(name, keys) }
        }
    }

    /// Stays connected, and hears of every change.
    private func watch(_ name: String, _ keys: DeviceKeys) async {
        var wait = 1.0
        while !Task.isCancelled, let endpoint = macs[name]?.endpoint {
            let link = DeviceConnection(to: endpoint, keys)
            do {
                try await link.open()
                try await link.send(DeviceLink.Request(kind: .watch))
                while true {
                    let files = try await link.receive(DeviceLink.Reply.self, most: DeviceLink.mostReply).files ?? []
                    wait = 1
                    guard !Task.isCancelled else { break }
                    Log.network.notice("The Mac shares \(files.count, privacy: .public) episodes")
                    skipped = []
                    macs[name]?.files = Dictionary(grouping: files) { AnimeID.episode($0.mediaId, $0.episode).string }
                        .mapValues { $0.sorted { $0.added > $1.added } }
                    onChange?()
                }
            } catch {
                Log.network.info("The Mac doesn't answer: \(String(describing: error), privacy: .public)")
            }
            link.close()
            guard !Task.isCancelled else { return }
            macs[name]?.files = nil
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 15)
        }
    }

    // MARK: - Playing

    /// Whether a Mac that answers has it.
    func contains(_ itemId: String) -> Bool { file(for: itemId) != nil }

    private func file(for itemId: String) -> (SharedFile, NWEndpoint)? {
        guard let id = AnimeID(itemId) else { return nil }
        let episode = AnimeID.episode(id.mediaId, id.episode ?? 1).string
        guard !skipped.contains(episode) else { return nil }
        return macs.values.lazy.compactMap { mac in mac.files?[episode]?.first.map { ($0, mac.endpoint) } }.first
    }

    /// The Mac's file of an episode, the newest.
    func sharedFile(for itemId: String) -> SharedFile? { file(for: itemId)?.0 }

    /// The newest of each episode of an anime, in order.
    func sharedFiles(of mediaId: Int) -> [SharedFile] {
        let newest = macs.values.flatMap { ($0.files ?? [:]).values.compactMap(\.first) }.filter { $0.mediaId == mediaId }
        return Dictionary(newest.map { ($0.episode, $0) }, uniquingKeysWith: { $0.added > $1.added ? $0 : $1 }).values.sorted { $0.episode < $1.episode }
    }

    /// A file as it is now, and how to get it. It has another id once the devices were paired anew.
    func access(to wanted: SharedFile) -> (file: SharedFile, connect: @Sendable () -> DeviceConnection)? {
        guard let keys else { return nil }
        let episode = AnimeID.episode(wanted.mediaId, wanted.episode).string
        for mac in macs.values {
            guard let files = mac.files?[episode],
                  let file = files.first(where: { $0.id == wanted.id }) ?? files.first(where: { $0.size == wanted.size }) else { continue }
            return (file, { [endpoint = mac.endpoint] in DeviceConnection(to: endpoint, keys) })
        }
        return nil
    }

    func source(for itemId: String) -> PlaybackSource? {
        guard let keys, let (file, endpoint) = file(for: itemId) else { return nil }
        Log.playback.notice("Episode \(file.episode, privacy: .public) of \(file.mediaId, privacy: .public) from the Mac")
        let sourceId = Self.sourcePrefix + file.id, play = UUID()
        let shared = MacFile(file, onTrouble: { [weak self] isSilent in
            Task { @MainActor in self?.playedMac(isSilent: isSilent, sourceId, play) }
        }, connect: { DeviceConnection(to: endpoint, keys) })
        let input = CustomMediaInput(formatHint: CustomMediaInput.formatHint(forExtension: file.kind)) { MacFileReader(shared) }
        return PlaybackSource(url: URL(string: "bocchiplayer-mac:///\(file.id)")!, method: .directPlay, sourceId: sourceId, input: input)
    }

    /// The Mac gives nothing while an episode plays from it. It goes on by itself when the Mac is back; once the
    /// video stands still, the user may go on from elsewhere instead.
    private func playedMac(isSilent: Bool, _ sourceId: String, _ play: UUID) {
        silenceWatch?.cancel()
        silenceWatch = nil
        let stoppedAt = silence.end(of: play)
        Log.playback.notice("The Mac \(isSilent ? "gives nothing" : "is back", privacy: .public)")
        let playback = PlaybackManager.shared, player = AetherPlayer.shared
        guard playback.currentSource?.sourceId == sourceId else { return }
        guard isSilent else {
            if let stoppedAt {
                playback.preparationMessage = nil
                // Back to where the picture stopped, when the clock went on without it.
                if player.currentTime - stoppedAt > 2 { player.seek(to: stoppedAt) }
            }
            return
        }
        silence.begin(in: play)
        silenceWatch = Task { [weak self] in
            var last = -1.0
            while !Task.isCancelled, playback.currentSource?.sourceId == sourceId {
                let now = player.currentTime
                // On the engine's software route the clock runs on past what is loaded, over a still picture.
                let hasRunOut = now == last || player.loadedSeconds - now < 0.1
                if hasRunOut, player.playbackState != .paused, self?.silence.stop(at: now, in: play) == true {
                    let message = "Your Mac isn't answering. Waiting for it…"
                    playback.preparationMessage = message
                    AccessibilityNotification.Announcement(message).post()
                    playback.preparationAction = .init(title: "Use Another Source") { self?.goOnFromElsewhere() }
                }
                last = now
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func goOnFromElsewhere() {
        let playback = PlaybackManager.shared
        guard let item = playback.currentItem, let id = AnimeID(item.id) else { return }
        skipped.insert(AnimeID.episode(id.mediaId, id.episode ?? 1).string)
        silenceWatch?.cancel()
        silenceWatch = nil
        let now = silence.stoppedAt ?? AetherPlayer.shared.currentTime
        silence = MacSilence()
        playback.startPlayback(item: item, queue: playback.queue.items, startPositionSeconds: now > 0 ? now : nil)
    }

    nonisolated static let sourcePrefix = "mac:"
}

/// The Mac giving nothing to a video, from when that begins until it is back. It belongs to that one play: the
/// player may be closed in the middle of it, and nothing of it may be left for what plays next.
nonisolated struct MacSilence {
    private var play: UUID?
    /// Where the video stood still, and the user was told.
    private(set) var stoppedAt: Double?

    mutating func begin(in play: UUID) { (self.play, stoppedAt) = (play, nil) }

    /// - Returns: False when it stood still already, or this is over.
    mutating func stop(at time: Double, in play: UUID) -> Bool {
        guard play == self.play, stoppedAt == nil else { return false }
        stoppedAt = time
        return true
    }

    /// - Returns: Where that video stood still, if it did.
    mutating func end(of play: UUID) -> Double? {
        defer { self = MacSilence() }
        return play == self.play ? stoppedAt : nil
    }
}
