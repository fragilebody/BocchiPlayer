//
//  AnimeStyle.swift
//  BocchiPlayer
//
//  The looks shared by every page: AniList's pictures and colors, the user's rating, and what cards read from
//  the environment.
//

import SwiftUI
import KitaCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Artwork straight from AniList's image URLs, kept in KitaCore's `ImageStore` like the server's.
/// AniList serves fixed sizes only; covers use `extraLarge` (about 460 px wide, the smallest that is
/// sharp on a Retina card) and `ImageStore` scales it down to `width` as it decodes.
///
/// `width` is the card's own pixel width, not rounded up to one of `AppConstants.Images.widthBuckets`
/// as the server's images are: AniList's file is the same whatever the width, so rounding up would
/// only decode every cover larger (400 px for a 280 px card, nearly twice the memory) than it shows.
enum AnimeArtwork {
    @MainActor
    static func request(id: Int, kind: String, url: String?, width: Int = Int(AppConstants.Images.posterWidth) * 2) -> ArtworkRequest? {
        guard let url, let parsed = URL(string: url) else { return nil }
        // AniList's images are public: kept once for every account.
        return ArtworkRequest(account: "anilist", ownerId: String(id), kind: kind, tag: url,
                              width: width, url: parsed)
    }

    /// One of `TallPictures`. The same request on Home and on an anime's page, so the page has the banner's at once.
    @MainActor
    static func tall(_ url: String, of id: Int) -> ArtworkRequest? { request(id: id, kind: "tall", url: url, width: TallPictures.width) }
}

extension Color {
    /// The user's own rating: yellow, darker in light mode where yellow text can't be read.
    #if os(macOS)
    static let userRating = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .systemYellow
            : NSColor(red: 0.6, green: 0.42, blue: 0, alpha: 1)
    })
    #else
    static let userRating = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemYellow : UIColor(red: 0.6, green: 0.42, blue: 0, alpha: 1)
    })
    #endif

    /// "#e4a15d"
    init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255)
    }
}

/// The user's personal AniList rating in yellow, formatted for their AniList scoring system.
struct UserRatingBadge: View {
    let score: Double
    let format: ALScoreFormat
    var compact: Bool = false

    var body: some View {
        Group {
            if format == .point3 {
                SmileyRatingIcon(level: Int(score.rounded()), size: compact ? 11 : 15)
            } else {
                HStack(spacing: compact ? 2 : 4) {
                    Image(systemName: "star.fill")
                        .imageScale(compact ? .small : .medium)
                    Text(format.formatted(score))
                        .monospacedDigit()
                }
            }
        }
        .foregroundStyle(Color.userRating)
    }
}

/// Crisp vector smiley for AniList's 3-point scoring format (`1` = frown, `2` = neutral, `3` = smile).
struct SmileyRatingIcon: View {
    let level: Int
    var size: CGFloat = 15

    var body: some View {
        Canvas { context, canvasSize in
            Self.draw(level: level, in: CGRect(origin: .zero, size: canvasSize), of: context, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Self.label(level: level))
    }

    static func label(level: Int) -> String { level <= 1 ? "Disliked" : level == 2 ? "Neutral" : "Liked" }

    static func draw(level: Int, in rect: CGRect, of context: GraphicsContext, with style: GraphicsContext.Shading) {
        var context = context
        context.translateBy(x: rect.minX, y: rect.minY)
        let s = min(rect.width, rect.height)
        let lineWidth = max(1.2, s * 0.11)
        let inset = lineWidth / 2 + 0.5
        let circleRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        context.stroke(Path(ellipseIn: circleRect), with: style, lineWidth: lineWidth)

        let eyeRadius = max(0.9, s * 0.075)
        let eyeY = s * 0.39
        for eyeX in [s * 0.35, s * 0.65] {
            let eye = CGRect(x: eyeX - eyeRadius, y: eyeY - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2)
            context.fill(Path(ellipseIn: eye), with: style)
        }

        var mouth = Path()
        let leftX = s * 0.31
        let rightX = s * 0.69
        switch level {
        case ...1:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.72))
            mouth.addQuadCurve(to: CGPoint(x: rightX, y: s * 0.72), control: CGPoint(x: s * 0.5, y: s * 0.54))
        case 2:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.65))
            mouth.addLine(to: CGPoint(x: rightX, y: s * 0.65))
        default:
            mouth.move(to: CGPoint(x: leftX, y: s * 0.60))
            mouth.addQuadCurve(to: CGPoint(x: rightX, y: s * 0.60), control: CGPoint(x: s * 0.5, y: s * 0.78))
        }
        context.stroke(mouth, with: style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
}

extension EnvironmentValues {
    /// The language titles show in (Settings ▸ Interface), for cards.
    @Entry var titleLanguage: TitleLanguage = .romaji
    /// No AniList account: list actions are left out.
    @Entry var isBrowsingAsGuest = true
    /// The signed-in user's AniList scoring format, for poster cards and rating controls.
    @Entry var scoreFormat: ALScoreFormat = .point10
}

/// Puts what every card reads into the environment, once for the window. A card observing
/// `BocchiSettings` or `SettingsStore` itself was one subscription per card, and any setting that
/// changed redrew every card; through the environment only a change of these values reaches them.
struct CardEnvironment: ViewModifier {
    @ObservedObject private var settings = BocchiSettings.shared
    @ObservedObject private var appState = AppState.shared

    func body(content: Content) -> some View {
        content
            .environment(\.titleLanguage, settings.titleLanguage)
            .environment(\.isBrowsingAsGuest, appState.isBrowsingAsGuest)
            .environment(\.scoreFormat, settings.scoreFormat)
    }
}
