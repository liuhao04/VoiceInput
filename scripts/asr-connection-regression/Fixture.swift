import Foundation

enum Log {
    private static let lock = NSLock()
    private static var entries: [String] = []
    static func log(_ text: String) { lock.withLock { entries.append(text) } }
    static var snapshot: [String] { lock.withLock { entries } }
    static func reset() { lock.withLock { entries.removeAll() } }
}

enum Config {
    enum Mode { case async, nostream }
    static let asrMode = Mode.async
    static var asrWebSocketURL = ""
    static let volcAppId = "test"
    static let volcAccessToken = "test"
    static let volcResourceId = "test"
    static let boostingTableId = ""
    static let replaceWordsId = ""
}
