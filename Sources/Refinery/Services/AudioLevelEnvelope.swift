import AVFoundation

enum AudioLevelEnvelope {
    static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let channels = max(1, Int(buffer.format.channelCount))
        let isInterleaved = buffer.format.isInterleaved
        let bufferCount = isInterleaved ? 1 : min(channels, 2)
        let samplesPerBuffer = frames * (isInterleaved ? channels : 1)
        let step = max(1, samplesPerBuffer / 256)
        var squared = 0.0
        var sampled = 0

        if let data = buffer.floatChannelData {
            for channel in 0..<bufferCount {
                for index in stride(from: 0, to: samplesPerBuffer, by: step) {
                    let sample = Double(data[channel][index])
                    squared += sample * sample
                    sampled += 1
                }
            }
        } else if let data = buffer.int16ChannelData {
            for channel in 0..<bufferCount {
                for index in stride(from: 0, to: samplesPerBuffer, by: step) {
                    let sample = Double(data[channel][index]) / 32768
                    squared += sample * sample
                    sampled += 1
                }
            }
        } else if let data = buffer.int32ChannelData {
            for channel in 0..<bufferCount {
                for index in stride(from: 0, to: samplesPerBuffer, by: step) {
                    let sample = Double(data[channel][index]) / 2_147_483_648
                    squared += sample * sample
                    sampled += 1
                }
            }
        }

        guard sampled > 0 else { return 0 }
        let rms = sqrt(squared / Double(sampled))
        let decibels = 20 * log10(max(rms, 0.000_001))
        return min(1, max(0, (decibels + 46) / 28))
    }
}
