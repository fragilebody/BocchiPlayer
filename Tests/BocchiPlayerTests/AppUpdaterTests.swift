//
//  AppUpdaterTests.swift
//  BocchiPlayerTests
//
//  Verifies SemVer parsing/ordering, GitHub Releases asset validation, SHA-256 checksum parsing
//  and streaming hashing, install capability checks, and update preference persistence.
//

import Foundation
import Testing
@testable import BocchiPlayer

@Suite("AppUpdater")
struct AppUpdaterTests {

    // MARK: - SemanticVersion

    @Test func parsesAndOrdersSemanticVersions() {
        #expect(SemanticVersion("v1.0.0") == SemanticVersion(major: 1, minor: 0, patch: 0))
        #expect(SemanticVersion("V2.3") == SemanticVersion(major: 2, minor: 3, patch: 0))
        #expect(SemanticVersion("1.2.3+build.42") == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(SemanticVersion("1.10.0")! > SemanticVersion("1.2.0")!)
        #expect(SemanticVersion("2.0.0")! > SemanticVersion("1.99.99")!)
        #expect(SemanticVersion("1.1.0-beta.2")! > SemanticVersion("1.1.0-beta.1")!)
        #expect(SemanticVersion("1.1.0-beta.10")! > SemanticVersion("1.1.0-beta.2")!)
        #expect(SemanticVersion("1.1.0")! > SemanticVersion("1.1.0-rc.1")!)
        #expect(SemanticVersion("1.1.0-rc.1")!.isPrerelease)
        #expect(!SemanticVersion("1.1.0")!.isPrerelease)
        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("1") == nil)
        #expect(SemanticVersion("abc") == nil)
        #expect(SemanticVersion("1.2.3-") == nil)
    }

    // MARK: - GitHubRelease & AppUpdate

    @Test func selectsTrustedArm64DMGAndCompanionSHA256() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "name": "v1.2.0",
          "body": "- Better upscaler\\n- Faster startup",
          "html_url": "https://github.com/fragilebody/BocchiPlayer/releases/tag/v1.2.0",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-20T01:00:00Z",
          "assets": [
            {
              "name": "BocchiPlayer-1.2.0-arm64.dmg",
              "browser_download_url": "https://github.com/fragilebody/BocchiPlayer/releases/download/v1.2.0/BocchiPlayer-1.2.0-arm64.dmg",
              "size": 31457280
            },
            {
              "name": "BocchiPlayer-1.2.0-arm64.dmg.sha256",
              "browser_download_url": "https://github.com/fragilebody/BocchiPlayer/releases/download/v1.2.0/BocchiPlayer-1.2.0-arm64.dmg.sha256",
              "size": 96
            }
          ]
        }
        """
        let release = try GitHubRelease.decode(from: Data(json.utf8))
        let update = try #require(AppUpdate.from(release, newerThan: SemanticVersion("1.0.0")!))
        #expect(update.version == SemanticVersion("1.2.0"))
        #expect(update.dmgName == "BocchiPlayer-1.2.0-arm64.dmg")
        #expect(update.dmgSize == 31_457_280)
        #expect(update.hasInstallableAsset)
        #expect(update.releaseNotes.contains("Better upscaler"))
    }

    @Test func ignoresEqualOlderDraftOrPrereleaseTags() throws {
        func makeRelease(tag: String, draft: Bool = false, prerelease: Bool = false) throws -> GitHubRelease {
            let json = """
            {
              "tag_name": "\(tag)",
              "name": "\(tag)",
              "body": "",
              "html_url": "https://github.com/fragilebody/BocchiPlayer/releases/tag/\(tag)",
              "draft": \(draft),
              "prerelease": \(prerelease),
              "assets": []
            }
            """
            return try GitHubRelease.decode(from: Data(json.utf8))
        }

        let current = SemanticVersion("1.2.0")!
        #expect(AppUpdate.from(try makeRelease(tag: "v1.2.0"), newerThan: current) == nil)
        #expect(AppUpdate.from(try makeRelease(tag: "v1.1.9"), newerThan: current) == nil)
        #expect(AppUpdate.from(try makeRelease(tag: "v1.3.0", draft: true), newerThan: current) == nil)
        #expect(AppUpdate.from(try makeRelease(tag: "v1.3.0", prerelease: true), newerThan: current) == nil)
        #expect(AppUpdate.from(try makeRelease(tag: "v1.3.0-beta.1"), newerThan: current) == nil)
    }

    @Test func rejectsUntrustedAssetHostsAndNonHTTPS() throws {
        let json = """
        {
          "tag_name": "v1.5.0",
          "name": "v1.5.0",
          "body": "",
          "html_url": "https://github.com/fragilebody/BocchiPlayer/releases/tag/v1.5.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "BocchiPlayer-1.5.0-arm64.dmg",
              "browser_download_url": "https://evil.example.com/BocchiPlayer-1.5.0-arm64.dmg",
              "size": 100
            },
            {
              "name": "BocchiPlayer-1.5.0-arm64.dmg.sha256",
              "browser_download_url": "http://github.com/fragilebody/BocchiPlayer/releases/download/v1.5.0/BocchiPlayer-1.5.0-arm64.dmg.sha256",
              "size": 96
            }
          ]
        }
        """
        let release = try GitHubRelease.decode(from: Data(json.utf8))
        let update = try #require(AppUpdate.from(release, newerThan: SemanticVersion("1.0.0")!))
        #expect(update.dmgURL == nil)
        #expect(update.sha256URL == nil)
        #expect(!update.hasInstallableAsset)
    }

    // MARK: - SHA-256

    @Test func parsesSHA256FormatsAndHashesFile() throws {
        let expected = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        #expect(AppUpdate.parseSHA256("\(expected)  BocchiPlayer-1.0.0-arm64.dmg\n") == expected)
        #expect(AppUpdate.parseSHA256(expected.uppercased()) == expected)
        #expect(AppUpdate.parseSHA256("not-a-sha") == nil)
        #expect(AppUpdate.parseSHA256(String(repeating: "g", count: 64)) == nil)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("updater-sha-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let emptyFile = dir.appendingPathComponent("empty.bin")
        try Data().write(to: emptyFile)
        #expect(try UpdateInstaller.sha256Hex(of: emptyFile) == expected)

        let sampleFile = dir.appendingPathComponent("hello.txt")
        try Data("hello\n".utf8).write(to: sampleFile)
        #expect(try UpdateInstaller.sha256Hex(of: sampleFile) == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
    }

    // MARK: - Install capability & skip logic

    @Test func installCapabilityGuardsUnsafePaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("updater-cap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let writableApp = dir.appendingPathComponent("BocchiPlayer.app")
        #expect(UpdateInstaller.installCapability(bundleURL: writableApp, allowDebugBuild: true) == .installable)

        let mountedDMGApp = URL(fileURLWithPath: "/Volumes/BocchiPlayer 1.0.0/BocchiPlayer.app")
        #expect(!UpdateInstaller.installCapability(bundleURL: mountedDMGApp, allowDebugBuild: true).canInstall)

        let translocatedApp = URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/UUID/d/BocchiPlayer.app")
        #expect(!UpdateInstaller.installCapability(bundleURL: translocatedApp, allowDebugBuild: true).canInstall)

        let notAnApp = dir.appendingPathComponent("BocchiPlayer")
        #expect(!UpdateInstaller.installCapability(bundleURL: notAnApp, allowDebugBuild: true).canInstall)
    }

    @Test func backgroundPromptHonorsSkippedVersion() {
        let update = AppUpdate(
            version: SemanticVersion("1.2.0")!,
            tagName: "v1.2.0",
            title: "v1.2.0",
            releaseNotes: "",
            releasePageURL: BocchiConstants.Updates.releasesPageURL,
            dmgURL: nil,
            dmgName: nil,
            dmgSize: 0,
            sha256URL: nil,
            publishedAt: nil
        )
        #expect(AppUpdater.shouldPromptInBackground(for: update, skippedVersion: ""))
        #expect(AppUpdater.shouldPromptInBackground(for: update, skippedVersion: "1.1.0"))
        #expect(!AppUpdater.shouldPromptInBackground(for: update, skippedVersion: "1.2.0"))
    }

    @Test @MainActor func updateSettingsDefaultOnAndPersist() throws {
        let suiteName = "com.fragilebody.BocchiPlayer.tests.updater"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        for key in ["autoCheckForUpdates", "skippedUpdateVersion", "lastUpdateCheck"] {
            defaults.removeObject(forKey: key)
        }
        defer {
            for key in ["autoCheckForUpdates", "skippedUpdateVersion", "lastUpdateCheck"] {
                defaults.removeObject(forKey: key)
            }
        }

        let first = BocchiSettings(defaults: defaults)
        #expect(first.autoCheckForUpdates == true)
        #expect(first.skippedUpdateVersion == "")
        #expect(first.lastUpdateCheck == nil)

        let checkedAt = Date(timeIntervalSince1970: 1_797_700_000)
        first.autoCheckForUpdates = false
        first.skippedUpdateVersion = "1.2.0"
        first.lastUpdateCheck = checkedAt

        let reloaded = BocchiSettings(defaults: defaults)
        #expect(reloaded.autoCheckForUpdates == false)
        #expect(reloaded.skippedUpdateVersion == "1.2.0")
        #expect(reloaded.lastUpdateCheck == checkedAt)
    }
}
