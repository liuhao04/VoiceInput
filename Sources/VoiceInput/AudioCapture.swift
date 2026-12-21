import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Input-only capture. Bind the physical default input explicitly: AVAudioEngine's
/// implicit input/output aggregate can outlive its HAL device after route changes.
final class AudioCapture {
    private let control = DispatchQueue(label: "com.voiceinput.audio-control")
    private var engine: AVAudioEngine?
    private var tapInstalled = false
    private var configurationObserver: NSObjectProtocol?
    private var captureFormat: AVAudioFormat?
    private var device: AudioDeviceID = 0
    private var timer: DispatchSourceTimer?
    private var onBuffer: ((Data) -> Void)?
    private var onError: ((Error) -> Void)?
    private var recoveryAttempts = 0
    private var lastAttempt = Date.distantPast
    private let activityLock = NSLock()
    private var lastBuffer = Date.distantPast
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    // Fault injection is compiled only by scripts/test-audio-recovery.sh.
    #if AUDIO_CAPTURE_TESTING
    private var testDriver: AudioCaptureTestDriver?
    init(testDriver: AudioCaptureTestDriver? = nil) { self.testDriver = testDriver }
    func testPoll() { control.sync { checkInput() } }
    func testFeed() {
        control.sync {
            guard let callback = onBuffer else { return }
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            buffer.frameLength = 1600
            buffer.floatChannelData![0].initialize(repeating: 0, count: 1600)
            deliver(buffer, using: AVAudioConverter(from: format, to: targetFormat)!, callback: callback)
        }
    }
    #endif

    private func now() -> Date {
        #if AUDIO_CAPTURE_TESTING
        if let testDriver { return Date(timeIntervalSinceReferenceDate: testDriver.now) }
        #endif
        return Date()
    }

    private func currentInput() throws -> AudioDeviceID {
        #if AUDIO_CAPTURE_TESTING
        if let testDriver { return testDriver.device }
        #endif
        return try Self.defaultInput()
    }

    static func validInputFormat(rate: Double, channels: AVAudioChannelCount) -> Bool {
        rate.isFinite && rate > 0 && channels > 0
    }

    private static func defaultInput() throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr, id != kAudioObjectUnknown else {
            throw unavailable("系统没有可用的默认麦克风", status: status)
        }
        return id
    }

    private static func unavailable(_ message: String, status: OSStatus = kAudioHardwareBadDeviceError) -> NSError {
        NSError(domain: "AudioCapture", code: Int(status), userInfo: [NSLocalizedDescriptionKey: message])
    }

    private var isCancelled: () -> Bool = { false }

    func start(isCancelled: @escaping () -> Bool = { false }, onError: ((Error) -> Void)? = nil, onBuffer: @escaping (Data) -> Void) throws {
        try control.sync {
            stopLocked()
            self.isCancelled = isCancelled
            self.onBuffer = onBuffer
            self.onError = onError
            do { try openInput() } catch {
                stopLocked()
                throw error
            }
            #if AUDIO_CAPTURE_TESTING
            if testDriver != nil { return } // Tests advance the same watchdog with a virtual clock.
            #endif
            let timer = DispatchSource.makeTimerSource(queue: control)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.checkInput() }
            self.timer = timer
            timer.resume()
        }
    }

    private func openInput() throws {
        guard !isCancelled() else { throw CancellationError() }
        closeInput()
        lastAttempt = now()
        let id = try currentInput()
        device = id
        #if AUDIO_CAPTURE_TESTING
        if let testDriver {
            testDriver.opens += 1
            if testDriver.openFails { throw Self.unavailable("Injected open failure") }
            testDriver.running = true
            activityLock.lock(); lastBuffer = .distantPast; activityLock.unlock()
            return
        }
        #endif
        let engine = AVAudioEngine()
        self.engine = engine
        do {
            Log.log("[Audio] 正在打开输入节点 device=\(id)")
            let input = engine.inputNode
            guard !isCancelled() else { throw CancellationError() }
            guard let unit = input.audioUnit else { throw Self.unavailable("无法创建麦克风采集单元") }
            // No playback is needed. Disable output before selecting an input-only device.
            var disabled: UInt32 = 0
            var status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                kAudioUnitScope_Output, 0, &disabled, UInt32(MemoryLayout.size(ofValue: disabled)))
            guard status == noErr else { throw Self.unavailable("无法配置麦克风采集", status: status) }
            var selected = id
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global, 0, &selected, UInt32(MemoryLayout.size(ofValue: selected)))
            guard status == noErr else { throw Self.unavailable("无法连接当前麦克风，请检查设备连接", status: status) }
            let hardware = input.inputFormat(forBus: 0)
            let previous = input.outputFormat(forBus: 0)
            // Binding a device does not refresh the input node's cached client format.
            // A stale rate can let start() succeed without delivering a single buffer.
            // installTap explicitly configures the output bus to the current hardware.
            let format = hardware
            captureFormat = format
            guard Self.validInputFormat(rate: format.sampleRate, channels: format.channelCount),
                  let converter = AVAudioConverter(from: format, to: targetFormat), let callback = onBuffer else {
                throw Self.unavailable("当前麦克风没有可用的输入通道，请检查设备连接")
            }
            Log.log("[Audio] 绑定输入设备 id=\(id), hardware=\(hardware.sampleRate)/\(hardware.channelCount), previous=\(previous.sampleRate)/\(previous.channelCount), tap=\(format.sampleRate)/\(format.channelCount)")
            // The converter/callback belong to this tap, never a replacement engine.
            input.installTap(onBus: 0, bufferSize: 3200, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                self.deliver(buffer, using: converter, callback: callback)
            }
            tapInstalled = true
            activityLock.lock(); lastBuffer = .distantPast; activityLock.unlock()
            guard !isCancelled() else { throw CancellationError() }
            try engine.start()
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self, weak engine] _ in
                // Never destroy/restart an engine on its configuration notification thread.
                self?.control.async { [weak self, weak engine] in
                    guard let self, let engine, self.engine === engine, self.onBuffer != nil else { return }
                    // Notifications also arrive after our own start. Rebuild only if
                    // hardware format changed, the engine stopped, or PCM stalled.
                    Log.log("[Audio] 收到音频配置变化通知 device=\(self.device)")
                    self.checkInput()
                }
            }
            Log.log("[Audio] 引擎已启动，开始采集 device=\(id)")
        } catch {
            closeInput()
            Log.log("[Audio] 启动失败 device=\(id): \(error)")
            throw error
        }
    }

    private func checkInput() {
        guard onBuffer != nil, !isCancelled() else { return }
        let current = (try? currentInput()) ?? 0
        activityLock.lock(); let receivedAt = lastBuffer; activityLock.unlock()
        let quietFor = now().timeIntervalSince(max(receivedAt, lastAttempt))
        let changed = current != device
        if changed { recoveryAttempts = 0; device = current }
        let hardware = engine?.inputNode.inputFormat(forBus: 0)
        let formatChanged = hardware?.sampleRate != captureFormat?.sampleRate
            || hardware?.channelCount != captureFormat?.channelCount
        var running = engine?.isRunning == true
        #if AUDIO_CAPTURE_TESTING
        if let testDriver { running = testDriver.running }
        #endif
        if !changed, !formatChanged, running, quietFor < 1 {
            if receivedAt > lastAttempt { recoveryAttempts = 0 }
            return
        }
        guard changed || now().timeIntervalSince(lastAttempt) >= 1 else { return }
        guard recoveryAttempts < 3 else {
            let callback = onError
            let error = Self.unavailable("麦克风连接已中断，自动恢复未成功。请检查系统声音输入设备后重新录音")
            stopLocked()
            DispatchQueue.main.async { callback?(error) }
            return
        }
        recoveryAttempts += 1
        Log.log("[Audio] 恢复采集 attempt=\(recoveryAttempts), default=\(current), changed=\(changed), formatChanged=\(formatChanged), quiet=\(quietFor)")
        do { try openInput() } catch { Log.log("[Audio] 恢复失败: \(error)") }
    }

    /// Read back the actual HAL binding for integration diagnostics, not just the requested ID.
    var activeInputDevice: AudioDeviceID {
        control.sync {
            guard let unit = engine?.inputNode.audioUnit else { return 0 }
            var id: AudioDeviceID = 0
            var size = UInt32(MemoryLayout.size(ofValue: id))
            guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global, 0, &id, &size) == noErr else { return 0 }
            return id
        }
    }

    func stop() { control.sync { stopLocked() } }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        closeInput()
        onBuffer = nil
        onError = nil
        recoveryAttempts = 0
    }

    private func closeInput() {
        // Stop synchronously before removing the tap, avoiding an IO-thread callback
        // into a removed tap. Do not mutate converter state while the tap is active.
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        captureFormat = nil
        #if AUDIO_CAPTURE_TESTING
        testDriver?.running = false
        #endif
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        engine = nil
    }

    deinit { timer?.cancel(); closeInput() }

    private func deliver(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, callback: (Data) -> Void) {
        // A tap callback alone is not evidence that ASR is receiving audio.
        if convert(buffer, using: converter, callback: callback) {
            activityLock.lock()
            lastBuffer = now()
            activityLock.unlock()
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, callback: (Data) -> Void) -> Bool {
        #if AUDIO_CAPTURE_TESTING
        if let testDriver {
            testDriver.conversions += 1
            if testDriver.conversionFails { return false }
        }
        #endif
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate))
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return false }
        var error: NSError?
        var provided = false
        converter.convert(to: output, error: &error) { _, status in
            if !provided { provided = true; status.pointee = .haveData; return buffer }
            status.pointee = .noDataNow
            return nil
        }
        guard error == nil, let samples = output.int16ChannelData, output.frameLength > 0 else { return false }
        callback(Data(bytes: samples[0], count: Int(output.frameLength) * 2))
        return true
    }
}

#if AUDIO_CAPTURE_TESTING
/// No hardware or microphone permission is involved in failure-path tests.
final class AudioCaptureTestDriver {
    var now: TimeInterval = 100
    var device: AudioDeviceID = 1
    var running = false
    var openFails = false
    var conversionFails = false
    var opens = 0
    var conversions = 0
}
#endif
