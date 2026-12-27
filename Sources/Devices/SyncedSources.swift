//
//  SyncedSources.swift
//  BocchiPlayer
//
//  The user's sources and their order, on all of their devices. What is sent is where a source is from and how
//  it is set up: each device fetches the code itself. A source added from a folder on this Mac stays here.
//

import Combine
import Foundation
import os
import KitaCore

@MainActor
final class SyncedSources: SyncedData {
    nonisolated enum Kind: String, Codable { case shiru, seanime }

    /// A source, or that it was removed. New fields must be optional: the devices are updated at different times.
    nonisolated struct Note: Codable, Equatable {
        var kind: Kind
        var id: String
        var name: String
        var address: String
        var enabled: Bool
        var settings: [String: JSONValue]
        var isRemoved = false
        var changed: Date

        var record: String { "source/\(kind.rawValue)/\(id)" }

        /// Set up the same. Not the address: devices may have a source from different ones, and both would
        /// send theirs for ever.
        func isSame(as other: Note) -> Bool {
            isRemoved == other.isRemoved && (isRemoved || enabled == other.enabled && settings == other.settings)
        }
    }

    nonisolated struct Order: Codable, Equatable {
        var ids: [String]
        var changed: Date
    }

    nonisolated struct State: Codable, Equatable {
        /// By record name.
        var notes: [String: Note] = [:]
        var orders: [String: Order] = [:]
        /// Added on another device, and not fetched here yet.
        var waiting: Set<String> = []
        var hasStarted = false
    }

    private static let torrents = "order/torrents", streams = "order/streams"
    /// Of everything there was before the devices were paired: what the others have goes first.
    private nonisolated static let longAgo = Date(timeIntervalSinceReferenceDate: 0)

    private(set) var state: State
    private let store: ExtensionStore
    private let providers: StreamProviderStore
    private let settings: BocchiSettings
    private let save: (State) -> Void
    private let changed: () -> Void
    private let fetch: @MainActor (Note) async throws -> Void
    /// Making the sources here like those of the other devices: no change of the user's.
    private var isApplying = false
    private var fetching: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()

    /// - Parameters:
    ///   - changed: Called when the user changed something here.
    ///   - fetch: Adds a source by its address. Tests bring their own.
    init(store: ExtensionStore = .shared, providers: StreamProviderStore = .shared, settings: BocchiSettings = .shared,
         state: State, save: @escaping (State) -> Void, changed: @escaping () -> Void = {},
         fetch: (@MainActor (Note) async throws -> Void)? = nil) {
        self.store = store
        self.providers = providers
        self.settings = settings
        self.state = state
        self.save = save
        self.changed = changed
        self.fetch = fetch ?? { note in
            switch note.kind {
            case .shiru: _ = try await store.add(note.address, only: note.id)
            case .seanime: _ = try await providers.add(note.address, only: note.id)
            }
        }
        // A list that couldn't be read isn't one the user emptied: what it had is fetched again.
        let present = present()
        for (name, note) in state.notes where !note.isRemoved && present[name] == nil {
            let hasLostTrack = switch note.kind {
            case .shiru: store.hasLostTrack
            case .seanime: providers.hasLostTrack
            }
            if hasLostTrack { self.state.waiting.insert(name) }
        }
        // They publish before they have changed.
        store.$sources.map { _ in }.merge(with: providers.$providers.map { _ in }, settings.$torrentSourceOrder.map { _ in })
            .dropFirst(3)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in
                guard let self, self.noteChanges() else { return }
                self.changed()
            }
            .store(in: &subscriptions)
    }

    /// The names of those that couldn't be fetched yet.
    var waitingNames: [String] { state.waiting.compactMap { state.notes[$0]?.name }.sorted() }

    // MARK: - What the user changed here

    private func present() -> [String: Note] {
        let shiru = store.sources.map { source in
            Note(kind: .shiru, id: source.id, name: source.config.name, address: source.manifestURL, enabled: source.enabled,
                 settings: source.settings, changed: .distantPast)
        }
        let seanime = providers.providers.map { provider in
            Note(kind: .seanime, id: provider.id, name: provider.manifest.name, address: provider.manifestURL, enabled: provider.enabled,
                 settings: provider.values.mapValues(JSONValue.string), changed: .distantPast)
        }
        return Dictionary((shiru + seanime).map { ($0.record, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Writes down what is different from last time, and when. While there is no network, too.
    @discardableResult
    func noteChanges(now: Date = Date()) -> Bool {
        guard !isApplying else { return false }
        let before = state, present = present(), when = state.hasStarted ? now : Self.longAgo
        for (name, var note) in present {
            // From this Mac's disk: nothing another device could fetch, or has a say in.
            if ExtensionStore.isLocal(note.address) { continue }
            if let old = state.notes[name] {
                if old.isSame(as: note) { continue }
                if !old.isRemoved { note.address = old.address }
            }
            note.changed = when
            state.notes[name] = note
        }
        for (name, note) in state.notes where !note.isRemoved && !state.waiting.contains(name) && present[name] == nil {
            state.notes[name]?.isRemoved = true
            // Nor what it was set up with, which may be a password.
            state.notes[name]?.settings = [:]
            state.notes[name]?.changed = when
        }

        let order = settings.torrentSourceOrder
        if state.orders[Self.torrents]?.ids ?? [] != order { state.orders[Self.torrents] = Order(ids: order, changed: when) }
        let streaming = providers.streamingProviders.map(\.id), noted = state.orders[Self.streams]?.ids ?? []
        // A new one at the end, or one missing, is no other order.
        if !streaming.isEmpty, noted.isEmpty || TorrentSources.sorted(streaming, by: noted, id: { $0 }) != streaming {
            state.orders[Self.streams] = Order(ids: streaming + noted.filter { !streaming.contains($0) }, changed: when)
        }
        state.hasStarted = true
        guard state != before else { return false }
        save(state)
        return true
    }

    // MARK: - SyncedData

    var prefixes: [String] { ["source/", "order/"] }

    func contents() -> [String: Data] {
        noteChanges()
        return state.notes.mapValues(SyncCoding.encode).merging(state.orders.mapValues(SyncCoding.encode)) { a, _ in a }
    }

    func merge(_ incoming: [String: Data], isFirst: Bool) -> [String: Data] {
        noteChanges()
        var read: [String: Data] = [:]
        for (name, data) in incoming {
            if name.hasPrefix("order/") {
                guard let theirs = SyncCoding.decode(data, as: Order.self) else { continue }
                read[name] = SyncCoding.encode(theirs)
                if let mine = state.orders[name], Self.isNewer(mine, mine.changed, than: theirs, theirs.changed) { continue }
                state.orders[name] = theirs
            } else {
                guard let theirs = SyncCoding.decode(data, as: Note.self), theirs.record == name, !ExtensionStore.isLocal(theirs.address) else { continue }
                read[name] = SyncCoding.encode(theirs)
                if let mine = state.notes[name] {
                    if isFirst, theirs.isRemoved, !mine.isRemoved {
                        // Removed there before this device came: pairing takes nothing away.
                        state.notes[name]?.changed = max(Date(), theirs.changed.addingTimeInterval(1))
                        continue
                    }
                    if Self.isNewer(mine, mine.changed, than: theirs, theirs.changed) { continue }
                }
                state.notes[name] = theirs
            }
        }
        apply()
        return read
    }

    /// The same answer on every device, also for two changes at the same moment.
    private nonisolated static func isNewer(_ mine: some Encodable, _ changed: Date, than theirs: some Encodable, _ theirChange: Date) -> Bool {
        if changed != theirChange { return changed > theirChange }
        return SyncCoding.encode(mine).lexicographicallyPrecedes(SyncCoding.encode(theirs))
    }

    /// Makes the sources here what the notes say.
    private func apply() {
        isApplying = true
        let present = present()
        for (name, note) in state.notes {
            if let here = present[name], ExtensionStore.isLocal(here.address) {
                state.waiting.remove(name)
            } else if note.isRemoved {
                state.waiting.remove(name)
                guard present[name] != nil else { continue }
                switch note.kind {
                case .shiru: store.remove(note.id)
                case .seanime: providers.remove(note.id)
                }
            } else if present[name] != nil {
                state.waiting.remove(name)
                configure(note)
            } else {
                state.waiting.insert(name)
            }
        }
        applyOrders()
        isApplying = false
        save(state)
        fetchWaiting()
    }

    private func configure(_ note: Note) {
        switch note.kind {
        case .shiru: store.configure(note.id, enabled: note.enabled, settings: note.settings)
        case .seanime: providers.configure(note.id, enabled: note.enabled, values: note.settings.compactMapValues(\.string))
        }
    }

    private func applyOrders() {
        if let ids = state.orders[Self.torrents]?.ids, ids != settings.torrentSourceOrder { settings.torrentSourceOrder = ids }
        if let ids = state.orders[Self.streams]?.ids { providers.orderStreamingProviders(by: ids) }
    }

    /// Fetches the sources added on another device. One that can't be is tried again with the next sync.
    func fetchWaiting() {
        guard fetching == nil, !state.waiting.isEmpty else { return }
        fetching = Task {
            for name in state.waiting.sorted() {
                guard let note = state.notes[name], !note.isRemoved else { continue }
                do {
                    try await fetch(note)
                } catch {
                    Log.network.error("Devices: a source couldn't be fetched: \(error.localizedDescription, privacy: .private)")
                    continue
                }
                isApplying = true
                if let latest = state.notes[name], !latest.isRemoved {
                    configure(latest)
                } else {
                    // Removed meanwhile.
                    switch note.kind {
                    case .shiru: store.remove(note.id)
                    case .seanime: providers.remove(note.id)
                    }
                }
                state.waiting.remove(name)
                applyOrders()
                isApplying = false
                save(state)
            }
            fetching = nil
        }
    }

    /// Tests wait for it.
    func fetched() async { await fetching?.value }
}
