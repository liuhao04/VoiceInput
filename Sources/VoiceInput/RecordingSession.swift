import Foundation

protocol RecordingInput: AnyObject {
    func start(isCancelled: @escaping () -> Bool, onError: ((Error) -> Void)?,
               onBuffer: @escaping (Data) -> Void) throws
    func stop()
}

protocol RecordingRecognizer: AnyObject {
    func start(onText: @escaping @Sendable (String, Bool) -> Void,
               onError: @escaping @Sendable (Error) -> Void, onReady: @escaping @Sendable () -> Void)
    func sendPCM(_ data: Data)
    func sendLastPacket()
    func close()
}

extension AudioCapture: RecordingInput {}
extension VolcanoASR: RecordingRecognizer {}

/// Main-thread lifecycle. Serialize hardware ownership across recordings, even
/// when a previous CoreAudio call is still unwinding after cancellation.
final class RecordingSession {
    private static let hardware = DispatchQueue(label: "com.voiceinput.recording-hardware")
    private let input: RecordingInput
    private let recognizer: RecordingRecognizer
    private let lock = NSLock()
    private var inputStopped = false // protected by lock, including the tap's PCM handoff
    private var hardwareClaimed = false // protected by lock
    private var sentPCM = false // protected by lock
    private var closed = false
    private var startupDeadline: DispatchWorkItem?

    init(input: RecordingInput = AudioCapture(), recognizer: RecordingRecognizer = VolcanoASR()) {
        self.input = input
        self.recognizer = recognizer
    }

    private var isInputStopped: Bool { lock.withLock { inputStopped } }

    static func recognitionMessage(_ error: Error) -> String {
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch failure.code {
        case NSURLErrorTimedOut: return "语音识别连接超时，请检查网络或代理"
        case NSURLErrorNotConnectedToInternet: return "网络未连接，请联网后重试"
        case NSURLErrorNetworkConnectionLost: return "语音识别连接中断，请检查网络后重试"
        case NSURLErrorBadServerResponse: return "识别请求被拒绝，请检查语音识别配置和代理"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "无法解析识别服务器地址，请检查网络或代理"
        case NSURLErrorCannotConnectToHost: return "无法连接识别服务器，请检查网络或代理"
        default: return "语音识别连接失败（\(failure.code)）：\(error.localizedDescription)"
        }
    }

    func start(timeout: TimeInterval = 5, onText: @escaping (String, Bool) -> Void,
               onError: @escaping (String) -> Void) {
        recognizer.start(onText: { [weak self] text, final in
            DispatchQueue.main.async { [weak self] in
                guard self?.closed == false else { return }
                onText(text, final)
            }
        }, onError: { [weak self] error in
            DispatchQueue.main.async { [weak self] in
                guard self?.closed == false else { return }
                onError(Self.recognitionMessage(error))
            }
        }, onReady: {})

        let deadline = DispatchWorkItem { [weak self] in
            guard let self, !self.isInputStopped else { return }
            self.stopInput()
            onError("麦克风启动超时")
        }
        startupDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: deadline)
        Self.hardware.async { [weak self] in
            guard let self else { return }
            let shouldOpen = self.lock.withLock {
                guard !self.inputStopped else { return false }
                self.hardwareClaimed = true
                return true
            }
            guard shouldOpen else { return }
            do {
                try self.input.start(isCancelled: { [weak self] in self?.isInputStopped != false },
                                     onError: { [weak self] error in
                    DispatchQueue.main.async { [weak self] in
                        guard self?.isInputStopped == false else { return }
                        onError(error.localizedDescription)
                    }
                }) { [weak self] pcm in
                    guard let self else { return }
                    self.lock.withLock {
                        guard !self.inputStopped else { return }
                        self.recognizer.sendPCM(pcm)
                        self.sentPCM = true
                    }
                }
                DispatchQueue.main.async { self.startupDeadline?.cancel() }
            } catch {
                DispatchQueue.main.async {
                    guard !self.isInputStopped else { return }
                    self.stopInput()
                    onError("麦克风启动失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func stopInput() {
        startupDeadline?.cancel()
        startupDeadline = nil
        let needsStop = lock.withLock {
            guard !inputStopped else { return false }
            inputStopped = true
            return hardwareClaimed
        }
        if needsStop { Self.hardware.async { [input] in input.stop() } }
    }

    /// Keep recognition callbacks alive until the final transcript arrives.
    func finishInput() -> Bool {
        stopInput()
        guard lock.withLock({ sentPCM }) else { return false }
        recognizer.sendLastPacket()
        return true
    }

    func close() {
        guard !closed else { return }
        closed = true
        stopInput()
        recognizer.close()
    }
}
