//
//  TorrentRunner.swift
//  BocchiPlayer (iOS)
//
//  Tells the torrents when they may run (`TorrentRule`): whether the app is open, on which network, and whether
//  iOS lets a download go on. iOS suspends an app soon after it is left, so all that isn't playing or being kept
//  stops then.
//

import Combine
import KitaCore
import Network
import os
import TorrentKit
import UIKit

@MainActor
final class TorrentRunner {
    static let shared = TorrentRunner()

    private let manager = TorrentManager.shared
    private let mobileData = MobileData.shared
    private let copies = MacCopies.shared
    private let monitor = NWPathMonitor()
    private var subscriptions = Set<AnyCancellable>()
    private var isAppOpen = true
    private var network = TorrentRule.Network.unknown
    /// iOS has said what network there is, if any.
    private var hasAnswer = false

    /// Before the torrents are restored.
    func start() {
        guard subscriptions.isEmpty else { return }
        update()
        monitor.pathUpdateHandler = { path in
            let isMobile = path.isExpensive, isThere = path.status == .satisfied
            Task { @MainActor in self.networkChanged(isMobile: isMobile, isThere: isThere) }
        }
        monitor.start(queue: .global(qos: .userInitiated))

        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in self?.appOpened(false) }.store(in: &subscriptions)
        center.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in self?.appOpened(true) }.store(in: &subscriptions)
        center.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, manager.rule?.allowsMobileData != mobileData.isAllowed else { return }
                update()
            }.store(in: &subscriptions)
        // Picture in picture was paused, goes on, or was closed.
        AetherPlayer.shared.$playbackState.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }.store(in: &subscriptions)
        manager.startedKeeping = { DownloadTask.shared.start() }
        DownloadTask.shared.onChange = { [weak self] in self?.update() }
        manager.$rows.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showDownloads() }.store(in: &subscriptions)
        copies.onChange = { [weak self] in self?.showDownloads() }
    }

    /// The torrents, and what is copied from the user's Mac.
    var downloads: [TorrentManager.Row] { manager.rows + copies.rows }

    private func showDownloads() {
        let rows = downloads
        DownloadTask.shared.update(rows)
        show(rows)
    }

    /// Not before iOS has named the network: all are held back until then, and would show as waiting for a moment.
    private func show(_ rows: [TorrentManager.Row]) {
        if hasAnswer { ShownDownloads.shared.update(rows) }
    }

    private func appOpened(_ isOpen: Bool) {
        isAppOpen = isOpen
        if isOpen { DownloadTask.shared.appOpened() }
        update()
    }

    private func networkChanged(isMobile: Bool, isThere: Bool) {
        let isFirst = !hasAnswer
        hasAnswer = true
        defer {
            manager.isOffline = !isThere
            // Held back until now; with a network they go on, and the next update shows that.
            if isFirst, !isThere { show(downloads) }
        }
        // Without any, what there was last counts: nothing can be sent anyway.
        guard isThere else { return }
        var isMobile = isMobile
        #if DEBUG
        // `BOCCHI_MOBILE=<s>` takes the network for mobile data that long (the simulator has none).
        if let seconds = ProcessInfo.processInfo.environment["BOCCHI_MOBILE"].flatMap(Double.init) {
            isMobile = ProcessInfo.processInfo.systemUptime - launched < seconds
            if isMobile { recheck(after: seconds - (ProcessInfo.processInfo.systemUptime - launched)) }
        }
        #endif
        let new: TorrentRule.Network = isMobile ? .mobile : .unlimited
        let hasMoved = network != .unknown && new != network
        network = new
        if !isMobile { mobileData.leftMobileData() }
        update()
        // The sockets are those of the network before.
        if hasMoved, !manager.isSuspended { TorrentService.shared.engine.resume() }
    }

    #if DEBUG
    private let launched = ProcessInfo.processInfo.systemUptime

    private func recheck(after seconds: Double) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            networkChanged(isMobile: false, isThere: true)
        }
    }
    #endif

    private func update() {
        let isAllowed = mobileData.isAllowed
        if network == .mobile, !isAllowed {
            TorrentService.shared.askFirst = { try await TorrentRunner.shared.askFirst() }
        } else {
            TorrentService.shared.askFirst = nil
        }
        let rule = TorrentRule(isAppOpen: isAppOpen, network: network, allowsMobileData: isAllowed, hasTask: DownloadTask.shared.isRunning)
        if manager.rule != rule { manager.rule = rule } else { manager.follow() }
        askForStream()
    }

    private func askFirst() async throws {
        guard await mobileData.ask() else { throw CancellationError() }
        // At once: what was asked for is added next.
        update()
    }

    /// Wi-Fi went while an episode streams: the user is asked too, or it would only stand still.
    private func askForStream() {
        guard isAppOpen, network == .mobile, !mobileData.isAllowed, !mobileData.isAsking, manager.isNeededNow,
              AetherPlayer.shared.playbackState != .paused else { return }
        Task {
            if await mobileData.ask() { return update() }
            // Play asks again.
            if PlaybackManager.shared.currentSource == nil { PlaybackManager.shared.stopPlayback() } else { AetherPlayer.shared.pause() }
        }
    }
}
