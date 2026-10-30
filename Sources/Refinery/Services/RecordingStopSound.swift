@MainActor enum RecordingStopSound {
    static func prepare() { RecordingStartSound.prepare() }

    static func play() {
        RecordingStartSound.playForStop()
    }
}
