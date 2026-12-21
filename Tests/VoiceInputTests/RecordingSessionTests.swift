import Foundation
import XCTest
@testable import VoiceInput

private final class Input: RecordingInput {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    var buffer: ((Data) -> Void)?
    var error: ((Error) -> Void)?
    var cancelledBeforeOpening = false

    func start(isCancelled: @escaping () -> Bool, onError: ((Error) -> Void)?,
               onBuffer: @escaping (Data) -> Void) throws {
        buffer = onBuffer
        error = onError
        entered.signal()
        guard release.wait(timeout: .now() + 3) == .success else {
            XCTFail("Timed out waiting for simulated hardware")
            return
        }
        cancelledBeforeOpening = isCancelled()
    }

    func stop() { stopped.signal() }
}

private final class Recognizer: RecordingRecognizer {
    var text: ((String, Bool) -> Void)?
    var error: ((Error) -> Void)?
    var packets: [Data] = []
    var lastPackets = 0
    var closed = false

    func start(onText: @escaping @Sendable (String, Bool) -> Void,
               onError: @escaping @Sendable (Error) -> Void, onReady: @escaping @Sendable () -> Void) {
        text = onText
        error = onError
    }
    func sendPCM(_ data: Data) { packets.append(data) }
    func sendLastPacket() { lastPackets += 1 }
    func close() { closed = true }
}

final class RecordingSessionTests: XCTestCase {
    func testCancelBlockedStartThenRecordAgain() {
        let oldInput = Input(), oldRecognizer = Recognizer()
        let old = RecordingSession(input: oldInput, recognizer: oldRecognizer)
        old.start(onText: { _, _ in XCTFail("stale transcript") }, onError: { _ in XCTFail("stale error") })
        XCTAssertEqual(oldInput.entered.wait(timeout: .now() + 1), .success)
        oldRecognizer.text?("queued before cancellation", true)
        old.close()
        XCTAssertTrue(oldRecognizer.closed)

        let input = Input(), recognizer = Recognizer()
        let current = RecordingSession(input: input, recognizer: recognizer)
        var results: [String] = []
        let final = expectation(description: "current final result")
        current.start(onText: { text, isFinal in
            results.append(text)
            if isFinal { final.fulfill() }
        }, onError: { _ in XCTFail("unexpected error") })
        XCTAssertEqual(input.entered.wait(timeout: .now()), .timedOut)
        oldInput.release.signal()
        XCTAssertEqual(oldInput.stopped.wait(timeout: .now() + 1), .success)
        XCTAssertTrue(oldInput.cancelledBeforeOpening)
        XCTAssertEqual(input.entered.wait(timeout: .now() + 1), .success)
        input.release.signal()

        let error = NSError(domain: "test", code: 1)
        oldInput.buffer?(Data([1]))
        oldInput.error?(error)
        oldRecognizer.text?("old", true)
        oldRecognizer.error?(error)
        input.buffer?(Data([2]))
        XCTAssertTrue(current.finishInput())
        input.buffer?(Data([3]))
        recognizer.text?("new", true)
        wait(for: [final], timeout: 1)
        XCTAssertEqual(results, ["new"])
        XCTAssertEqual(oldRecognizer.packets, [])
        XCTAssertEqual(recognizer.packets, [Data([2])])
        XCTAssertEqual(recognizer.lastPackets, 1)
        current.close()
        withExtendedLifetime(old) {} // Exercise stale callbacks even if the old session is still retained.
    }

    func testStopBeforeFirstBufferSkipsFinalWait() {
        let input = Input(), recognizer = Recognizer()
        let session = RecordingSession(input: input, recognizer: recognizer)
        session.start(onText: { _, _ in XCTFail() }, onError: { _ in XCTFail() })
        XCTAssertEqual(input.entered.wait(timeout: .now() + 1), .success)
        XCTAssertFalse(session.finishInput())
        XCTAssertEqual(recognizer.lastPackets, 0)
        session.close()
        input.release.signal()
        XCTAssertEqual(input.stopped.wait(timeout: .now() + 1), .success)
        XCTAssertTrue(input.cancelledBeforeOpening)
    }

    func testDeadlineRunsWhileHardwareBlockedAndCancelledRetryNeverOpens() {
        let input = Input(), recognizer = Recognizer()
        let session = RecordingSession(input: input, recognizer: recognizer)
        let expired = expectation(description: "main thread handles startup timeout")
        session.start(timeout: 0.1, onText: { _, _ in XCTFail() }, onError: { message in
            XCTAssertTrue(message.contains("超时"))
            session.close()
            expired.fulfill()
        })
        XCTAssertEqual(input.entered.wait(timeout: .now() + 1), .success)
        wait(for: [expired], timeout: 1)
        XCTAssertTrue(recognizer.closed)

        let skippedInput = Input()
        let skipped = RecordingSession(input: skippedInput, recognizer: Recognizer())
        skipped.start(onText: { _, _ in XCTFail() }, onError: { _ in XCTFail() })
        skipped.close()
        let lastInput = Input()
        let last = RecordingSession(input: lastInput, recognizer: Recognizer())
        last.start(onText: { _, _ in XCTFail() }, onError: { _ in XCTFail() })
        input.release.signal()
        XCTAssertEqual(lastInput.entered.wait(timeout: .now() + 1), .success)
        XCTAssertTrue(input.cancelledBeforeOpening)
        XCTAssertEqual(skippedInput.entered.wait(timeout: .now()), .timedOut)
        lastInput.release.signal()
        last.close()
    }
}
