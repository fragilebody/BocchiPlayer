//
//  MacLibrary.swift
//  BocchiPlayer
//
//  The episodes on the user's Macs, for playing them here. A Mac counts only while it answers, so Play never
//  waits for one that sleeps.
//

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

    var isReachable: Bool { macs.values.contains { $0.files != nil } }

    /// Looks for these devices. The system asks the user about the local network at the first look, so this is
    /// only called once one of them shares its Library.
    func look(for devices: [String], _ keys: DeviceKeys) {
        let names = Set(devices.map(keys.linkName))
        guard names != self.names || keys != self.keys else { return }
        stop()
        guard !names.isEmpty else { return }
        (self.keys, self.names) = (keys, names)
        browse()
    }

    func stop() {
        browser?.cancel()
        browser = nil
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
                    macs[name]?.files = Dictionary(grouping: files) { AnimeID.episode($0.mediaId, $0.episode).string }
                        .mapValues { $0.sorted { $0.added > $1.added } }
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
        return macs.values.lazy.compactMap { mac in mac.files?[episode]?.first.map { ($0, mac.endpoint) } }.first
    }

    func source(for itemId: String) -> PlaybackSource? {
        guard let keys, let (file, endpoint) = file(for: itemId) else { return nil }
        Log.playback.notice("Episode \(file.episode, privacy: .public) of \(file.mediaId, privacy: .public) from the Mac")
        let input = CustomMediaInput(formatHint: CustomMediaInput.formatHint(forExtension: file.kind)) {
            MacFileReader(file: file) { DeviceConnection(to: endpoint, keys) }
        }
        return PlaybackSource(url: URL(string: "bocchiplayer-mac:///\(file.id)")!, method: .directPlay,
                              sourceId: Self.sourcePrefix + file.id, input: input)
    }

    nonisolated static let sourcePrefix = "mac:"
}
