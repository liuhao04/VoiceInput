import AppKit
import XCTest
@testable import VoiceInput

final class RecognitionFailureTests: XCTestCase {
    func testMissingSettings() {
        var values = ASRSettingsValues(appID: "a", token: "t", resourceID: "r", boostingID: "")
        XCTAssertNil(values.recordingIssue)
        values.token = " "
        XCTAssertTrue(values.recordingIssue?.contains("Access Token") == true)
        values.appID = ""
        values.resourceID = ""
        XCTAssertTrue(values.recordingIssue?.contains("App ID") == true)
        XCTAssertTrue(values.recordingIssue?.contains("Resource ID") == true)
    }

    func testNetworkFailures() {
        XCTAssertTrue(RecordingSession.recognitionMessage(URLError(.badServerResponse)).contains("拒绝"))
        XCTAssertTrue(RecordingSession.recognitionMessage(URLError(.timedOut)).contains("超时"))
        XCTAssertTrue(RecordingSession.recognitionMessage(URLError(.notConnectedToInternet)).contains("网络"))
    }

    @MainActor func testPanelErrorCannotBeInserted() async throws {
        _ = NSApplication.shared
        let panel = VoiceInputPanel()
        let message = "缺少 App ID、Access Token、Resource ID，请到「设置 → 语音识别」填写"
        panel.showRecordingError(message)
        XCTAssertTrue(panel.isShowingEmptyError)
        XCTAssertEqual(panel.textToInsert(), "")
        let view = panel.panel.contentView!
        let label = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.stringValue, message)
        XCTAssertFalse(label.isHidden)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["VOICEINPUT_PANEL_PREVIEW"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
        panel.setTextForTesting("已有文字")
        panel.showRecordingError("连接中断")
        XCTAssertFalse(panel.isShowingEmptyError)
        XCTAssertNil(label.superview)
        XCTAssertEqual(panel.textToInsert(), "已有文字")
    }
}
