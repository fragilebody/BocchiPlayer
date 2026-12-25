//
//  Shown.swift
//  BocchiPlayer (iOS)
//

import KitaCore

/// An item, or a row of them, as a view shows it: `@Shown var episode: MediaItem`.
///
/// Items with the same id count as equal, and SwiftUI leaves a view as it is when all it holds is equal to
/// what it held. So a view with a plain `let episode: MediaItem` kept the empty picture and "Episode 1" of a
/// page filled from memory when the real ones came a moment later. This is equal only when everything is.
@propertyWrapper
nonisolated struct Shown<Value: ContentComparable>: Equatable {
    var wrappedValue: Value

    static func == (lhs: Shown, rhs: Shown) -> Bool { lhs.wrappedValue.hasSameContent(as: rhs.wrappedValue) }
}

nonisolated protocol ContentComparable {
    func hasSameContent(as other: Self) -> Bool
}

nonisolated extension MediaItem: ContentComparable {}
nonisolated extension Array: ContentComparable where Element == MediaItem {}
