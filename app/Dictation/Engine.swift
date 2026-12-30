import AVFoundation
import CoreAudio
import Speech

enum DictationError: Error { case unsupportedLocale, modelNotInstalled, onDeviceUnavailable, noMicrophone }

/// Audio goes in from any thread; `finish` returns the final text.
protocol DictationEngine: AnyObject, Sendable {
    var format: AVAudioFormat { get }
    func start(onPartial: @escaping @Sendable (String) -> Void) async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    func finish() async throws -> String
    func cancel() async
}

/// macOS 26+. One instance per utterance: a finished analyzer cannot be reused.
/// `feed` works before `start` returns: the stream keeps the audio until the model is ready.
@available(macOS 26, *)
final class AnalyzerEngine: DictationEngine, @unchecked Sendable {
    let format: AVAudioFormat
    private let transcriber: DictationTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let vocabulary: [String]
    private var reader: Task<String, Error>?

    static func transcriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
    }

    /// Only from an explicit button in Settings: this is the one step that uses the network.
    static func installModel(_ locale: Locale, progress: @Sendable (Progress) -> Void) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) {
            progress(request.progress)
            try await request.downloadAndInstall()
        }
    }

    static func isInstalled(_ locale: Locale) async -> Bool {
        let id = locale.identifier(.bcp47)
        return await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }

    init(locale: Locale, vocabulary: [String]) async throws {
        guard await Self.isInstalled(locale) else { throw DictationError.modelNotInstalled }
        let t = Self.transcriber(locale)
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw DictationError.unsupportedLocale }
        transcriber = t; format = f; self.vocabulary = vocabulary
        (input, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        // .lingering: the model is released some time after the last use, not kept forever
        analyzer = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .lingering))
    }

    func start(onPartial: @escaping @Sendable (String) -> Void) async throws {
        let context = AnalysisContext()
        context.contextualStrings = [.general: vocabulary]
        try await analyzer.setContext(context)
        reader = Task { [transcriber] in
            var final = ""
            for try await r in transcriber.results {
                let text = String(r.text.characters)
                if r.isFinal { final += text; onPartial(final) } else { onPartial(final + text) }
            }
            return final
        }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: input)
    }

    func feed(_ buffer: AVAudioPCMBuffer) { continuation.yield(AnalyzerInput(buffer: buffer)) }

    func finish() async throws -> String {
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await reader?.value ?? ""
    }

    func cancel() async {
        continuation.finish()
        await analyzer.cancelAndFinishNow()
        reader?.cancel()
    }
}

/// macOS 14-25. On-device only: without a local model it refuses instead of using Apple's servers.
final class RecognizerEngine: DictationEngine, @unchecked Sendable {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var last = "", result: Result<String, Error>?, waiter: CheckedContinuation<String, Error>?

    init(locale: Locale, vocabulary: [String]) throws {
        guard let r = SFSpeechRecognizer(locale: locale) else { throw DictationError.unsupportedLocale }
        guard r.supportsOnDeviceRecognition else { throw DictationError.onDeviceUnavailable }
        recognizer = r
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = vocabulary
    }

    func start(onPartial: @escaping @Sendable (String) -> Void) async throws {
        task = recognizer.recognitionTask(with: request) { [weak self] r, error in
            guard let self else { return }
            if let r {
                let text = r.bestTranscription.formattedString
                self.lock.withLock { self.last = text }
                onPartial(text)
                if r.isFinal { self.resolve(.success(text)) }
            }
            if let error { self.resolve(self.lock.withLock { self.last.isEmpty ? .failure(error) : .success(self.last) }) }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    func finish() async throws -> String {
        request.endAudio()
        return try await withCheckedThrowingContinuation { c in
            let ready: Result<String, Error>? = lock.withLock { if result == nil { waiter = c }; return result }
            if let ready { c.resume(with: ready) }
        }
    }

    func cancel() async { task?.cancel() }

    private func resolve(_ value: Result<String, Error>) {
        let w: CheckedContinuation<String, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = value; defer { waiter = nil }; return waiter
        }
        w?.resume(with: value)
    }
}

/// Microphone → buffers in the engine's format. Prefers the built-in microphone when the default
/// input is Bluetooth: opening a headset's mic drops its audio to call quality and starts slowly.
final class MicCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var target: AVAudioFormat?
    private var sink: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?

    func start(to format: AVAudioFormat, sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        target = format; self.sink = sink
        try open()
        // another device was plugged in or its format changed: the engine stopped by itself
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.engine.inputNode.removeTap(onBus: 0)
            try? self?.open()
        }
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver); observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        sink = nil
    }

    private func open() throws {
        guard let target, let sink else { return }
        let node = engine.inputNode
        if var id = Self.builtInInsteadOfBluetooth(), let unit = node.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0, let convert = Self.converter(from: source, to: target) else { throw DictationError.noMicrophone }
        let level = onLevel
        var last = 0.0
        node.installTap(onBus: 0, bufferSize: 1024, format: source) { buffer, _ in
            if let out = convert(buffer) { sink(out) }
            let now = ProcessInfo.processInfo.systemUptime   // ten times a second is enough for the meter
            if let level, now - last >= 0.1 { last = now; level(Self.loudness(buffer)) }
        }
        engine.prepare()
        try engine.start()
    }

    /// 0…1 on a decibel scale: −50 dB (quiet room) to −10 dB (close, loud voice).
    static func loudness(_ b: AVAudioPCMBuffer) -> Float {
        guard let ch = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += ch[i] * ch[i] }
        let db = 10 * log10(max(sum / Float(b.frameLength), 1e-9))
        return min(max((db + 50) / 40, 0), 1)
    }

    /// Streaming conversion: one converter for the whole session keeps the resampler's state.
    static func converter(from source: AVAudioFormat, to target: AVAudioFormat) -> ((AVAudioPCMBuffer) -> AVAudioPCMBuffer?)? {
        guard let c = AVAudioConverter(from: source, to: target) else { return nil }
        c.primeMethod = .none
        let ratio = target.sampleRate / source.sampleRate
        return { buffer in
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32) else { return nil }
            var used = false, error: NSError?
            let status = c.convert(to: out, error: &error) { _, s in
                if used { s.pointee = .noDataNow; return nil }
                used = true; s.pointee = .haveData; return buffer
            }
            return status == .error || out.frameLength == 0 ? nil : out
        }
    }

    static func builtInInsteadOfBluetooth() -> AudioDeviceID? {
        guard let current = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice),
              let kind = read(current, kAudioDevicePropertyTransportType),
              kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            return read(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
                && AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &n) == noErr && n > 0
        }
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size: UInt32 = 4
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
