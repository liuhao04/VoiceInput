import CoreAudio
import Foundation

struct InputSnapshot: Codable {
    let uid: String
    let rate: Double
}
func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}
func checked(_ status: OSStatus) throws {
    guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}
func inputID() throws -> AudioDeviceID {
    var id: AudioDeviceID = 0
    var n = UInt32(MemoryLayout.size(ofValue: id))
    var a = address(kAudioHardwarePropertyDefaultInputDevice)
    try checked(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &id))
    guard id != 0 else { throw NSError(domain: "No default microphone", code: 1) }
    return id
}
func uid(_ id: AudioDeviceID) throws -> String {
    var value: Unmanaged<CFString>?
    var n = UInt32(MemoryLayout.size(ofValue: value))
    var a = address(kAudioDevicePropertyDeviceUID)
    try checked(AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value))
    guard let value else { throw NSError(domain: "Missing microphone UID", code: 8) }
    // CoreAudio's DeviceUID property transfers a retained CFObject to the caller.
    return value.takeRetainedValue() as String
}
func rate(_ id: AudioDeviceID) throws -> Double {
    var value: Double = 0
    var n = UInt32(MemoryLayout.size(ofValue: value))
    var a = address(kAudioDevicePropertyNominalSampleRate)
    try checked(AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value))
    return value
}
func device(_ uidValue: String) throws -> AudioDeviceID {
    var a = address(kAudioHardwarePropertyDevices)
    var n: UInt32 = 0
    try checked(AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n))
    var ids = [AudioDeviceID](repeating: 0, count: Int(n)/MemoryLayout<AudioDeviceID>.size)
    try checked(ids.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, $0.baseAddress!)
    })
    guard let id = ids.first(where: { (try? uid($0)) == uidValue }) else {
        throw NSError(domain: "Original microphone is disconnected; snapshot retained", code: 2)
    }
    return id
}
func awaitState(_ predicate: () throws -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    repeat {
        if try predicate() { return }
        Thread.sleep(forTimeInterval: 0.05)
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw NSError(domain: "Audio settings did not settle", code: 3)
}
func setRate(_ id: AudioDeviceID, _ requested: Double) throws {
    var value = requested
    var a = address(kAudioDevicePropertyNominalSampleRate)
    try checked(AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value))
    try awaitState { abs(try rate(id) - requested) < 0.1 }
}

do {
    guard CommandLine.arguments.count == 3 else {
        throw NSError(domain: "Usage: audio-device-state snapshot|restore|crash-after-rate-change PATH", code: 4)
    }
    let mode = CommandLine.arguments[1]
    let path = URL(fileURLWithPath: CommandLine.arguments[2])
    switch mode {
    case "snapshot":
        let id = try inputID()
        let snapshot = InputSnapshot(uid: try uid(id), rate: try rate(id))
        guard snapshot.rate.isFinite, snapshot.rate > 0, try inputID() == id else {
            throw NSError(domain: "Input changed during snapshot", code: 5)
        }
        try JSONEncoder().encode(snapshot).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    case "restore", "crash-after-rate-change":
        let snapshot = try JSONDecoder().decode(InputSnapshot.self, from: Data(contentsOf: path))
        guard snapshot.rate.isFinite, snapshot.rate > 0 else { throw NSError(domain: "Invalid snapshot", code: 6) }
        let id = try device(snapshot.uid)
        if mode == "crash-after-rate-change" {
            // Explicit fault probe, only launched under audio-route-guard.py.
            try setRate(id, abs(snapshot.rate - 44100) < 0.1 ? 48000 : 44100)
            print("Changed sample rate; terminating test worker with SIGKILL")
            fflush(stdout)
            kill(getpid(), SIGKILL)
            exit(1)
        }
        try setRate(id, snapshot.rate)
        var value = id
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        try checked(AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil,
            UInt32(MemoryLayout.size(ofValue: value)), &value))
        try awaitState { try inputID() == id && abs(rate(id) - snapshot.rate) < 0.1 }
        print("Verified original microphone and sample rate restored")
    default: throw NSError(domain: "Unknown mode", code: 7)
    }
} catch {
    fputs("Audio state error: \(error)\n", stderr)
    exit(1)
}
