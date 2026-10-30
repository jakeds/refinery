import AVFoundation

@MainActor final class MicrophoneMeter: ObservableObject {
    @Published var level = 0.0
    @Published var message = ""
    @Published var running = false
    private var engine: AVAudioEngine?

    func start(microphoneID: String) async {
        stop()
        message = "Waiting for microphone permission…"
        guard await SpeechService.requestMicrophone() else {
            message = SpeechFailure.microphoneDenied.localizedDescription
            return
        }
        let engine = AVAudioEngine()
        do {
            try AudioDevices.select(microphoneID, for: engine)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                let level = AudioLevelEnvelope.normalizedLevel(from: buffer)
                Task { @MainActor [weak self] in self?.level = level }
            }
            try engine.start()
            self.engine = engine
            running = true
            message = "Speak to check the input level."
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            message = error.localizedDescription
        }
    }

    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        running = false
        level = 0
    }
}
