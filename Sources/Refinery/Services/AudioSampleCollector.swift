import AVFoundation
import Foundation

final class AudioSampleCollector: @unchecked Sendable {
    let sampleRate: Double
    private let lock = NSLock()
    private var samples: [Float] = []

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let chunk = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        lock.lock()
        samples.append(contentsOf: chunk)
        lock.unlock()
    }

    func finish() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}
