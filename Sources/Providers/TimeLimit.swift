//
//  TimeLimit.swift
//  BocchiPlayer
//

import Foundation
import os

/// What `work` answers, or nil when that takes longer than `limit`; it then goes on by itself, so what
/// it fetches is there the next time. (A task group would wait for `work` in the end, limit or not.)
nonisolated func withTimeLimit<Value: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> Value) async -> Value? {
    let waiting = OSAllocatedUnfairLock<CheckedContinuation<Value?, Never>?>(initialState: nil)
    // Whoever comes first; the other finds nobody waiting.
    let finish: @Sendable (Value?) -> Void = { value in
        let continuation = waiting.withLock { state in
            defer { state = nil }
            return state
        }
        continuation?.resume(returning: value)
    }
    return await withCheckedContinuation { continuation in
        waiting.withLock { $0 = continuation }
        Task.detached(priority: .userInitiated) { finish(await work()) }
        Task.detached {
            try? await Task.sleep(for: limit)
            finish(nil)
        }
    }
}
