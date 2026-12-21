//
//  ScrollBenchmark.swift
//  BocchiPlayer
//
//  Development only: `BOCCHI_SCROLL_BENCH=1` scrolls the page's main scroll view down and back up
//  at a steady speed, one step per display frame, and logs how long frames took. Measures scrolling
//  without anyone moving the mouse.
//

#if DEBUG
import AppKit
import QuartzCore
import os
import KitaCore

@MainActor
final class ScrollBenchmark: NSObject {
    static let shared = ScrollBenchmark()

    private var link: CADisplayLink?
    private weak var scrollView: NSScrollView?
    private var frames: [CFTimeInterval] = []
    private var last: CFTimeInterval = 0
    private var direction: CGFloat = 1
    private var passes = 0
    private let speed = CGFloat(Double(ProcessInfo.processInfo.environment["BOCCHI_SCROLL_SPEED"] ?? "") ?? 2400) // points per second
    /// The main thread's own time when the scrolling began: steadier between runs than dropped frames.
    private var cpuStart: UInt64 = 0
    private static let passes = Int(ProcessInfo.processInfo.environment["BOCCHI_SCROLL_PASSES"] ?? "") ?? 2

    /// Starts after `delay`, when the page has loaded (`BOCCHI_SCROLL_DELAY` seconds).
    func start(after delay: Duration = .seconds(Double(ProcessInfo.processInfo.environment["BOCCHI_SCROLL_DELAY"] ?? "") ?? 10)) {
        Task {
            try? await Task.sleep(for: delay)
            run()
        }
    }

    private func run() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let content = window.contentView else { return }
        let scrollViews = Self.scrollViews(in: content).filter { $0.hasVerticalScroller || $0.verticalScroller != nil }
        guard let target = scrollViews.max(by: { area($0) < area($1) }) else {
            Log.ui.error("Scroll bench: no scroll view")
            return
        }
        scrollView = target
        frames = []
        last = 0
        direction = 1
        passes = 0
        cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        Log.ui.error("Scroll bench: started, document height \(Int(target.documentView?.frame.height ?? 0))")
    }

    private func area(_ view: NSScrollView) -> CGFloat { view.frame.width * view.frame.height }

    /// Whether a scroll gesture is under way (a `began` phase was sent).
    private var inGesture = false

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, let document = scrollView.documentView else { finish(); return }
        let now = link.timestamp
        let dt = last == 0 ? link.duration : now - last
        if last != 0 { frames.append(dt) }
        last = now
        let clip = scrollView.contentView
        let maxY = max(0, document.frame.height - clip.bounds.height)
        let y = clip.bounds.origin.y
        if direction > 0, y >= maxY - 1 { turn() }
        else if direction < 0, y <= 1 { turn() }
        if passes >= Self.passes || frames.count > 3000 { finish(); return }
        // A trackpad-style scroll: phased wheel events straight to the scroll view, as a gesture
        // would send them, so SwiftUI sees the scroll begin and end.
        let delta = Int32((direction * speed * CGFloat(dt)).rounded())
        send(-delta, phase: inGesture ? 2 : 1)
        inGesture = true
    }

    private func turn() {
        send(0, phase: 4) // ended
        inGesture = false
        direction = -direction
        passes += 1
    }

    private func send(_ pixels: Int32, phase: Int64) {
        guard let scrollView,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if let window = scrollView.window {
            let center = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
            event.location = window.convertPoint(toScreen: center).flipped(in: window.screen)
        }
        if let ns = NSEvent(cgEvent: event) { scrollView.scrollWheel(with: ns) }
    }

    private func finish() {
        if inGesture { send(0, phase: 4); inGesture = false }
        link?.invalidate()
        link = nil
        guard !frames.isEmpty else { return }
        let ms = frames.map { $0 * 1000 }.sorted()
        let expected = (NSScreen.main?.maximumFramesPerSecond).map { 1000 / Double($0) } ?? 16.7
        let dropped = ms.reduce(0) { $0 + max(0, Int(($1 / expected).rounded()) - 1) }
        func pct(_ p: Double) -> Double { ms[min(ms.count - 1, Int(Double(ms.count) * p))] }
        let busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1_000_000 / frames.reduce(0, +)
        let summary = String(format: "main thread %.0f ms/s, %d frames, budget %.1f ms, p50 %.1f p95 %.1f p99 %.1f max %.1f ms, dropped %d frames (%.0f%%)",
                             busy, ms.count, expected, pct(0.5), pct(0.95), pct(0.99), ms.last ?? 0, dropped,
                             100 * Double(dropped) / Double(ms.count + dropped))
        Log.ui.error("Scroll bench: \(summary, privacy: .public)")
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for sub in view.subviews { found += scrollViews(in: sub) }
        return found
    }
}
#endif

#if DEBUG
private extension NSPoint {
    /// From AppKit's screen coordinates (origin bottom-left) to Quartz's (origin top-left).
    func flipped(in screen: NSScreen?) -> CGPoint {
        let height = NSScreen.screens.first?.frame.height ?? screen?.frame.height ?? 0
        return CGPoint(x: x, y: height - y)
    }
}
#endif
