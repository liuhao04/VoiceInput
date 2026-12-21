import XCTest
@testable import VoiceInput

final class AudioCaptureTests: XCTestCase {
    func testUnavailableHardwareMustNotReachInstallTap() {
        XCTAssertFalse(AudioCapture.validInputFormat(rate: 0, channels: 2))
        XCTAssertFalse(AudioCapture.validInputFormat(rate: 48000, channels: 0))
        XCTAssertFalse(AudioCapture.validInputFormat(rate: .nan, channels: 1))
        XCTAssertFalse(AudioCapture.validInputFormat(rate: .infinity, channels: 1))
        XCTAssertTrue(AudioCapture.validInputFormat(rate: 44100, channels: 2))
        XCTAssertTrue(AudioCapture.validInputFormat(rate: 48000, channels: 1))
    }
}
