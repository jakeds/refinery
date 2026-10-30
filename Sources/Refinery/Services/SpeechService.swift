import AppKit
import AVFoundation
import Speech
import CoreMedia
import os

enum SpeechFailure: LocalizedError {
    case microphoneDenied, unsupportedDevice, unsupportedLanguage, noAudio, setup(String)
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: return "Microphone access is unavailable to this Refinery build. Check System Settings → Privacy & Security → Microphone, then quit and reopen Refinery."
        case .unsupportedDevice: return "Apple’s on-device SpeechTranscriber is unavailable on this Mac."
        case .unsupportedLanguage: return "This language is not supported by Apple’s on-device transcriber."
        case .noAudio: return "No audio was captured. Check your microphone and try again."
        case .setup(let detail): return detail
        }
    }
}

private final class MicrophonePermissionReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func finish(_ allowed: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: allowed)
    }
}

@MainActor final class SpeechService {
    private let logger = Logger(subsystem: "app.refinery.macos", category: "speech")
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analysisTask: Task<CMTime?, Error>?
    private var resultsTask: Task<Void, Error>?
    private var finalSegments: [Double: String] = [:]
    private var provisional = ""
    private var provisionalStart: Double?
    private var onText: ((String) -> Void)?
    private var onLevel: ((Double) -> Void)?
    private var parakeetCollector: AudioSampleCollector?
    private var parakeetLocaleIdentifier: String?

    static func microphoneAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                let reply = MicrophonePermissionReply(continuation)
                AVCaptureDevice.requestAccess(for: .audio) { allowed in reply.finish(allowed) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { reply.finish(false) }
            }
        @unknown default: return false
        }
    }

    static func assetStatus(localeIdentifier: String) async -> String {
        guard SpeechTranscriber.isAvailable else { return "Unavailable on this Mac" }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeIdentifier)) else { return "Language unsupported" }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [transcriber])
        switch status {
        case .installed: return "Ready on device"
        case .downloading: return "Downloading language assets"
        case .supported: return "Download required"
        case .unsupported: return "Unavailable on this Mac"
        @unknown default: return "Unknown status"
        }
    }

    static func prepareAssets(localeIdentifier: String) async throws {
        guard SpeechTranscriber.isAvailable else { throw SpeechFailure.unsupportedDevice }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeIdentifier)) else { throw SpeechFailure.unsupportedLanguage }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        _ = try await AssetInventory.reserve(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    func start(localeIdentifier: String, microphoneID: String, useParakeet: Bool,
               onCaptureStarted: @escaping () -> Void, onText: @escaping (String) -> Void,
               onLevel: @escaping (Double) -> Void) async throws {
        logger.info("requesting microphone")
        guard await Self.requestMicrophone() else { throw SpeechFailure.microphoneDenied }
        logger.info("microphone allowed")
        guard SpeechTranscriber.isAvailable else { throw SpeechFailure.unsupportedDevice }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeIdentifier)) else { throw SpeechFailure.unsupportedLanguage }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        logger.info("preparing speech assets")
        _ = try await AssetInventory.reserve(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        logger.info("speech assets ready")
        self.onText = onText
        self.onLevel = onLevel
        parakeetLocaleIdentifier = localeIdentifier
        finalSegments.removeAll()
        provisional = ""
        provisionalStart = nil
        let audioEngine = AVAudioEngine()
        try AudioDevices.select(microphoneID, for: audioEngine)
        let inputNode = audioEngine.inputNode
        let sourceFormat = inputNode.outputFormat(forBus: 0)
        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: sourceFormat),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw SpeechFailure.setup("No compatible microphone audio format is available.")
        }
        let collector = useParakeet && ParakeetService.shared.isReady
            ? AudioSampleCollector(sampleRate: targetFormat.sampleRate) : nil
        parakeetCollector = collector
        let speechAnalyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        inputContinuation = continuation
        analyzer = speechAnalyzer
        engine = audioEngine

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: sourceFormat) { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * targetFormat.sampleRate / sourceFormat.sampleRate + 64)
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(capacity, 1024)) else { return }
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
                if supplied { inputStatus.pointee = .noDataNow; return nil }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard conversionError == nil, status != .error, converted.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
            collector?.append(converted)
            let level = AudioLevelEnvelope.normalizedLevel(from: buffer)
            Task { @MainActor [weak self] in self?.onLevel?(level) }
        }
        do {
            try Task.checkCancellation()
            try audioEngine.start()
            logger.info("microphone capture started")
            onCaptureStarted()
            // The stream buffers the first words while the speech analyzer prepares.
            try await speechAnalyzer.prepareToAnalyze(in: targetFormat)
            try Task.checkCancellation()
            logger.info("speech analyzer ready")
            resultsTask = Task { [weak self] in
                for try await result in transcriber.results {
                    guard let self else { return }
                    self.receive(result)
                }
            }
            analysisTask = Task { try await speechAnalyzer.analyzeSequence(stream) }
        }
        catch {
            if engine === audioEngine {
                inputNode.removeTap(onBus: 0)
                audioEngine.stop()
                engine = nil
                inputContinuation = nil
                analyzer = nil
                parakeetCollector = nil
            }
            continuation.finish()
            await speechAnalyzer.cancelAndFinishNow()
            throw error
        }
    }

    @discardableResult func stopCapture() -> Bool {
        guard let engine, engine.isRunning else { return false }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        inputContinuation?.finish()
        inputContinuation = nil
        logger.info("microphone capture stopped")
        return true
    }

    func stop() async throws -> String {
        stopCapture()
        if let collector = parakeetCollector {
            parakeetCollector = nil
            let samples = collector.finish()
            if !samples.isEmpty {
                do {
                    let result = try await ParakeetService.shared.transcribe(
                        samples, sampleRate: collector.sampleRate,
                        localeIdentifier: parakeetLocaleIdentifier)
                    if !result.isEmpty {
                        cancel()
                        return result
                    }
                } catch {
                    logger.warning("Parakeet failed; using Apple transcript: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        do {
            let lastTime = try await analysisTask?.value
            guard let lastTime else { cancel(); throw SpeechFailure.noAudio }
            try await analyzer?.finalizeAndFinish(through: lastTime)
            try await resultsTask?.value
            let text = assembledText().trimmingCharacters(in: .whitespacesAndNewlines)
            analyzer = nil
            return text
        } catch {
            cancel()
            throw error
        }
    }

    func cancel() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        inputContinuation?.finish()
        inputContinuation = nil
        parakeetCollector = nil
        analysisTask?.cancel()
        resultsTask?.cancel()
        let oldAnalyzer = analyzer
        analyzer = nil
        analysisTask = nil
        resultsTask = nil
        onText = nil
        onLevel = nil
        Task { await oldAnalyzer?.cancelAndFinishNow() }
    }

    private func receive(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let start = CMTimeGetSeconds(result.range.start)
        if result.isFinal {
            finalSegments[start] = text
            if provisionalStart == nil || abs((provisionalStart ?? start) - start) < 0.01 {
                provisional = ""
                provisionalStart = nil
            }
        } else {
            provisional = text
            provisionalStart = start
        }
        onText?(assembledText())
    }

    private func assembledText() -> String {
        (finalSegments.map { ($0.key, $0.value) } + (provisional.isEmpty ? [] : [(provisionalStart ?? .infinity, provisional)]))
            .sorted { $0.0 < $1.0 }.map(\.1)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
