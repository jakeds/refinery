import FluidAudio
import Foundation
import os

@MainActor final class ParakeetService: ObservableObject {
    static let shared = ParakeetService()

    @Published private(set) var status = "Not ready"
    @Published private(set) var isReady = false

    private let logger = Logger(subsystem: "app.refinery.macos", category: "parakeet")
    private var manager: AsrManager?
    private var loadingTask: Task<Void, Never>?

    private init() {}

    func prepare() {
        guard !isReady, loadingTask == nil else { return }
        status = "Preparing Parakeet V3…"
        loadingTask = Task {
            do {
                let models = try await AsrModels.downloadAndLoad(version: .v3) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        switch progress.phase {
                        case .listing: self?.status = "Checking Parakeet V3…"
                        case .downloading:
                            self?.status = "Downloading Parakeet V3 · \(Int(progress.fractionCompleted * 100))%"
                        case .compiling: self?.status = "Preparing Parakeet V3…"
                        }
                    }
                }
                let asr = AsrManager(config: .default)
                try await asr.loadModels(models)
                manager = asr
                isReady = true
                status = "Ready"
                logger.info("Parakeet V3 ready")
            } catch {
                status = "Unavailable: \(error.localizedDescription)"
                logger.error("Parakeet V3 setup failed: \(error.localizedDescription, privacy: .public)")
            }
            loadingTask = nil
        }
    }

    func transcribe(_ samples: [Float], sampleRate: Double, localeIdentifier: String? = nil) async throws -> String {
        guard let manager else { throw SpeechFailure.setup("Parakeet V3 is not ready.") }
        let converted = try AudioConverter().resample(samples, from: sampleRate)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let language = localeIdentifier.flatMap(Self.languageHint)
        let result = try await manager.transcribe(converted, decoderState: &decoder, language: language)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func transcribeFile(_ url: URL, localeIdentifier: String? = nil) async throws -> String {
        guard let manager else { throw SpeechFailure.setup("Parakeet V3 is not ready.") }
        let samples = try AudioConverter().resampleAudioFile(url)
        var decoder = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let language = localeIdentifier.flatMap(Self.languageHint)
        let result = try await manager.transcribe(samples, decoderState: &decoder, language: language)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func languageHint(_ localeIdentifier: String) -> Language? {
        guard let code = localeIdentifier.split(whereSeparator: { $0 == "_" || $0 == "-" }).first else { return nil }
        return Language(rawValue: code.lowercased())
    }
}
