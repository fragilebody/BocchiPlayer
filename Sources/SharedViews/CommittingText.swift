//
//  CommittingText.swift
//  BocchiPlayer
//
//  A text field that saves when editing ends.
//

import SwiftUI

/// A text control that edits a draft and saves it when editing ends (Return, leaving the field, or
/// the tab going away), not on every keystroke. What these fields save is observed by every card
/// in the library window or applied to the torrent session, so a save per keystroke redrew the
/// library and re-sent libtorrent's settings for each letter typed.
struct CommittingText<Field: View>: View {
    let value: String
    let commit: (String) -> Void
    @ViewBuilder let field: (Binding<String>) -> Field
    /// What is typed, until it is saved; nil shows `value`.
    @State private var draft: String?
    @FocusState private var isFocused: Bool

    init(_ value: String, commit: @escaping (String) -> Void, @ViewBuilder field: @escaping (Binding<String>) -> Field) {
        self.value = value
        self.commit = commit
        self.field = field
    }

    var body: some View {
        field(Binding(get: { draft ?? value }, set: { draft = $0 }))
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        guard let typed = draft else { return }
        draft = nil
        if typed != value { commit(typed) }
    }
}
