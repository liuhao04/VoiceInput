import AVFoundation
import CoreAudio
import Foundation

/// Installed-app integration test: real input switching, one process and one capture object.
enum AudioRouteTest {
    static func run() {
        DispatchQueue.global().async {
            var original: AudioDeviceID = 0
            var originalRate: Double = 0
            let capture = AudioCapture()
            let lock = NSLock()
            var packets = 0
            var bytes = 0
            var failures: [String] = []
            var captureErrors: [String] = []
            let onError: (Error) -> Void = { error in
                lock.lock(); captureErrors.append(error.localizedDescription); lock.unlock()
            }
            func snapshot() -> Int { lock.lock(); defer { lock.unlock() }; return packets }
            func setDefault(_ id: AudioDeviceID) throws {
                var value = id
                var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                    0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value)
                guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            }
            func rate(_ id: AudioDeviceID) throws -> Double {
                var value: Double = 0
                var size = UInt32(MemoryLayout<Double>.size)
                var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
                guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
                return value
            }
            func setRate(_ value: Double) throws {
                var value = value
                var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                let status = AudioObjectSetPropertyData(original, &address, 0, nil,
                    UInt32(MemoryLayout<Double>.size), &value)
                guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            }
            do {
                var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                var size = UInt32(MemoryLayout.size(ofValue: original))
                let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &original)
                guard status == noErr, original != 0 else { throw NSError(domain: "RouteTest", code: 1) }
                address.mSelector = kAudioHardwarePropertyDevices
                guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
                    throw NSError(domain: "RouteTest", code: 2)
                }
                var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
                _ = devices.withUnsafeMutableBytes { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!) }
                let alternate = devices.first { id in
                    var transport: UInt32 = 0
                    var n = UInt32(MemoryLayout.size(ofValue: transport))
                    var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                    guard AudioObjectGetPropertyData(id, &property, 0, nil, &n, &transport) == noErr,
                          transport == kAudioDeviceTransportTypeBuiltIn, id != original else { return false }
                    property.mSelector = kAudioDevicePropertyStreams
                    property.mScope = kAudioDevicePropertyScopeInput
                    return AudioObjectGetPropertyDataSize(id, &property, 0, nil, &n) == noErr && n > 0
                }
                guard let alternate else { throw NSError(domain: "RouteTest: no alternate built-in microphone", code: 3) }
                try capture.start(onError: onError) { data in
                    lock.lock(); packets += 1; bytes += data.count; lock.unlock()
                }
                // Each phase includes settling time, then requires fresh packets throughout a second window.
                for (index, id) in [original, alternate, original, alternate, original].enumerated() {
                    try setDefault(id)
                    Thread.sleep(forTimeInterval: 2)
                    let before = snapshot()
                    Thread.sleep(forTimeInterval: 2)
                    let delta = snapshot() - before
                    let actual = capture.activeInputDevice
                    if actual != id { failures.append("phase \(index): bound \(actual), expected \(id)") }
                    print("ROUTE phase=\(index) device=\(id) pid=\(getpid()) actual=\(actual) freshPackets=\(delta)")
                    if delta < 5 { failures.append("phase \(index): no sustained audio") }
                }
                if CommandLine.arguments.contains("--audio-rate-test") {
                    originalRate = try rate(original)
                    for requested in [44100.0, 48000.0, 44100.0, originalRate] {
                        try setRate(requested)
                        Thread.sleep(forTimeInterval: 3)
                        let before = snapshot()
                        Thread.sleep(forTimeInterval: 2)
                        let actual = try rate(original)
                        let delta = snapshot() - before
                        print("RATE requested=\(requested) actual=\(actual) freshPackets=\(delta)")
                        if actual != requested || delta < 5 { failures.append("rate \(requested): actual=\(actual), packets=\(delta)") }
                    }
                }
                capture.stop()
                let stopped = snapshot()
                try setDefault(alternate)
                Thread.sleep(forTimeInterval: 1)
                try setDefault(original)
                Thread.sleep(forTimeInterval: 1)
                if snapshot() != stopped { failures.append("audio after stop") }
                // A new recording in the same process must also work after the switches.
                try capture.start(onError: onError) { data in lock.lock(); packets += 1; bytes += data.count; lock.unlock() }
                Thread.sleep(forTimeInterval: 2)
                if snapshot() - stopped < 5 { failures.append("restart recording failed") }
            } catch { failures.append(String(describing: error)) }
            capture.stop()
            if originalRate > 0 { do { try setRate(originalRate) } catch { failures.append("restore rate failed: \(error)") } }
            if original != 0 { do { try setDefault(original) } catch { failures.append("restore failed: \(error)") } }
            lock.lock(); failures.append(contentsOf: captureErrors); lock.unlock()
            print("ROUTE \(failures.isEmpty ? "PASS" : "FAIL") packets=\(packets) bytes=\(bytes) failures=\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
}
