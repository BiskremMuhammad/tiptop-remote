import CoreVideo
import Foundation
import Testing
@testable import RemoteKit

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TIPTOP_MEASURE"] == "1")) struct MeasureTests {
    private static func cpu() -> Double {
        var used = rusage()
        getrusage(RUSAGE_SELF, &used)
        return Double(used.ru_utime.tv_sec + used.ru_stime.tv_sec) + Double(used.ru_utime.tv_usec + used.ru_stime.tv_usec) / 1e6
    }

    @Test(arguments: [16_000_000, Int.max]) func aMinuteOfBlinkingThenOneJump(limit: Int) async throws {
        let tests = StillPictureTests(), way = limit == .max ? "direct" : "relay"
        let (sender, viewer, seen) = try await tests.watched(limit: limit, width: StillPictureTests.width, height: StillPictureTests.height)
        let cursors = [UInt8(0), 255].map { ink in
            let one = tests.page(0)
            CVPixelBufferLockBaseAddress(one, [])
            let luma = CVPixelBufferGetBaseAddressOfPlane(one, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(one, 0)
            for y in 400..<416 { memset(luma + y * stride + 400, Int32(ink), 2) }
            CVPixelBufferUnlockBaseAddress(one, [])
            return one
        }
        func blink(_ times: Int) async throws {
            for i in 0..<times { sender.submit(cursors[i % 2]); try await Task.sleep(for: .milliseconds(500)) }
        }
        // Until the store is empty.
        try await blink(40)
        let start = ContinuousClock.now, cpu = Self.cpu()
        try await blink(120)
        let took = (ContinuousClock.now - start) / .seconds(1), used = Self.cpu() - cpu
        let minute = seen.all.filter { $0.at >= start }.map(\.bytes)
        print("MEASURE blinking, \(way): \(String(format: "%.1f", Double(minute.count) / took)) pictures a second, \(String(format: "%.0f", Double(minute.reduce(0, +)) * 8 / took / 1000)) kbit/s, biggest \(minute.max() ?? 0), processor \(String(format: "%.1f", used / took * 100)) %")
        nonisolated(unsafe) let goal = tests.page(700)
        seen.compare { StillPictureTests.closeness($0, goal) }
        let jump = ContinuousClock.now
        sender.submit(goal)
        try await Task.sleep(for: .seconds(8))
        let steps = seen.all.filter { $0.at >= jump && $0.sharp > 0 }.map { "\(String(format: "%.2f", ($0.at - jump) / .seconds(1))) s \(String(format: "%.1f", $0.sharp)) dB" }
        print("MEASURE jump, \(way): \(steps.prefix(25).joined(separator: ", ")); last \(steps.last ?? "none")")
        viewer.close()
    }
}
