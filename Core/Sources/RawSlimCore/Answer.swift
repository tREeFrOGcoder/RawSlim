import Foundation
import os

/// PhotoKit sometimes never calls back. Waiting forever would stall the whole run, so give up after a while.
public enum Answer {
    public struct TimedOut: Error { public init() {} }

    /// Calls `start` and returns the first answer it gives. Later answers are ignored; no answer in time throws `TimedOut`.
    public static func wait<Value: Sendable>(
        seconds: Double, for start: (@escaping @Sendable (Result<Value, any Error>) -> Void) -> Void
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Value, any Error>?>(initialState: continuation)
            let finish: @Sendable (Result<Value, any Error>) -> Void = { result in
                waiting.withLock { state in defer { state = nil }; return state }?.resume(with: result)
            }
            start(finish)
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { finish(.failure(TimedOut())) }
        }
    }
}
