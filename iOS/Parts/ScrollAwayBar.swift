//
//  ScrollAwayBar.swift
//  BocchiPlayer (iOS)
//
//  A bar over a page that goes while the page is scrolled down and is back with the first bit up, wherever
//  that is. The system's (`toolbarMinimizationBehavior`) takes the title and its buttons along, but not a
//  bar of our own under them.
//

import SwiftUI

extension View {
    /// Around the page's scroll view.
    func scrollAwayBar(@ViewBuilder _ bar: () -> some View) -> some View { modifier(ScrollAwayBar(bar: bar())) }
}

private struct ScrollAwayBar<Bar: View>: ViewModifier {
    let bar: Bar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Someone who hears the page couldn't know that there is a bar to bring back.
    @Environment(\.accessibilityVoiceOverEnabled) private var hearsPage
    @State private var isAway = false
    @State private var height: CGFloat = 0
    @State private var isOverPage = false
    @State private var direction = ScrollDirection()

    func body(content: Content) -> some View {
        let isAway = isAway && !hearsPage
        content
            // Its place stays the page's: were it given up, the posters would jump by it under the finger,
            // and the page's own moving would look like scrolling. So it isn't a `safeAreaBar`, whose
            // blur would stay behind: it brings its own.
            .safeAreaInset(edge: .top, spacing: 0) {
                GlassEffectContainer { bar }
                    .background {
                        Rectangle().fill(.ultraThinMaterial)
                            // As the page is behind the title: the material alone is a grey band under it.
                            .overlay(Color(.systemBackground).opacity(0.6))
                            .mask { LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                            .padding(.bottom, -8)
                            .ignoresSafeArea(edges: .horizontal)
                            // Over the bare page it would show as a grey band.
                            .opacity(isOverPage ? 1 : 0)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    // Up under the title. It stays a view, so that its row stays where it was scrolled to.
                    .offset(y: isAway ? -height : 0)
                    .opacity(isAway ? 0 : 1)
                    .allowsHitTesting(!isAway)
                    .accessibilityHidden(isAway)
            }
            .onScrollGeometryChange(for: ScrollPlace.self) { ScrollPlace($0) } action: { _, place in
                if isOverPage != (place.offset > 4) { withAnimation(.easeOut(duration: 0.15)) { isOverPage.toggle() } }
                // Only once the page fills the bar's place.
                guard let away = direction.isAway(at: place, leavingAfter: height), away != self.isAway else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { self.isAway = away }
            }
    }
}

/// How far a page is scrolled from its top, without the pulling past its ends.
nonisolated struct ScrollPlace: Equatable {
    var offset: CGFloat
    /// How far it can be.
    var length: CGFloat

    init(offset: CGFloat, length: CGFloat) { (self.offset, self.length) = (offset, length) }

    init(_ geometry: ScrollGeometry) {
        let insets = geometry.contentInsets
        length = max(geometry.contentSize.height + insets.top + insets.bottom - geometry.bounds.height, 0)
        offset = min(max(geometry.contentOffset.y + insets.top, 0), length)
    }
}

/// Which way a page is going. Not state: it changes with every frame.
@MainActor
final class ScrollDirection {
    private var turn: CGFloat = 0
    private var isDown = false

    /// Hands shake: this much counts as going the other way.
    static let down: CGFloat = 24, up: CGFloat = 8
    /// A page that hardly scrolls keeps its bar.
    static let shortest: CGFloat = 200

    /// Nil: as it was.
    func isAway(at place: ScrollPlace, leavingAfter top: CGFloat) -> Bool? {
        guard place.length > Self.shortest, place.offset > 0 else {
            (turn, isDown) = (place.offset, false)
            return false
        }
        // The farthest it went this way, from where turning back is measured.
        if isDown ? place.offset >= turn : place.offset <= turn {
            turn = place.offset
            return nil
        }
        guard abs(place.offset - turn) >= (isDown ? Self.up : Self.down), isDown || place.offset >= top else { return nil }
        (turn, isDown) = (place.offset, !isDown)
        return isDown
    }
}

/// A search field for such a bar.
struct BarSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .focused($isFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, TouchLayout.margin - 4)
        .padding(.bottom, 10)
    }
}
