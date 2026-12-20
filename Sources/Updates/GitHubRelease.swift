//
//  GitHubRelease.swift
//  BocchiPlayer
//
//  Models and validation for GitHub Releases API responses and companion `.sha256` checksum files.
//

import Foundation

nonisolated struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }

    static func decode(from data: Data) throws -> GitHubRelease {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubRelease.self, from: data)
    }
}

/// A validated release available for installation.
nonisolated struct AppUpdate: Equatable, Sendable {
    let version: SemanticVersion
    let tagName: String
    let title: String
    let releaseNotes: String
    let releasePageURL: URL
    let dmgURL: URL?
    let dmgName: String?
    let dmgSize: Int64
    let sha256URL: URL?
    let publishedAt: Date?

    /// True when the release includes both a trusted DMG and a companion SHA-256 checksum asset.
    var hasInstallableAsset: Bool { dmgURL != nil && sha256URL != nil }

    /// Hosts permitted for GitHub Release asset downloads.
    static let trustedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    static func isTrustedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return trustedDownloadHosts.contains(host)
    }

    /// Converts a GitHub Releases payload into an `AppUpdate` if it is a published, non-prerelease
    /// release newer than `currentVersion`.
    static func from(_ release: GitHubRelease, newerThan currentVersion: SemanticVersion) -> AppUpdate? {
        guard !release.draft, !release.prerelease,
              let version = SemanticVersion(release.tagName),
              !version.isPrerelease,
              version > currentVersion else {
            return nil
        }

        let dmgAsset = selectDMGAsset(from: release.assets)
        let shaAsset: GitHubRelease.Asset?
        if let dmgAsset {
            let expectedName = "\(dmgAsset.name).sha256"
            shaAsset = release.assets.first {
                $0.name.caseInsensitiveCompare(expectedName) == .orderedSame
                    && isTrustedDownloadURL($0.browserDownloadURL)
            }
        } else {
            shaAsset = nil
        }

        let cleanTitle = release.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (cleanTitle?.isEmpty == false ? cleanTitle! : release.tagName)
        let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return AppUpdate(
            version: version,
            tagName: release.tagName,
            title: title,
            releaseNotes: notes,
            releasePageURL: release.htmlURL,
            dmgURL: dmgAsset?.browserDownloadURL,
            dmgName: dmgAsset?.name,
            dmgSize: dmgAsset?.size ?? 0,
            sha256URL: shaAsset?.browserDownloadURL,
            publishedAt: release.publishedAt
        )
    }

    private static func selectDMGAsset(from assets: [GitHubRelease.Asset]) -> GitHubRelease.Asset? {
        let trustedDMGs = assets.filter {
            $0.name.lowercased().hasSuffix(".dmg") && isTrustedDownloadURL($0.browserDownloadURL)
        }
        // Prefer an arm64 BocchiPlayer DMG; fall back to any arm64 DMG, then any DMG.
        if let match = trustedDMGs.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("bocchiplayer") && lower.contains("arm64")
        }) {
            return match
        }
        if let match = trustedDMGs.first(where: { $0.name.lowercased().contains("arm64") }) {
            return match
        }
        return trustedDMGs.first
    }

    /// Parses a `shasum -a 256` checksum file (`<64 hex>  <filename>`) or bare 64-char hex string.
    static func parseSHA256(_ text: String) -> String? {
        let firstToken = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
        guard let token = firstToken, token.count == 64,
              token.unicodeScalars.allSatisfy({
                  ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0)
              }) else {
            return nil
        }
        return token.lowercased()
    }
}
