import XCTest
@testable import VoiceInput

final class SettingsDraftTests: XCTestCase {
    func testFailedSaveRetainsDraftAndBaseline() {
        enum Failure: Error { case disk }
        let draft = SettingsDraft(value: "saved") { _ in throw Failure.disk }
        draft.value = "edited"
        XCTAssertFalse(draft.save())
        XCTAssertTrue(draft.isDirty)
        XCTAssertEqual(draft.value, "edited")
        draft.revert()
        XCTAssertEqual(draft.value, "saved")
    }

    func testSaveAndRevertDoNotWriteUntilExplicitSave() {
        var writes: [String] = []
        let draft = SettingsDraft(value: "saved") { writes.append($0) }
        draft.value = "discard"
        draft.revert()
        XCTAssertTrue(writes.isEmpty)
        draft.value = "new"
        XCTAssertTrue(draft.save())
        XCTAssertEqual(writes, ["new"])
        XCTAssertFalse(draft.isDirty)
    }

    func testASRValidationRejectsWhitespaceCredentials() {
        let value = ASRSettingsValues(appID: " ", token: "token", resourceID: "resource", boostingID: "")
        XCTAssertThrowsError(try value.validate())
    }

    func testCorrectionProbeUsesDraftConfigurationWithoutEnablingFeature() {
        let value = CorrectionSettingsValues(service: .glm, apiKey: " draft-key ")
        let request = value.requestConfiguration(quality: .balanced, timeout: 7, removeFillers: false)
        XCTAssertEqual(request.apiKey, "draft-key")
        XCTAssertEqual(request.model, "glm-5.2")
        XCTAssertEqual(request.timeout, 7)
        XCTAssertFalse(request.removeFillers)
    }
    func testProbeSendsDraftKeyAndDoesNotMutateLiveSettings() {
        let done = expectation(description: "probe completed")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsProbeProtocol.self]
        let client = TextCorrector(session: URLSession(configuration: config))
        let originalEnabled = Config.correctionEnabled
        let originalService = Config.correctionService
        let originalKey = Config.correctionAPIKey
        SettingsProbeProtocol.inspect = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer draft-only-key")
        }
        let request = CorrectionRequestConfiguration(service: .glm, model: "glm-5.2", apiKey: "draft-only-key", timeout: 3, removeFillers: true)
        client.correct(text: "测试", context: [], configuration: request) { result in
            if case .failure(let error) = result { XCTFail("Unexpected \(error)") }
            XCTAssertEqual(Config.correctionEnabled, originalEnabled)
            XCTAssertEqual(Config.correctionService, originalService)
            XCTAssertEqual(Config.correctionAPIKey, originalKey)
            done.fulfill()
        }
        wait(for: [done], timeout: 4)
        SettingsProbeProtocol.inspect = nil
    }

}

private final class SettingsProbeProtocol: URLProtocol {
    static var inspect: ((URLRequest) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.inspect?(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"choices":[{"message":{"content":"测试"}}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
