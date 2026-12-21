import AVFoundation
import Foundation

enum Log { static func log(_ message: String) {} }

@main
struct RecoveryTests {
    static var assertions = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func drainMain() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
    static func main() throws {
        for failingConversion in [false, true] {
            let driver = AudioCaptureTestDriver()
            driver.conversionFails = failingConversion
            let capture = AudioCapture(testDriver: driver)
            var errors = 0
            var packets = 0
            try capture.start(onError: { _ in errors += 1 }) { _ in packets += 1 }
            for _ in 0..<30 {
                driver.now += 0.25
                if failingConversion { capture.testFeed() }
                capture.testPoll()
                drainMain()
            }
            expect(driver.opens == 4, "initial start + exactly three retries, conversionFail=\(failingConversion)")
            expect(errors == 1, "terminal error delivered exactly once")
            expect(packets == 0, "failed conversion never produces PCM")
            expect(!driver.running, "terminal failure closes input")
            if failingConversion { expect(driver.conversions > 0, "conversion fault was exercised") }
            let opens = driver.opens
            driver.device = 2
            capture.testPoll(); capture.testFeed(); drainMain()
            expect(driver.opens == opens && packets == 0 && errors == 1, "terminal state cannot restart itself")
            driver.conversionFails = false
            try capture.start(onError: { _ in errors += 1 }) { _ in packets += 1 }
            driver.now += 0.1; capture.testFeed(); capture.testPoll(); drainMain()
            expect(packets == 1 && errors == 1, "explicit restart works after terminal failure")
            capture.stop()
        }
        // Failed reopen must consume the same retry budget as a running-but-silent engine.
        do {
            let driver = AudioCaptureTestDriver()
            let capture = AudioCapture(testDriver: driver)
            var errors = 0
            try capture.start(onError: { _ in errors += 1 }) { _ in }
            driver.openFails = true
            for _ in 0..<20 { driver.now += 0.5; capture.testPoll(); drainMain() }
            expect(driver.opens == 4 && errors == 1, "open failures are bounded and reported once")
        }
        // Valid PCM really traverses AVAudioConverter, resets the budget, and can recover twice.
        do {
            let driver = AudioCaptureTestDriver()
            let capture = AudioCapture(testDriver: driver)
            var errors = 0
            var packets = 0
            try capture.start(onError: { _ in errors += 1 }) { _ in packets += 1 }
            for _ in 0..<2 {
                for _ in 0..<3 { driver.now += 1.1; capture.testPoll() }
                driver.now += 0.1; capture.testFeed(); capture.testPoll()
            }
            drainMain()
            expect(driver.opens == 7 && errors == 0 && packets == 2, "successful PCM resets retry budget")
            capture.stop()
            let stopped = driver.opens
            driver.now += 5; driver.device = 2
            capture.testPoll(); capture.testFeed(); drainMain()
            expect(driver.opens == stopped && packets == 2 && errors == 0, "stop prevents late restart/delivery")
            try capture.start(onError: { _ in errors += 1 }) { _ in packets += 1 }
            driver.now += 0.1; capture.testFeed(); capture.testPoll()
            expect(packets == 3, "same capture can restart after stop")
            capture.stop()
        }
        // Cancelling during retries must stop the recovery loop without a terminal error.
        do {
            let driver = AudioCaptureTestDriver()
            let capture = AudioCapture(testDriver: driver)
            var errors = 0
            try capture.start(onError: { _ in errors += 1 }) { _ in }
            driver.now += 1.1; capture.testPoll()
            expect(driver.opens == 2, "recovery has started before cancellation")
            capture.stop()
            for _ in 0..<10 { driver.now += 1; capture.testPoll(); drainMain() }
            expect(driver.opens == 2 && errors == 0 && !driver.running, "cancel during recovery leaves no retries or error")
        }
        // A normal configuration notification with flowing PCM must not rebuild the engine.
        do {
            let driver = AudioCaptureTestDriver()
            let capture = AudioCapture(testDriver: driver)
            try capture.start { _ in }
            for _ in 0..<20 { driver.now += 0.2; capture.testFeed(); capture.testPoll() }
            expect(driver.opens == 1, "healthy notifications cannot cause a recovery loop")
            capture.stop()
        }
        print("PASS: audio recovery (\(assertions) assertions)")
    }
}
