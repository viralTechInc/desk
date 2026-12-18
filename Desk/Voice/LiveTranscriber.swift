import AVFoundation
import Speech

/// What a transcriber reports as audio comes in.
enum TranscriptionEvent: Sendable {
    /// The words heard so far that may still change (replaces the previous partial text).
    case partial(String)
    /// Words that won't change any more, timed in seconds from the first buffer.
    case final(String, start: Double, end: Double)
}

enum VoiceError: LocalizedError {
    case unavailable
    case languageUnsupported(String)
    case microphoneDenied
    case noAudioFormat

    var errorDescription: String? {
        switch self {
        case .unavailable: "On-device transcription needs macOS 26 or later."
        case .languageUnsupported(let id): "This Mac can't transcribe \(id) on-device. Pick another language."
        case .microphoneDenied: "Desk isn't allowed to use the microphone. Turn it on in System Settings → Privacy & Security → Microphone."
        case .noAudioFormat: "The speech model didn't accept any audio format."
        }
    }
}

/// On-device speech-to-text for one audio stream (Apple's SpeechAnalyzer: private, no
/// network, no time limit). Feed it buffers from any thread with `append`; events arrive on
/// the callback from a background task.
@available(macOS 26, *)
final class LiveTranscriber: @unchecked Sendable {
    let locale: Locale
    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?

    private init(locale: Locale) { self.locale = locale }

    /// The closest locale the on-device model supports, downloading its model if needed.
    static func make(locale requested: Locale) async throws -> LiveTranscriber {
        guard SpeechTranscriber.isAvailable else { throw VoiceError.unavailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw VoiceError.languageUnsupported(requested.identifier)
        }
        return LiveTranscriber(locale: locale)
    }

    func start(onEvent: @escaping @Sendable (TranscriptionEvent) -> Void) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])
        let modules: [any SpeechModule] = [transcriber]
        try await Self.installModel(for: modules)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw VoiceError.noAudioFormat
        }
        let analyzer = SpeechAnalyzer(modules: modules)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        lock.withLock {
            self.format = format
            self.analyzer = analyzer
            self.continuation = continuation
        }
        resultsTask = Task.detached {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        onEvent(.final(text, start: result.range.start.seconds, end: result.range.end.seconds))
                        onEvent(.partial(""))
                    } else {
                        onEvent(.partial(text))
                    }
                }
            } catch {
                // The stream ends with an error when the analysis is cancelled; nothing to report.
            }
        }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
    }

    /// Downloads the speech model for these modules' language the first time it's used.
    private static func installModel(for modules: [any SpeechModule]) async throws {
        if await AssetInventory.status(forModules: modules) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    /// Transcribes a recorded file (a kept meeting's audio) from start to end: the final
    /// stretches of speech, timed in seconds from the start of the file.
    static func transcribe(file url: URL, locale requested: Locale) async throws -> [(text: String, start: Double, end: Double)] {
        guard SpeechTranscriber.isAvailable else { throw VoiceError.unavailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw VoiceError.languageUnsupported(requested.identifier)
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        let modules: [any SpeechModule] = [transcriber]
        try await installModel(for: modules)
        let audio = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: modules)
        let collect = Task.detached { () throws -> [(text: String, start: Double, end: Double)] in
            var out: [(text: String, start: Double, end: Double)] = []
            for try await result in transcriber.results where result.isFinal {
                out.append((String(result.text.characters), result.range.start.seconds, result.range.end.seconds))
            }
            return out
        }
        do {
            try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
        } catch {
            collect.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await collect.value
    }

    /// Hands one buffer of audio to the model, converting it to the model's format. Called
    /// from audio threads.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let continuation, let converted = convert(buffer) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }

    /// Stops listening and waits until the last words are final.
    func finish() async {
        let (analyzer, continuation) = lock.withLock { (self.analyzer, self.continuation) }
        lock.withLock { self.continuation = nil }
        continuation?.finish()
        if let analyzer {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        }
        await resultsTask?.value
    }

    /// Drops everything without waiting for final results.
    func cancel() async {
        let (analyzer, continuation) = lock.withLock { (self.analyzer, self.continuation) }
        lock.withLock { self.continuation = nil }
        continuation?.finish()
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
    }

    // Caller holds `lock`.
    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let format, buffer.frameLength > 0 else { return nil }
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let feed = OneShotInput(buffer)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if let next = feed.take() {
                inputStatus.pointee = .haveData
                return next
            }
            inputStatus.pointee = .noDataNow
            return nil
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }
}

/// Gives the converter its one input buffer, then says there's no more for now.
final class OneShotInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
