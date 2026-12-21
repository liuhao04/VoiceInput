import Foundation
import Network
import XCTest
@testable import ASRFixture

final class HandshakeTests: XCTestCase {
    private let serverQueue = DispatchQueue(label: "test.asr.server")
    private var connections: [NWConnection] = []
    private var listener: NWListener!
    private var client: VolcanoASR!

    private func startServer(webSocket: Bool, replyOnRetry: Bool = false) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        if webSocket {
            parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        }
        listener = try NWListener(using: parameters)
        let listening = expectation(description: "local server ready")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.newConnectionHandler = { connection in
            self.connections.append(connection)
            connection.start(queue: self.serverQueue)
            if replyOnRetry && self.connections.count == 2 {
                connection.receiveMessage { _, _, _, _ in
                    self.serverQueue.asyncAfter(deadline: .now() + 0.45) {
                        let context = NWConnection.ContentContext(identifier: "first response", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
                        connection.send(content: Data([0x11, 0x90, 0, 0, 0, 0, 0, 0]), contentContext: context, isComplete: true, completion: .idempotent)
                    }
                }
            }
        }
        listener.start(queue: serverQueue)
        wait(for: [listening], timeout: 3)
        Config.asrWebSocketURL = "ws://127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)"
        Log.reset()
        client = VolcanoASR(handshakeTimeout: 0.3)
    }

    override func tearDown() {
        client?.close()
        serverQueue.sync {
            listener?.cancel()
            connections.forEach { $0.cancel() }
        }
        super.tearDown()
    }

    func testUnopenedSocketUsesSystemTwiceThenDirect() throws {
        try startServer(webSocket: false)
        let failed = expectation(description: "one terminal error")
        client.start(onText: { _, _ in XCTFail() }, onError: { _ in failed.fulfill() }, onReady: { XCTFail() })
        wait(for: [failed], timeout: 6)
        let attempts = Log.snapshot.filter { $0.contains("开始握手") }
        XCTAssertEqual(attempts.count, 3)
        XCTAssertTrue(attempts[0..<min(2, attempts.count)].allSatisfy { $0.contains("路径=系统代理设置") })
        XCTAssertTrue(attempts.last?.contains("路径=直连") == true)
        XCTAssertEqual(Log.snapshot.filter { $0.contains("超时阶段=等待 WebSocket 打开") }.count, 3)
    }

    func testDelayedFirstResponseSucceedsOnSecondSystemAttempt() throws {
        try startServer(webSocket: true, replyOnRetry: true)
        let ready = expectation(description: "first response after original deadline")
        client.start(onText: { _, _ in XCTFail() }, onError: { _ in XCTFail() }, onReady: { ready.fulfill() })
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(Log.snapshot.filter { $0.contains("开始握手") && $0.contains("路径=系统代理设置") }.count, 2)
        XCTAssertTrue(Log.snapshot.contains { $0.contains("超时阶段=等待服务端首包") })
        XCTAssertTrue(Log.snapshot.contains { $0.contains("首包已收到") })
    }

    func testCloseCancelsTimeout() throws {
        try startServer(webSocket: false)
        let error = expectation(description: "no error after close")
        error.isInverted = true
        client.start(onText: { _, _ in }, onError: { _ in error.fulfill() }, onReady: {})
        client.close()
        wait(for: [error], timeout: 2.8)
        XCTAssertLessThanOrEqual(Log.snapshot.filter { $0.contains("开始握手") }.count, 1)
    }
}
