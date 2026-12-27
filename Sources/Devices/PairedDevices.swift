//
//  PairedDevices.swift
//  BocchiPlayer
//
//  The user's own devices, paired with a code: what Settings ▸ Devices shows and does, and when they sync.
//  Off until the user turns it on; until then nothing is sent and nothing asked.
//
//  It works without a window (`AppLaunch.setUp` starts it), so closing the Mac's doesn't end it.
//

import Combine
import Foundation
import Network
import Observation
import os
import KitaCore
#if os(iOS)
import UIKit
#endif

@MainActor @Observable
final class PairedDevices {
    static let shared = PairedDevices()

    /// Kept in `devices.json`; the devices' key is in the Keychain.
    /// New fields must be optional, or an update unpairs the device.
    nonisolated struct Saved: Codable {
        /// This device's own.
        var id = UUID().uuidString
        var isOn = false
        var syncsHistory = true
        var syncsSources = true
        var others: [String: SyncedDevices.Device] = [:]
        var lastSync: Date?
        var engine = SyncEngine.State()
        var sources = SyncedSources.State()
        var sharesLibrary: Bool?
    }

    private(set) var isOn = false
    private(set) var others: [SyncedDevices.Device] = []
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    /// Why it isn't syncing, for Settings.
    private(set) var problem: String?
    /// Sources of other devices that couldn't be fetched here yet.
    private(set) var waitingSources: [String] = []
    /// Sources with more settings than the server takes.
    private(set) var oversizedSources: [String] = []
    /// The code shown now, and until when it works.
    private(set) var code: (text: String, expires: Date)?

    var syncsHistory: Bool { didSet { choiceChanged(oldValue != syncsHistory) } }
    var syncsSources: Bool { didSet { choiceChanged(oldValue != syncsSources) } }

    /// Whether the others can play this Mac's Library over the local network.
    var sharesLibrary: Bool { didSet { if oldValue != sharesLibrary { sharingChanged() } } }
    /// Why they can't at the moment.
    private(set) var sharingProblem: String?

    @ObservationIgnored private var sharer: FileSharer?
    @ObservationIgnored private var awake: (sharing: NSObjectProtocol, reading: NSObjectProtocol?)?
    @ObservationIgnored private var saved: Saved
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let secrets: any SecureStore
    @ObservationIgnored private let history: WatchHistory
    @ObservationIgnored private var keys: DeviceKeys?
    @ObservationIgnored private var server: (any SyncServer)?
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var devices: SyncedDevices?
    @ObservationIgnored private var sources: SyncedSources?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var planned: (task: Task<Void, Never>, at: Date)?
    /// Not before this, after the server failed.
    @ObservationIgnored private var pausedUntil = Date.distantPast
    @ObservationIgnored private var failures = 0
    /// The last sync didn't get through to the server.
    @ObservationIgnored private var isOffline = false
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()

    private nonisolated static let keyName = "devices.key"
    /// While an episode plays. Pausing and stopping send at once.
    private nonisolated static let playingInterval: TimeInterval = 120
    /// Play mustn't wait for long.
    nonisolated static let waitBeforePlaying: Duration = .seconds(1)

    init(file: URL? = PairedDevices.defaultFile, secrets: (any SecureStore)? = nil, history: WatchHistory = .shared) {
        self.file = file
        self.secrets = secrets ?? KeychainStore(service: Self.keychainService)
        self.history = history
        let saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        self.saved = saved
        syncsHistory = saved.syncsHistory
        syncsSources = saved.syncsSources
        lastSync = saved.lastSync
        sharesLibrary = saved.sharesLibrary ?? false
    }

    nonisolated static var defaultFile: URL? {
        #if DEBUG
        if let folder = DebugLibrary.folder { return folder.appendingPathComponent("devices.json") }
        #endif
        return StreamProviderStore.defaultFolder?.appendingPathComponent("devices.json")
    }

    private nonisolated static var keychainService: String {
        #if DEBUG
        // A test library is a device of its own.
        if let folder = DebugLibrary.folder { return AppConstants.App.keychainService + ".devices." + folder.lastPathComponent }
        #endif
        return AppConstants.App.keychainService
    }

    /// Whether this build has a server to sync through.
    var isAvailable: Bool { SyncClient.address != nil }

    // MARK: - Starting

    /// Once at launch.
    func start() {
        guard isAvailable, subscriptions.isEmpty else { return }
        NotificationCenter.default.publisher(for: AppEvent.didBecomeActive).receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isLevel else { return }
                self.syncSoon()
            }.store(in: &subscriptions)
        PlaybackManager.shared.latestResumePosition = { [weak self] item in
            guard let self, self.isOn, let id = AnimeID(item.id) else { return nil }
            async let macs: Void = MacLibrary.shared.settle()
            if self.syncsHistory, !self.isLevel { await self.sync(atMost: Self.waitBeforePlaying) }
            await macs
            guard self.syncsHistory else { return nil }
            // A film's is kept under its one episode.
            return self.history.entry(AnimeID.episode(id.mediaId, id.episode ?? 1).string)?.resumeSeconds
        }
        AetherPlayer.shared.$playbackState.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] state in
            guard let self, self.isOn, state == .paused || state == .stopped else { return }
            Task {
                // Where it stands is only written down now and then.
                if state == .paused { await PlaybackManager.shared.reportPosition() }
                self.syncSoon(after: 1)
            }
        }.store(in: &subscriptions)
        history.onChange { [weak self] in
            Task { @MainActor in self?.changedHere() }
        }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in if self?.isOffline == true { self?.syncSoon(after: 1) } }
        }
        network.start(queue: DispatchQueue(label: "PairedDevices.network"))
        guard saved.isOn else { return }
        guard let secret = secrets.string(forKey: Self.keyName).flatMap({ Data(base64Encoded: $0) }), let keys = DeviceKeys(secret: secret) else {
            // The Keychain may refuse for once: what is saved stays, for the next launch.
            problem = "BocchiPlayer couldn't read this device's key from the Keychain. Quit and reopen to try again, or turn this off and pair again."
            Log.network.error("Devices: the key couldn't be read")
            return
        }
        connect(keys)
        syncSoon()
    }

    /// - Parameter given: Tests bring their own.
    func connect(_ keys: DeviceKeys, server given: (any SyncServer)? = nil) {
        guard let server = given ?? SyncClient(token: keys.token) else { return }
        LogScrubber.register(keys.token)
        LogScrubber.register(keys.secret.base64EncodedString())
        self.keys = keys
        self.server = server
        isOn = true
        problem = nil
        devices = SyncedDevices(own: .init(id: saved.id, name: Self.deviceName, kind: Self.deviceKind, seen: .distantPast,
                                           sharesLibrary: sharesLibrary ? true : nil),
                                others: saved.others) { [weak self] in self?.othersChanged() }
        others = devices?.listed() ?? []
        makeEngine()
        startSharing()
        lookForMacs()
    }

    private func makeEngine() {
        guard let keys, let server, let devices else { return }
        var data: [any SyncedData] = [devices]
        if syncsHistory { data.append(SyncedHistory(history: history) { AppState.shared.noteWatchStateRecorded() }) }
        sources = syncsSources && Self.hasOwnSources ? SyncedSources(state: saved.sources, save: { [weak self] in
            self?.saved.sources = $0
            self?.save()
            self?.waitingSources = self?.sources?.waitingNames ?? []
        }, changed: { [weak self] in self?.syncSoon(after: 3) }) : nil
        if let sources { data.append(sources) }
        waitingSources = sources?.waitingNames ?? []
        engine = SyncEngine(keys: keys, server: server, state: saved.engine, data: data) { [weak self] in
            self?.saved.engine = $0
            self?.save()
        }
    }

    /// The sources of a copy with a test library are the user's own.
    private static var hasOwnSources: Bool {
        #if DEBUG && os(macOS)
        DebugLibrary.folder == nil
        #else
        true
        #endif
    }

    // MARK: - Pairing

    /// Starts a group with this device alone in it.
    func turnOn() async throws {
        guard !isOn else { return }
        let keys = DeviceKeys.random()
        guard let server = SyncClient(token: keys.token) else { throw SyncError.server(0) }
        try await server.start()
        try begin(keys)
    }

    /// Asks the server what a scanned or typed code stands for. The user is asked before `join`.
    func lookUp(_ text: String) async throws -> PairingCode.Offer {
        guard let code = PairingCode(text) else { throw SyncError.notACode }
        return try await SyncClient.take(code)
    }

    func join(_ offer: PairingCode.Offer) throws {
        guard let keys = DeviceKeys(secret: offer.secret) else { throw SyncError.notACode }
        if isOn { forget() }
        try begin(keys)
    }

    private func begin(_ keys: DeviceKeys) throws {
        let secret = keys.secret.base64EncodedString()
        secrets.set(secret, forKey: Self.keyName)
        guard secrets.string(forKey: Self.keyName) == secret else { throw KeychainRefused() }
        // Another id than last time: that one may have left.
        saved = Saved(isOn: true, syncsHistory: syncsHistory, syncsSources: syncsSources, sharesLibrary: sharesLibrary)
        save()
        connect(keys)
        syncNow()
    }

    struct KeychainRefused: LocalizedError {
        var errorDescription: String? { "The Keychain didn't take the devices' key." }
    }

    /// Makes a new code; the last one stops working. It syncs often while the code is shown, to see the new device.
    func showCode() async throws {
        guard let keys, let server else { return }
        let code = PairingCode()
        try await server.offer(code.seal(.init(secret: keys.secret, from: Self.deviceName)), at: code.address)
        self.code = (code.text, Date().addingTimeInterval(600))
    }

    func hideCode() { code = nil }

    /// Turns it off here. The others stay paired, and what is here stays here.
    func turnOff() async {
        devices?.leave()
        let before = lastSync, hadOthers = !others.isEmpty
        // Also when the server failed a moment ago: this is the last chance to say it.
        await PlaybackManager.wait(for: syncNow(), atMost: .seconds(3))
        let isTold = lastSync != before
        forget()
        if hadOthers, !isTold { problem = "It's off here. Your other devices couldn't be told, so they may list this one for up to two months." }
    }

    /// Unpairs all devices and deletes what the server has. Each keeps what it has.
    func reset() async throws {
        do { try await server?.deleteAll() } catch SyncError.noGroup {}
        forget()
    }

    private func forget() {
        planned?.task.cancel()
        planned = nil
        running?.cancel()
        running = nil
        if let keys {
            LogScrubber.unregister(keys.token)
            LogScrubber.unregister(keys.secret.base64EncodedString())
        }
        secrets.set(nil, forKey: Self.keyName)
        stopSharing()
        MacLibrary.shared.stop()
        (keys, server, engine, devices, sources, code) = (nil, nil, nil, nil, nil, nil)
        saved = Saved(syncsHistory: syncsHistory, syncsSources: syncsSources, sharesLibrary: sharesLibrary)
        (isOn, isSyncing, others, lastSync, problem, waitingSources, oversizedSources) = (false, false, [], nil, nil, [], [])
        isOffline = false
        save()
    }

    // MARK: - Syncing

    /// Something was played or marked here.
    private func changedHere() {
        guard isOn, syncsHistory else { return }
        syncSoon(after: AetherPlayer.shared.playbackState == .playing ? Self.playingInterval : 2)
    }

    /// Synced a moment ago.
    private var isLevel: Bool { lastSync.map { Date().timeIntervalSince($0) < 15 } ?? false }

    /// Syncs in `delay` seconds, or earlier when that was planned.
    func syncSoon(after delay: TimeInterval = 0) {
        guard isOn else { return }
        let at = max(Date().addingTimeInterval(delay), pausedUntil)
        if let planned, planned.at <= at { return }
        planned?.task.cancel()
        planned = (Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.planned = nil
            self?.syncNow()
        }, at)
    }

    /// - Returns: The sync that has everything there is now.
    @discardableResult
    func syncNow() -> Task<Void, Never>? {
        guard isOn, let engine else { return nil }
        let previous = running
        let task = Task {
            await previous?.value
            guard !Task.isCancelled, self.engine === engine else { return }
            isSyncing = true
            defer { if self.engine === engine { isSyncing = false } }
            devices?.seen()
            do {
                try await engine.sync()
                guard self.engine === engine else { return }
                (failures, pausedUntil, problem, isOffline) = (0, .distantPast, nil, false)
                oversizedSources = engine.tooLarge.compactMap { sources?.state.notes[$0]?.name }
                lastSync = Date()
                saved.lastSync = lastSync
                save()
                sources?.fetchWaiting()
            } catch {
                guard self.engine === engine, !Task.isCancelled else { return }
                await failed(error)
            }
        }
        running = task
        return task
    }

    /// Syncs, but goes on after `limit`: the app is being left, or the user waits.
    func sync(atMost limit: Duration) async {
        // Nobody waits for a server that is down.
        guard isOn, Date() >= pausedUntil else { return }
        await PlaybackManager.wait(for: syncNow(), atMost: limit)
    }

    private func failed(_ error: Error) async {
        if error as? SyncError == .noGroup {
            // The server forgets a group nobody used for half a year; every device still has everything.
            if let last = saved.lastSync, Date().timeIntervalSince(last) > SyncEngine.forgottenAfter, let keys, (try? await server?.start()) != nil {
                saved.engine = .init()
                connect(keys)
                return syncSoon()
            }
            Log.network.notice("Devices: the pairing was reset on another device")
            forget()
            problem = "The pairing was reset on another device. What was synced is still here."
            return
        }
        Log.network.error("Devices: syncing failed: \(error.localizedDescription, privacy: .public)")
        guard error is SyncError else {
            // The server isn't to blame, so there is no pause: the network coming back, the next change, Play and
            // returning to the app all try again.
            isOffline = true
            problem = "The server couldn't be reached."
            return
        }
        failures += 1
        pausedUntil = Date().addingTimeInterval(min(30 * pow(2, Double(failures - 1)), 1800))
        problem = error.localizedDescription
        syncSoon()
    }

    private func choiceChanged(_ isDifferent: Bool) {
        guard isDifferent else { return }
        saved.syncsHistory = syncsHistory
        saved.syncsSources = syncsSources
        // What the others changed while it was off was left out.
        saved.engine.since = 0
        save()
        guard isOn else { return }
        makeEngine()
        syncSoon()
    }

    private func othersChanged() {
        guard let devices else { return }
        saved.others = devices.others
        let before = Set(others.map(\.id))
        others = devices.listed()
        lookForMacs()
        // The code was used.
        if code != nil, others.contains(where: { !before.contains($0.id) }) { code = nil }
        save()
    }

    // MARK: - The Mac's files

    private func sharingChanged() {
        saved.sharesLibrary = sharesLibrary
        save()
        devices?.share(sharesLibrary)
        stopSharing()
        startSharing()
        syncSoon()
    }

    /// The Mac's side: goes on without a window. macOS slows down an app that shows none, and the others would
    /// hardly reach it, so it says that it is busy; an unused Mac may sleep all the same.
    private func startSharing() {
        #if os(macOS)
        guard isOn, sharesLibrary, sharer == nil, let keys else { return }
        let sharer = FileSharer(keys: keys, name: keys.linkName(of: saved.id)) { [weak self] problem in
            Task { @MainActor in self?.sharingProblem = problem }
        }
        self.sharer = sharer
        awake = (ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Sharing the Library"), nil)
        let library = LibraryModel.shared
        library.onPlayableChange = { [weak self] in self?.shareFiles() }
        shareFiles()
        sharer.start()
        Task { [weak self, weak sharer] in
            while let sharer, self?.sharer === sharer {
                self?.stayAwake(for: sharer)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        #endif
    }

    private func shareFiles() {
        guard let sharer, let keys else { return }
        sharer.share(LibraryModel.shared.playableFiles.compactMap { file in
            guard let mediaId = file.mediaId, let episode = file.episode else { return nil }
            return (SharedFile(id: keys.fileID(file.path), mediaId: mediaId, episode: episode, size: file.size, added: file.added,
                               quality: file.quality, kind: file.url.pathExtension.lowercased()), file.url)
        })
    }

    /// The Mac doesn't fall asleep while another device watches, nor during a short pause.
    private func stayAwake(for sharer: FileSharer) {
        let isRead = sharer.lastRead.map { Date().timeIntervalSince($0) < 600 } ?? false
        if isRead, awake?.reading == nil {
            awake?.reading = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Another device plays a file")
        } else if !isRead, let reading = awake?.reading {
            ProcessInfo.processInfo.endActivity(reading)
            awake?.reading = nil
        }
    }

    private func stopSharing() {
        sharer?.stop()
        sharer = nil
        if let awake {
            ProcessInfo.processInfo.endActivity(awake.sharing)
            awake.reading.map(ProcessInfo.processInfo.endActivity)
        }
        awake = nil
        sharingProblem = nil
    }

    /// iOS's side.
    private func lookForMacs() {
        #if os(iOS)
        guard let keys else { return }
        LibraryModel.shared.elsewhere = { MacLibrary.shared.source(for: $0) }
        MacLibrary.shared.look(for: others.filter { $0.sharesLibrary == true }.map(\.id), keys)
        #endif
    }

    private func save() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SyncCoding.encode(saved).write(to: file, options: .atomic)
        } catch {
            Log.network.error("Devices: couldn't be saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - This device

    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    private static var deviceKind: SyncedDevices.Device.Kind {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #endif
    }
}
