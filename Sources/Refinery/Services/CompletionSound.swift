import AppKit
import os

@MainActor enum CompletionSound {
    private static let ding: NSSound? = {
        let sound = NSSound(named: NSSound.Name("Glass"))
            ?? NSSound(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff"), byReference: true)
        sound?.volume = 0.65
        return sound
    }()

    static func play() {
        guard let ding else {
            Logger(subsystem: "app.refinery.macos", category: "audio").error("Completion sound could not be loaded")
            return
        }
        ding.stop()
        if !ding.play() {
            Logger(subsystem: "app.refinery.macos", category: "audio").error("Completion sound could not play")
        } else {
            Logger(subsystem: "app.refinery.macos", category: "audio").info("Completion sound started")
        }
    }
}
