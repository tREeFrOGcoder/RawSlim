import Foundation
import Testing
@testable import RawSlimCore

@Suite struct AnswerTests {
    struct Refused: Error {}

    @Test func passesTheAnswerOn() async throws {
        let value: Int = try await Answer.wait(seconds: 5) { done in DispatchQueue.global().async { done(.success(7)) } }
        #expect(value == 7)
        await #expect(throws: Refused.self) { let _: Int = try await Answer.wait(seconds: 5) { done in done(.failure(Refused())) } }
    }

    /// Other tests keep every core busy, so the time limit only rules out waiting forever.
    @Test(.timeLimit(.minutes(1))) func givesUpWhenNobodyCallsBack() async {
        await #expect(throws: Answer.TimedOut.self) { let _: Int = try await Answer.wait(seconds: 0.2) { _ in } }
    }

    @Test func aLateOrSecondAnswerIsIgnored() async throws {
        let value: Int = try await Answer.wait(seconds: 0.2) { done in
            done(.success(1)); done(.success(2))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { done(.success(3)) }
        }
        try await Task.sleep(for: .seconds(0.6))
        #expect(value == 1)
    }
}
