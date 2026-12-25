//
//  PickerCountdown.swift
//  BocchiPlayer
//
//  The seconds before the torrent picker plays the best match by itself, on the Mac and the iPhone alike.
//

import SwiftUI
import KitaCore

struct PickerCountdown: Equatable {
    var isRunning: Bool
    var seconds = 5
    /// How many more seconds it waits for sources that haven't answered.
    var patience = 15

    @MainActor
    func waits(for search: SourceSearch) -> Bool { !search.allAnswered && patience > 0 }
}

/// Counts down, prepares the torrent that will play, and plays it.
struct CountingDown: ViewModifier {
    let request: TorrentPickerPresenter.Request
    @ObservedObject private var search: SourceSearch
    @Binding var countdown: PickerCountdown
    let play: (TorrentResult) -> Void

    init(request: TorrentPickerPresenter.Request, countdown: Binding<PickerCountdown>, play: @escaping (TorrentResult) -> Void) {
        self.request = request
        search = request.search
        _countdown = countdown
        self.play = play
    }

    func body(content: Content) -> some View {
        content
            // A task, not a timer publisher kept on the view: this struct is made again whenever the
            // presenting view redraws, and a new publisher would start the second over each time.
            .task(id: countdown.isRunning) {
                while countdown.isRunning, countdown.seconds > 0 {
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    if countdown.waits(for: search) { countdown.patience -= 1 } else { countdown.seconds -= 1 }
                }
                if countdown.isRunning, let best = search.best { play(best) }
            }
            .onChange(of: search.best?.id, initial: true) {
                // It plays in a few seconds: by then it has peers. (The search may go on while the sheet closes, and
                // what is prepared then would stay unnoticed.)
                if countdown.isRunning, isOpen, let best = search.best {
                    TorrentPreparer.shared.prepare(best)
                    TorrentPreparer.shared.setIsAboutToPlay(isAboutToPlay)
                }
            }
            .onChange(of: isAboutToPlay) {
                // Choosing one ends the countdown as well, and that one is about to play.
                guard isOpen else { return }
                TorrentPreparer.shared.setIsAboutToPlay(isAboutToPlay)
            }
    }

    /// Nothing was chosen yet, nor was it cancelled.
    private var isOpen: Bool { TorrentPickerPresenter.shared.request?.id == request.id }

    /// The seconds are counting down, and nobody has stepped in.
    private var isAboutToPlay: Bool { countdown.isRunning && !countdown.waits(for: search) }
}
