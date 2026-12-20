//
//  AppUpdater.swift
//  BocchiPlayer
//
//  Checks GitHub Releases for newer versions of BocchiPlayer, downloads the release DMG + SHA-256
//  checksum with progress reporting, verifies integrity, and hands off to `UpdateInstaller`.
//

import AppKit
import Combine
import Foundation
import os
import KitaCore

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater(settings: .shared)

    enum State: Equatable {
        case idle
        case checking
        case upToDate(checkedAt: Date)
        case available(AppUpdate)
        case downloading(AppUpdate, progress: Double, downloadedBytes: Int64, totalBytes: Int64)
        case verifying(AppUpdate)
        case installing(AppUpdate)
        case failed(message: String, releaseURL: URL?)

        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .verifying, .installing: return true
            case .idle, .upToDate, .available, .failed: return false
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableUpdate: AppUpdate?

    private var scheduleTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var activeDownload: ActiveDownload?
    private var pendingBackgroundPrompt = false
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    private let settings: BocchiSettings

    init(settings: BocchiSettings) {
        self.settings = settings
    }

    var currentVersion: SemanticVersion {
        SemanticVersion(AppConstants.App.clientVersion) ?? SemanticVersion(major: 1, minor: 0, patch: 0)
    }

    var installCapability: InstallCapability {
        UpdateInstaller.installCapability()
    }

    /// Starts automatic update scheduling and playback-deferral observation. Safe to call once at launch.
    func start() {
        guard !started, !AppConstants.isRunningTests else { return }
        started = true

        // Clean any leftover update cache from a previous update run.
        let cacheFolder = BocchiConstants.Updates.downloadCacheFolder
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: cacheFolder)
        }

        settings.$autoCheckForUpdates
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.rescheduleAutomaticChecks(enabled: enabled)
            }
            .store(in: &cancellables)

        AppState.shared.$isPresentingPlayer
            .removeDuplicates()
            .sink { [weak self] isPlaying in
                guard let self, !isPlaying, self.pendingBackgroundPrompt, self.availableUpdate != nil else { return }
                self.pendingBackgroundPrompt = false
                UpdateWindowController.shared.show()
            }
            .store(in: &cancellables)

        rescheduleAutomaticChecks(enabled: settings.autoCheckForUpdates)
    }

    /// Checks GitHub Releases for a newer version.
    /// - Parameter userInitiated: When true, opens the Software Update window immediately and ignores
    ///   any previously skipped version.
    func checkForUpdates(userInitiated: Bool) {
        if userInitiated {
            UpdateWindowController.shared.show()
        }

        // Don't interrupt an active download/verification/install; just surface the window.
        switch state {
        case .downloading, .verifying, .installing:
            return
        case .checking:
            return
        default:
            break
        }

        checkTask?.cancel()
        state = .checking

        checkTask = Task { [weak self] in
            guard let self else { return }
            await self.performCheck(userInitiated: userInitiated)
        }
    }

    /// Presents the Software Update window for an already-discovered update (e.g., from Settings).
    func showAvailableUpdate() {
        if let update = availableUpdate, case .idle = state {
            state = .available(update)
        } else if let update = availableUpdate, case .upToDate = state {
            state = .available(update)
        }
        UpdateWindowController.shared.show()
    }

    /// Downloads, verifies, stages, and installs the given update, then relaunches BocchiPlayer.
    func install(_ update: AppUpdate) {
        guard !state.isBusy else { return }
        guard installCapability.canInstall,
              let dmgURL = update.dmgURL,
              let shaURL = update.sha256URL else {
            NSWorkspace.shared.open(update.releasePageURL)
            return
        }

        installTask?.cancel()
        state = .downloading(update, progress: 0, downloadedBytes: 0, totalBytes: update.dmgSize)

        installTask = Task { [weak self] in
            guard let self else { return }
            await self.performInstall(update, dmgURL: dmgURL, shaURL: shaURL)
        }
    }

    /// Cancels an in-flight download and returns to the available-update prompt.
    func cancelDownload() {
        activeDownload?.cancel()
        activeDownload = nil
        installTask?.cancel()
        installTask = nil
        if let update = availableUpdate {
            state = .available(update)
        } else {
            state = .idle
        }
    }

    /// Suppresses automatic prompts for `update`'s version and closes the update window.
    func skip(_ update: AppUpdate) {
        settings.skippedUpdateVersion = update.version.description
        pendingBackgroundPrompt = false
        UpdateWindowController.shared.close()
    }

    /// Whether a background check should prompt for `update` given the persisted skipped version.
    nonisolated static func shouldPromptInBackground(for update: AppUpdate, skippedVersion: String) -> Bool {
        skippedVersion != update.version.description
    }

    // MARK: - Scheduling

    private func rescheduleAutomaticChecks(enabled: Bool) {
        scheduleTask?.cancel()
        scheduleTask = nil
        guard enabled else { return }

        #if DEBUG
        // Keep Debug builds quiet on launch; manual "Check for Updates…" still works.
        return
        #else
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(for: BocchiConstants.Updates.launchCheckDelay)
            while !Task.isCancelled {
                guard let self, self.settings.autoCheckForUpdates else { return }
                let now = Date()
                let elapsed = self.settings.lastUpdateCheck.map { now.timeIntervalSince($0) } ?? .infinity
                if elapsed >= BocchiConstants.Updates.checkInterval {
                    self.checkForUpdates(userInitiated: false)
                    try? await Task.sleep(for: .seconds(BocchiConstants.Updates.checkInterval))
                } else {
                    let remaining = max(60, BocchiConstants.Updates.checkInterval - elapsed)
                    try? await Task.sleep(for: .seconds(remaining))
                }
            }
        }
        #endif
    }

    // MARK: - Check & Download Implementation

    private func performCheck(userInitiated: Bool) async {
        do {
            var request = URLRequest(url: BocchiConstants.Updates.latestReleaseURL)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("BocchiPlayer/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()

            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 404 {
                // No published releases yet.
                let now = Date()
                settings.lastUpdateCheck = now
                availableUpdate = nil
                state = .upToDate(checkedAt: now)
                return
            }
            guard (200...299).contains(http.statusCode) else {
                throw NSError(
                    domain: "BocchiUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "GitHub returned HTTP \(http.statusCode)."]
                )
            }

            let release = try GitHubRelease.decode(from: data)
            let now = Date()
            settings.lastUpdateCheck = now

            if let update = AppUpdate.from(release, newerThan: currentVersion) {
                availableUpdate = update
                state = .available(update)
                if userInitiated {
                    UpdateWindowController.shared.show()
                } else if Self.shouldPromptInBackground(for: update, skippedVersion: settings.skippedUpdateVersion) {
                    if AppState.shared.isPresentingPlayer {
                        pendingBackgroundPrompt = true
                    } else {
                        UpdateWindowController.shared.show()
                    }
                }
            } else {
                availableUpdate = nil
                pendingBackgroundPrompt = false
                state = .upToDate(checkedAt: now)
            }
        } catch is CancellationError {
            if state == .checking { state = .idle }
        } catch {
            Log.network.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            if userInitiated {
                state = .failed(
                    message: "Couldn't check for updates: \(error.localizedDescription)",
                    releaseURL: BocchiConstants.Updates.releasesPageURL
                )
            } else {
                state = .idle
            }
        }
    }

    private func performInstall(_ update: AppUpdate, dmgURL: URL, shaURL: URL) async {
        let stagingDir = BocchiConstants.Updates.downloadCacheFolder
            .appendingPathComponent(update.version.description, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            // 1. Fetch expected SHA-256 checksum first (tiny text file).
            var shaRequest = URLRequest(url: shaURL)
            shaRequest.timeoutInterval = 30
            shaRequest.setValue("BocchiPlayer/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (shaData, shaResponse) = try await URLSession.shared.data(for: shaRequest)
            try Task.checkCancellation()
            guard let shaHTTP = shaResponse as? HTTPURLResponse, (200...299).contains(shaHTTP.statusCode),
                  let shaText = String(data: shaData, encoding: .utf8),
                  let expectedSHA = AppUpdate.parseSHA256(shaText) else {
                throw NSError(
                    domain: "BocchiUpdater",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Couldn't read a valid SHA-256 checksum for this release."]
                )
            }

            // 2. Download the DMG with live progress updates.
            let destinationDMG = stagingDir.appendingPathComponent(update.dmgName ?? "BocchiPlayer.dmg")
            try? FileManager.default.removeItem(at: destinationDMG)

            let download = ActiveDownload(
                url: dmgURL,
                userAgent: "BocchiPlayer/\(currentVersion)",
                expectedSize: update.dmgSize,
                destination: destinationDMG
            ) { [weak self] downloaded, total in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let fraction = total > 0 ? min(max(Double(downloaded) / Double(total), 0), 1) : 0
                    self.state = .downloading(update, progress: fraction, downloadedBytes: downloaded, totalBytes: total)
                }
            }
            activeDownload = download
            defer { activeDownload = nil }
            try await download.run()
            try Task.checkCancellation()

            // 3. Verify SHA-256, mount DMG, verify codesign & bundle ID, stage with ditto.
            state = .verifying(update)
            let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.fragilebody.BocchiPlayer"
            let targetAppURL = Bundle.main.bundleURL
            let staged = try await UpdateInstaller.prepareInstall(
                dmgURL: destinationDMG,
                expectedSHA256: expectedSHA,
                expectedBundleID: expectedBundleID,
                targetAppURL: targetAppURL
            )
            try? FileManager.default.removeItem(at: stagingDir)
            try Task.checkCancellation()

            // 4. Spawn swap helper and cleanly terminate so WatchHistory & libtorrent flush.
            state = .installing(update)
            try UpdateInstaller.launchSwapHelperAndTerminate(staged)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: stagingDir)
            state = .available(update)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            Log.network.error("Update install failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(message: error.localizedDescription, releaseURL: update.releasePageURL)
        }
    }
}

// MARK: - Progress-reporting DMG download

private final class ActiveDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let userAgent: String
    private let expectedSize: Int64
    private let destination: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var isCancelled = false

    init(
        url: URL,
        userAgent: String,
        expectedSize: Int64,
        destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.url = url
        self.userAgent = userAgent
        self.expectedSize = expectedSize
        self.destination = destination
        self.onProgress = onProgress
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 600
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                var request = URLRequest(url: url)
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                self.session = session
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = self.task
        let session = self.session
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedSize
        onProgress(totalBytesWritten, total)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(NSError(
                domain: "BocchiUpdater",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."]
            )))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(.failure(CancellationError()))
        } else {
            finish(.failure(error))
        }
    }
}
