//
//  MobileData.swift
//  BocchiPlayer (iOS)
//
//  Whether torrents may use mobile data. The user is asked when the first one is needed, and again after the next
//  time on mobile data, unless they chose to always allow it.
//

import Foundation
import Observation

@MainActor
@Observable
final class MobileData {
    static let shared = MobileData()
    static let alwaysKey = "TorrentsUseMobileData"

    /// The question the user is asked, each with a number of its own.
    private(set) var question: Int?
    @ObservationIgnored private var asked = 0
    var isAsking: Bool { question != nil }
    /// Yes, until there is Wi-Fi again.
    private(set) var isAllowedForNow = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Bool, Never>] = []

    var isAllowed: Bool { isAllowedForNow || UserDefaults.standard.bool(forKey: Self.alwaysKey) }

    enum Answer { case once, always, no }

    /// - Returns: Whether the user agreed.
    func ask() async -> Bool {
        if isAllowed { return true }
        if question == nil {
            asked += 1
            question = asked
        }
        return await withCheckedContinuation { waiting.append($0) }
    }

    func answer(_ answer: Answer) {
        switch answer {
        case .once: isAllowedForNow = true
        // Only the setting, so that turning it off counts at once.
        case .always: UserDefaults.standard.set(true, forKey: Self.alwaysKey)
        case .no: break
        }
        finish()
    }

    /// There is Wi-Fi: nothing to ask any more, and the next time is another.
    func leftMobileData() {
        isAllowedForNow = false
        finish(true)
    }

    private func finish(_ isAllowed: Bool? = nil) {
        question = nil
        let answers = waiting
        waiting = []
        for continuation in answers { continuation.resume(returning: isAllowed ?? self.isAllowed) }
    }
}
