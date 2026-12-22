//
//  PageBenchmark.swift
//  BocchiPlayer
//
//  Development only: `BOCCHI_PAGE_BENCH=189046,962:23` opens those anime's pages (one with an
//  episode picked) and goes back again, one after the other, and logs how long the main thread held
//  up a frame while each page slid. `BOCCHI_PAGE_ROUNDS` goes through them again (2 by default: the
//  second time, everything is kept). `BOCCHI_PAGE_HOVER=<s>` first rests the pointer on each card, so
//  to speak, for that long (`PagePreloader`). `BOCCHI_PAGE_NEST=1` opens each page from the one before,
//  then goes back through them. The logged times are the clock screen recordings use, so a
//  recording of the window can be lined up with them.
//

#if DEBUG
import AppKit
import QuartzCore
import os
import KitaCore

@MainActor
final class PageBenchmark: NSObject {
    static let shared = PageBenchmark()

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [CFTimeInterval] = []
    /// When the page started to move, and the frames since.
    private var started: CFTimeInterval?
    private var slideGaps: [CFTimeInterval] = []

    private static func number(_ name: String, _ fallback: Double) -> Double {
        ProcessInfo.processInfo.environment[name].flatMap(Double.init) ?? fallback
    }

    /// Starts after `BOCCHI_PAGE_DELAY` seconds, when the page under them has loaded.
    func start(_ list: String) {
        let pages = list.split(separator: ",").compactMap { entry -> (id: Int, episode: Int?)? in
            let parts = entry.split(separator: ":").compactMap { Int($0) }
            return parts.first.map { ($0, parts.count > 1 ? parts[1] : nil) }
        }
        Task {
            try? await Task.sleep(for: .seconds(Self.number("BOCCHI_PAGE_DELAY", 8)))
            for round in 1...max(1, Int(Self.number("BOCCHI_PAGE_ROUNDS", 2))) {
                let hover = Self.number("BOCCHI_PAGE_HOVER", 0), isNested = Self.number("BOCCHI_PAGE_NEST", 0) > 0
                for page in pages {
                    if hover > 0 {
                        PagePreloader.shared.pointer(isOver: true, .media(page.id))
                        try? await Task.sleep(for: .seconds(hover))
                    }
                    await measure("open", page.id, round, stay: Self.number("BOCCHI_PAGE_STAY", 3)) {
                        PagePreloader.shared.pointer(isOver: false, .media(page.id))
                        if let episode = page.episode {
                            BocchiNavigation.shared.show(mediaId: page.id, episode: episode)
                        } else {
                            BocchiNavigation.shared.show(mediaId: page.id)
                        }
                    }
                    if !isNested { await measure("back", page.id, round, stay: 1.5) { AppState.shared.closeDetail() } }
                }
                for page in pages.reversed() where isNested {
                    await measure("back", page.id, round, stay: 1.5) { AppState.shared.closeDetail() }
                }
            }
            Log.ui.notice("Page bench: done")
        }
    }

    private func measure(_ what: String, _ id: Int, _ round: Int, stay: Double, _ action: @escaping () -> Void) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        gaps = []
        slideGaps = []
        started = nil
        last = CACurrentMediaTime()
        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        let clicked = CACurrentMediaTime()
        action()
        // The slide, and what it may be held up by.
        try? await Task.sleep(for: .seconds(0.7))
        link.invalidate()
        let ms = gaps.map { $0 * 1000 }.sorted(by: >)
        let long = ms.filter { $0 > 20 }
        let summary = String(format: "%@ %d round %d at %.4f: longest %.0f ms, %d over 20 ms (%.0f ms together); moved after %.0f ms, %d frames, longest %.0f ms",
                             what, id, round, clicked, ms.first ?? 0, long.count, long.reduce(0, +),
                             ((started ?? clicked) - clicked) * 1000, slideGaps.count, (slideGaps.max() ?? 0) * 1000)
        let frames = slideGaps.map { String(Int(($0 * 1000).rounded())) }.joined(separator: " ")
        Log.ui.notice("Page bench: \(summary, privacy: .public) [\(frames, privacy: .public)]")
        try? await Task.sleep(for: .seconds(max(0, stay - 0.7)))
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        gaps.append(now - last)
        if AppState.shared.pageSlide.isMoving {
            if started == nil { started = now } else { slideGaps.append(now - last) }
        }
        last = now
    }
}
#endif
