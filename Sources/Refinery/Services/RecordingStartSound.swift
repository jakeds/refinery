import AppKit
import os

@MainActor enum RecordingStartSound {
    private static let cue: NSSound? = {
        let sound = NSSound(named: NSSound.Name("Purr"))
            ?? NSSound(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/Purr.aiff"), byReference: true)
        sound?.volume = 0.55
        return sound
    }()

    static func prepare() { _ = cue }

    @discardableResult static func play() -> TimeInterval {
        play(label: "start")
    }

    static func playForStop() {
        _ = play(label: "stop")
    }

    private static func play(label: String) -> TimeInterval {
        guard let cue else {
            Logger(subsystem: "app.refinery.macos", category: "audio").error("Recording \(label) cue could not be loaded")
            return 0
        }
        cue.stop()
        if !cue.play() {
            Logger(subsystem: "app.refinery.macos", category: "audio").error("Recording \(label) cue could not play")
            return 0
        }
        Logger(subsystem: "app.refinery.macos", category: "audio").info("Recording \(label) cue started")
        return cue.duration
    }
}
