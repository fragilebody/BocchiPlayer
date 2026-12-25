//
//  TouchScrollBenchmark.swift
//  BocchiPlayer (iOS)
//
//  Development only: `BOCCHI_SCROLL_BENCH=<points per second>` scrolls the page on screen down and up twice
//  and logs how many frames came late.
//

#if DEBUG
import KitaCore
import os
import UIKit

@MainActor
final class TouchScrollBenchmark: NSObject {
    static let shared = TouchScrollBenchmark()

    /// A search goes on for as long as it is scrolled.
    private static let farthest: CGFloat = 6000

    private var link: CADisplayLink?
    private weak var page: UIScrollView?
    private var speed: CGFloat = 0
    private var turns = 0
    private var last: CFTimeInterval = 0
    private var frames = 0
    private var late: [Double] = []

    func start(speed: CGFloat) {
        guard let window = UIApplication.shared.appWindow, let page = Self.pages(in: window).max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
        (self.page, self.speed, turns, last, frames, late) = (page, speed, 0, 0, 0, [])
        link = CADisplayLink(target: self, selector: #selector(step))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)
    }

    private static func pages(in view: UIView) -> [UIScrollView] {
        view.subviews.flatMap { pages(in: $0) } + [view as? UIScrollView].compactMap { $0 }.filter { $0.contentSize.height > $0.bounds.height && $0.window != nil }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let page else { return stop() }
        defer { last = link.timestamp }
        guard last > 0 else { return }
        let passed = link.timestamp - last, due = link.targetTimestamp - link.timestamp
        frames += 1
        if passed > due * 1.5 { late.append((passed - due) * 1000) }
        let top = -page.adjustedContentInset.top, bottom = min(page.contentSize.height - page.bounds.height + page.adjustedContentInset.bottom, Self.farthest)
        let y = page.contentOffset.y + speed * passed
        page.contentOffset.y = min(max(y, top), bottom)
        guard y <= top || y >= bottom else { return }
        speed = -speed
        turns += 1
        if turns == 4 { stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        let worst = late.max() ?? 0, total = late.reduce(0, +)
        Log.ui.notice("Scrolling: \(self.frames) frames, \(self.late.count) late by \(total, format: .fixed(precision: 0)) ms in all, the worst by \(worst, format: .fixed(precision: 1)) ms")
    }
}
#endif
