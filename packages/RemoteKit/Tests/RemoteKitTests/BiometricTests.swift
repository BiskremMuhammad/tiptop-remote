import Foundation
import Testing
@testable import RemoteKit

@Suite(.timeLimit(.minutes(1))) struct BiometricTests {
    /// The system's service, answering only when it is told to.
    private struct Service {
        let calls: Counter, go: DispatchSemaphore, call: SlowCall<Bool>
        init() {
            let counter = Counter(), semaphore = DispatchSemaphore(value: 0)
            (calls, go) = (counter, semaphore)
            call = SlowCall("test") { counter.increment(); semaphore.wait(); return true }
        }
    }

    @Test func aServiceThatNeverAnswersIsGivenUp() async {
        let service = Service(), call = service.call, start = ContinuousClock.now
        #expect(await call.answer(within: 0.2) == nil)
        #expect(ContinuousClock.now - start >= .milliseconds(190))
        // Asked again and again, it is still the one call that hangs.
        await withTaskGroup(of: Bool?.self) { group in
            for _ in 1...50 { group.addTask { await call.answer(within: 0.2) } }
            for await answer in group { #expect(answer == nil) }
        }
        #expect(service.calls.value == 1)
        service.go.signal()
    }

    @Test func aLateAnswerReachesWhoeverStillWaits() async throws {
        let service = Service(), call = service.call
        #expect(await call.answer(within: 0.05) == nil)
        async let waiting = call.answer(within: 30)
        try await Task.sleep(for: .milliseconds(200))
        // Enough for both, in case the second only came when the first was over.
        service.go.signal()
        service.go.signal()
        #expect(await waiting == true)
        service.go.signal()
        #expect(await call.answer(within: 30) == true, "and it can be asked again")
    }

    @Test func theNameIsRightFromTheStart() {
        for (model, name) in [("iPhone18,1", "Face ID"), ("iPhone14,2", "Face ID"), ("iPhone12,8", "Touch ID"), ("iPhone14,6", "Touch ID"),
                              ("iPad8,11", "Face ID"), ("iPad13,4", "Face ID"), ("iPad13,1", "Touch ID"), ("iPad13,16", "Touch ID"), ("iPad14,1", "Touch ID"),
                              ("iPad14,5", "Face ID"), ("iPad14,8", "Touch ID"), ("iPad16,1", "Touch ID"), ("iPad16,3", "Face ID"), ("arm64", "Face ID")] {
            #expect(Biometric.expected(on: model) == name, "\(model)")
        }
    }
}
