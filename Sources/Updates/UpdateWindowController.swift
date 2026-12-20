//
//  UpdateWindowController.swift
//  BocchiPlayer
//
//  Dedicated native macOS Software Update window so checks triggered from the menu bar, Settings,
//  or background polling never collide with open sheets or steal focus during playback.
//

import AppKit
import SwiftUI

@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = NSHostingView(rootView: SoftwareUpdateView(updater: .shared, onClose: { [weak self] in
            self?.close()
        }))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Software Update"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = contentView
        window.delegate = self
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if case .downloading = AppUpdater.shared.state {
            AppUpdater.shared.cancelDownload()
        }
        window = nil
    }
}

private struct SoftwareUpdateView: View {
    @ObservedObject var updater: AppUpdater
    let onClose: () -> Void

    var body: some View {
        Group {
            switch updater.state {
            case .idle, .checking:
                checkingBody
            case .upToDate:
                upToDateBody
            case .available(let update):
                availableBody(update)
            case .downloading(let update, let progress, let downloaded, let total):
                progressBody(
                    update: update,
                    title: "Downloading BocchiPlayer \(update.version)…",
                    progress: progress,
                    detail: downloadDetail(downloaded: downloaded, total: total),
                    canCancel: true
                )
            case .verifying(let update):
                progressBody(
                    update: update,
                    title: "Verifying BocchiPlayer \(update.version)…",
                    progress: nil,
                    detail: "Checking SHA-256 checksum and app signature.",
                    canCancel: false
                )
            case .installing(let update):
                progressBody(
                    update: update,
                    title: "Installing BocchiPlayer \(update.version)…",
                    progress: nil,
                    detail: "BocchiPlayer will quit and reopen automatically.",
                    canCancel: false
                )
            case .failed(let message, let releaseURL):
                failedBody(message: message, releaseURL: releaseURL)
            }
        }
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: true, vertical: true)
    }

    // MARK: - States

    private var checkingBody: some View {
        HStack(alignment: .center, spacing: 16) {
            appIcon
            VStack(alignment: .leading, spacing: 6) {
                Text("Checking for updates…")
                    .font(.headline)
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var upToDateBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                appIcon
                VStack(alignment: .leading, spacing: 4) {
                    Text("You’re up to date!")
                        .font(.headline)
                    Text("BocchiPlayer \(updater.currentVersion.description) is currently the newest version available.")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("OK", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func availableBody(_ update: AppUpdate) -> some View {
        let capability = updater.installCapability
        let canAutoInstall = capability.canInstall && update.hasInstallableAsset

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                appIcon
                VStack(alignment: .leading, spacing: 4) {
                    Text("A new version of BocchiPlayer is available!")
                        .font(.headline)
                    Text("BocchiPlayer \(update.version.description) is now available — you have \(updater.currentVersion.description).")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
            }

            if !update.releaseNotes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Release Notes")
                        .font(.subheadline.weight(.semibold))
                    ScrollView {
                        Text(markdownText(update.releaseNotes))
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(height: 150)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                }
            }

            if case .unavailable(let reason) = capability {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !update.hasInstallableAsset {
                Text("This release doesn’t include a verified macOS disk image yet. Download it from GitHub instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("Skip This Version") {
                    updater.skip(update)
                }
                Spacer()
                Button("Later", action: onClose)
                    .keyboardShortcut(.cancelAction)
                if canAutoInstall {
                    Button("Install & Relaunch") {
                        updater.install(update)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("View on GitHub") {
                        NSWorkspace.shared.open(update.releasePageURL)
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func progressBody(
        update: AppUpdate,
        title: String,
        progress: Double?,
        detail: String,
        canCancel: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                appIcon
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.headline)
                    if let progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if canCancel {
                HStack {
                    Spacer()
                    Button("Cancel") { updater.cancelDownload() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func failedBody(message: String, releaseURL: URL?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                appIcon
                VStack(alignment: .leading, spacing: 4) {
                    Text("Update Error")
                        .font(.headline)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                if let releaseURL {
                    Button("Open Releases Page") {
                        NSWorkspace.shared.open(releaseURL)
                    }
                }
                Spacer()
                Button("Try Again") {
                    updater.checkForUpdates(userInitiated: true)
                }
                Button("Close", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Helpers

    private var appIcon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 56, height: 56)
    }

    private func downloadDetail(downloaded: Int64, total: Int64) -> String {
        let dl = ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)
        guard total > 0 else { return dl }
        let tot = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        return "\(dl) of \(tot)"
    }

    private func markdownText(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }
}
