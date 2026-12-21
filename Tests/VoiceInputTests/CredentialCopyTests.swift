import Foundation
import XCTest
@testable import VoiceInput

final class CredentialCopyTests: XCTestCase {
    func testFirstMigrationAndReturnToDMG() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("credentials.json")
        let transfer = root.appendingPathComponent("testflight-import.json")
        let sandbox = root.appendingPathComponent("sandbox/credentials.json")
        let first = Data(#"{"volcAppId":"one","volcAccessToken":"test"}"#.utf8)
        let second = Data(#"{"volcAppId":"two","volcAccessToken":"test"}"#.utf8)
        func prepare() throws {
            try CredentialsStore.prepareCopies(original: original, sandbox: sandbox)
        }
        try prepare()
        XCTAssertFalse(fm.fileExists(atPath: transfer.path))
        try first.write(to: original)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: original.path)
        try prepare()
        XCTAssertEqual(try Data(contentsOf: transfer), first)
        XCTAssertEqual(try Data(contentsOf: original), first)
        XCTAssertEqual(try fm.attributesOfItem(atPath: transfer.path)[.posixPermissions] as? Int, 0o600)
        try second.write(to: original)
        try prepare()
        XCTAssertEqual(try Data(contentsOf: transfer), second)
        try fm.createDirectory(at: sandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: transfer, to: sandbox)
        try first.write(to: sandbox)
        try prepare()
        XCTAssertEqual(try Data(contentsOf: original), second)
        XCTAssertFalse(fm.fileExists(atPath: transfer.path))
        try fm.removeItem(at: original)
        try prepare()
        XCTAssertEqual(try Data(contentsOf: original), first)
        XCTAssertEqual(try fm.attributesOfItem(atPath: original.path)[.posixPermissions] as? Int, 0o600)
        try second.write(to: original)
        XCTAssertEqual(try Data(contentsOf: sandbox), first)
    }
}
