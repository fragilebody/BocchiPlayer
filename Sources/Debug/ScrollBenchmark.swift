//
//  ScrollBenchmark.swift
//  BocchiPlayer
//
//  Development only: `BOCCHI_SCROLL_BENCH=1` scrolls the page's main scroll view down and back up
//  at a steady speed, one step per display frame, and logs how long frames took. Measures scrolling
//  without anyone moving the mouse. `BOCCHI_SCROLL_ROW=1` swipes the page's first sideways row
//  instead (2 the second, and so on), right and back left.
//
//  `BOCCHI_SCROLL_REPLAY=<file>` sends recorded trackpad swipes instead, bounces at the ends included, and
//  writes where the page was on every frame to `<file>.track` (time, offset). A line of the file is an event:
//  time, time, phase, momentum phase, sideways and up/down distance.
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
    /// `BOCCHI_SCROLL_TIMER=1`: events come from a timer, 120 a second, as a trackpad sends them. The
    /// display link of the usual way holds the display at 120 Hz by itself, which hides whether the app
    /// does. The logged times are then the events', not the display's: record the screen for those.
    private static let usesTimer = ProcessInfo.processInfo.environment["BOCCHI_SCROLL_TIMER"] != nil
    private var timer: (any DispatchSourceTimer)?
    private weak var scrollView: NSScrollView?
    private var frames: [CFTimeInterval] = []
    private var last: CFTimeInterval = 0
    private var direction: CGFloat = 1
    private var passes = 0
    private let speed = CGFloat(Double(ProcessInfo.processInfo.environment["BOCCHI_SCROLL_SPEED"] ?? "") ?? 2400) // points per second
    /// The main thread's own time when the scrolling began: steadier between runs than dropped frames.
    private var cpuStart: UInt64 = 0
    /// The sideways row to swipe, from the top of the page; nil scrolls the page.
    private static let row = Int(ProcessInfo.processInfo.environment["BOCCHI_SCROLL_ROW"] ?? "")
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
        let all = Self.scrollViews(in: content).filter { Self.isInReach($0, in: content) }
        let target: NSScrollView?
        if let row = Self.row {
            let rows = all.filter { Self.isRow($0) }
                .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            target = rows.indices.contains(row - 1) ? rows[row - 1] : nil
        } else {
            target = all.filter { $0.hasVerticalScroller || $0.verticalScroller != nil }.max(by: { area($0) < area($1) })
        }
        guard let target else {
            Log.ui.error("Scroll bench: no scroll view")
            return
        }
        scrollView = target
        frames = []
        last = 0
        direction = 1
        passes = 0
        cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if let file = Self.replay { return replay(file, in: window) }
        if Self.usesTimer {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "scroll-bench", qos: .userInteractive))
            timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .nanoseconds(0))
            timer.setEventHandler { DispatchQueue.main.async { ScrollBenchmark.shared.step(at: CACurrentMediaTime(), fallback: 1.0 / 120) } }
            timer.resume()
            self.timer = timer
        } else {
            let link = window.displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        Log.ui.error("Scroll bench: started, document \(Int(target.documentView?.frame.width ?? 0)) × \(Int(target.documentView?.frame.height ?? 0)), \(String(describing: type(of: target)), privacy: .public)")
    }

    private static let replay = ProcessInfo.processInfo.environment["BOCCHI_SCROLL_REPLAY"]
    private var track: [String] = []

    private func replay(_ file: String, in window: NSWindow) {
        let events = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n")
            .map { $0.split(separator: " ").compactMap { Double($0) } }.filter { $0.count == 6 }
        guard let first = events.first?[1] else { return Log.ui.error("Scroll bench: nothing to replay") }
        track = []
        let link = window.displayLink(target: self, selector: #selector(note(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let start = CACurrentMediaTime() + 0.2
        Thread.detachNewThread {
            for event in events {
                Thread.sleep(forTimeInterval: max(0, start + event[1] - first - CACurrentMediaTime()))
                DispatchQueue.main.async {
                    ScrollBenchmark.shared.send(Int32(event[5]), phase: Int64(event[2]), momentum: Int64(event[3]))
                }
            }
            Thread.sleep(forTimeInterval: 1)
            DispatchQueue.main.async {
                ScrollBenchmark.shared.link?.invalidate()
                ScrollBenchmark.shared.link = nil
                try? ScrollBenchmark.shared.track.joined(separator: "\n").write(toFile: file + ".track", atomically: true, encoding: .utf8)
                Log.ui.error("Scroll bench: replayed \(events.count) events")
            }
        }
    }

    @objc private func note(_ link: CADisplayLink) {
        guard let clip = scrollView?.contentView else { return }
        track.append("\(CACurrentMediaTime()) \(clip.bounds.origin.y)")
    }

    /// Wider content than fits, and nothing to scroll up or down.
    private static func isRow(_ view: NSScrollView) -> Bool {
        guard let document = view.documentView, !view.isHiddenOrHasHiddenAncestor else { return false }
        return document.frame.width > view.contentView.bounds.width + 1 && document.frame.height <= view.contentView.bounds.height + 1
    }

    /// On the screen and not under another page: a covered page's rows lie at the same places.
    private static func isInReach(_ view: NSScrollView, in content: NSView) -> Bool {
        let seen = view.convert(view.bounds, to: nil).intersection(content.convert(content.bounds, to: nil))
        guard !seen.isEmpty, let parent = content.superview else { return false }
        let center = parent.convert(NSPoint(x: seen.midX, y: seen.midY), from: nil)
        return content.hitTest(center)?.isDescendant(of: view) == true
    }

    private func area(_ view: NSScrollView) -> CGFloat { view.frame.width * view.frame.height }

    /// Whether a scroll gesture is under way (a `began` phase was sent).
    private var inGesture = false

    @objc private func step(_ link: CADisplayLink) { step(at: link.timestamp, fallback: link.duration) }

    private func step(at now: CFTimeInterval, fallback: CFTimeInterval) {
        guard link != nil || timer != nil else { return }
        guard let scrollView, let document = scrollView.documentView else { finish(); return }
        let dt = last == 0 ? fallback : now - last
        if last != 0 { frames.append(dt) }
        last = now
        let clip = scrollView.contentView
        let isRow = Self.row != nil
        let end = max(0, isRow ? document.frame.width - clip.bounds.width : document.frame.height - clip.bounds.height)
        let position = isRow ? clip.bounds.origin.x : clip.bounds.origin.y
        if direction > 0, position >= end - 1 { turn() }
        else if direction < 0, position <= 1 { turn() }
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

    private func send(_ pixels: Int32, phase: Int64, momentum: Int64 = 0) {
        guard let scrollView,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Self.row == nil ? pixels : 0, wheel2: Self.row == nil ? 0 : pixels, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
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
        timer?.cancel()
        timer = nil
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
