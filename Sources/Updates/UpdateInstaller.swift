//
//  UpdateInstaller.swift
//  BocchiPlayer
//
//  Verifies a downloaded release DMG (SHA-256 + deep codesign + bundle ID), stages the new
//  BocchiPlayer.app alongside the running bundle with `ditto`, and spawns a detached swap helper
//  that waits for clean termination before atomically replacing and relaunching the app.
//

import AppKit
import CryptoKit
import Foundation

nonisolated enum UpdateInstallError: LocalizedError, Sendable {
    case checksumMismatch(expected: String, actual: String)
    case mountFailed(String)
    case appNotFoundInDMG
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case codeSignatureInvalid(String)
    case copyFailed(String)
    case swapHelperFailed(String)

    var errorDescription: String? {
        switch self {
        case .checksumMismatch:
            return "The downloaded update failed SHA-256 verification and was discarded."
        case .mountFailed(let detail):
            return "Couldn't open the downloaded disk image (\(detail))."
        case .appNotFoundInDMG:
            return "The downloaded disk image does not contain BocchiPlayer.app."
        case .bundleIdentifierMismatch:
            return "The downloaded app does not match BocchiPlayer's bundle identifier."
        case .codeSignatureInvalid(let detail):
            return "The downloaded app failed signature verification (\(detail))."
        case .copyFailed(let detail):
            return "Couldn't stage the update (\(detail))."
        case .swapHelperFailed(let detail):
            return "Couldn't launch the update helper (\(detail))."
        }
    }
}

nonisolated enum InstallCapability: Equatable, Sendable {
    case installable
    case unavailable(reason: String)

    var canInstall: Bool {
        if case .installable = self { return true }
        return false
    }
}

nonisolated struct StagedUpdate: Sendable {
    let stagedAppURL: URL
    let targetAppURL: URL
}

nonisolated enum UpdateInstaller {
    /// Checks whether the currently running app bundle can safely be replaced in place.
    static func installCapability(
        bundleURL: URL = Bundle.main.bundleURL,
        allowDebugBuild: Bool = false
    ) -> InstallCapability {
        #if DEBUG
        if !allowDebugBuild {
            return .unavailable(reason: "Automatic installation is disabled in Debug builds. Download the release from GitHub instead.")
        }
        #endif

        let path = bundleURL.path
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return .unavailable(reason: "BocchiPlayer isn't running from an .app bundle.")
        }
        if path.contains("/AppTranslocation/") {
            return .unavailable(reason: "Move BocchiPlayer to your Applications folder to enable in-app updates.")
        }
        if path.hasPrefix("/Volumes/") {
            return .unavailable(reason: "Copy BocchiPlayer to your Applications folder before updating.")
        }

        let parent = bundleURL.deletingLastPathComponent()
        if let values = try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return .unavailable(reason: "BocchiPlayer is on a read-only volume. Move it to Applications to update automatically.")
        }
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            return .unavailable(reason: "BocchiPlayer doesn't have permission to modify \(parent.path). Download the update manually from GitHub.")
        }
        return .installable
    }

    /// Computes the lowercase SHA-256 hex digest of a file using streaming 1 MB reads.
    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = try? handle.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies the downloaded DMG, mounts it silently, validates the contained `.app`, and
    /// stages it next to `targetAppURL` on the same volume so the final rename is atomic.
    @concurrent
    static func prepareInstall(
        dmgURL: URL,
        expectedSHA256: String,
        expectedBundleID: String,
        targetAppURL: URL
    ) async throws -> StagedUpdate {
        let actualSHA = try sha256Hex(of: dmgURL)
        guard actualSHA == expectedSHA256.lowercased() else {
            throw UpdateInstallError.checksumMismatch(expected: expectedSHA256.lowercased(), actual: actualSHA)
        }

        let mountPoint = try attachDMG(at: dmgURL)
        defer { detachDMG(at: mountPoint) }

        let sourceAppURL = mountPoint.appendingPathComponent("BocchiPlayer.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceAppURL.path) else {
            throw UpdateInstallError.appNotFoundInDMG
        }

        let infoPlistURL = sourceAppURL.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any]
        let foundBundleID = info?["CFBundleIdentifier"] as? String
        guard foundBundleID == expectedBundleID else {
            throw UpdateInstallError.bundleIdentifierMismatch(expected: expectedBundleID, actual: foundBundleID)
        }

        let verifyResult = try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", sourceAppURL.path])
        guard verifyResult.status == 0 else {
            throw UpdateInstallError.codeSignatureInvalid(verifyResult.stderr.isEmpty ? "exit \(verifyResult.status)" : verifyResult.stderr)
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        let stagedAppURL = parentDir.appendingPathComponent(".BocchiPlayer.update-\(UUID().uuidString).app", isDirectory: true)
        try? FileManager.default.removeItem(at: stagedAppURL)

        // `ditto` preserves nested framework symlinks (critical for AetherEngine.framework & codesign).
        let copyResult = try runTool("/usr/bin/ditto", arguments: [sourceAppURL.path, stagedAppURL.path])
        guard copyResult.status == 0 else {
            try? FileManager.default.removeItem(at: stagedAppURL)
            throw UpdateInstallError.copyFailed(copyResult.stderr.isEmpty ? "exit \(copyResult.status)" : copyResult.stderr)
        }

        // Clear any quarantine xattr so relaunch doesn't stall on Gatekeeper translocation.
        _ = try? runTool("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path])

        return StagedUpdate(stagedAppURL: stagedAppURL, targetAppURL: targetAppURL)
    }

    /// Spawns a detached shell helper that waits for this process to exit cleanly, swaps the staged
    /// app into `targetAppURL` (rolling back on failure), and relaunches BocchiPlayer.
    @MainActor
    static func launchSwapHelperAndTerminate(_ staged: StagedUpdate) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let targetPath = staged.targetAppURL.path
        let stagedPath = staged.stagedAppURL.path
        let backupPath = staged.targetAppURL
            .deletingLastPathComponent()
            .appendingPathComponent(".BocchiPlayer.backup-\(UUID().uuidString).app")
            .path

        let script = """
        pid="$1"
        target="$2"
        staged="$3"
        backup="$4"
        i=0
        while kill -0 "$pid" 2>/dev/null; do
            i=$((i + 1))
            [ "$i" -ge 300 ] && break
            sleep 0.1
        done
        rm -rf "$backup"
        if mv "$target" "$backup"; then
            if mv "$staged" "$target"; then
                rm -rf "$backup"
                /usr/bin/open -n "$target"
                exit 0
            else
                mv "$backup" "$target" 2>/dev/null || true
            fi
        fi
        rm -rf "$staged"
        exit 1
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "bocchi-updater", "\(pid)", targetPath, stagedPath, backupPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: staged.stagedAppURL)
            throw UpdateInstallError.swapHelperFailed(error.localizedDescription)
        }

        NSApp.terminate(nil)
    }

    // MARK: - Subprocess helpers

    private struct ToolResult {
        let status: Int32
        let stdout: Data
        let stderr: String
    }

    private static func runTool(_ executable: String, arguments: [String]) throws -> ToolResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ToolResult(status: process.terminationStatus, stdout: outData, stderr: errText)
    }

    private static func attachDMG(at dmgURL: URL) throws -> URL {
        let result = try runTool("/usr/bin/hdiutil", arguments: [
            "attach", dmgURL.path, "-nobrowse", "-readonly", "-noverify", "-plist",
        ])
        guard result.status == 0 else {
            throw UpdateInstallError.mountFailed(result.stderr.isEmpty ? "exit \(result.status)" : result.stderr)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: result.stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw UpdateInstallError.mountFailed("no mount point returned")
        }
        return URL(fileURLWithPath: mountPath, isDirectory: true)
    }

    private static func detachDMG(at mountPoint: URL) {
        let first = try? runTool("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-quiet"])
        if first?.status != 0 {
            _ = try? runTool("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force", "-quiet"])
        }
    }
}
