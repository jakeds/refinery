import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision

enum ScreenContextService {
    struct Snapshot {
        let recognizedText: String
        let windowDescriptions: [String]

        func references(destination: String) -> [String] {
            var entries: [String] = []
            if !destination.isEmpty { entries.append("Writing destination (macOS Accessibility):\n\(destination)") }
            if !windowDescriptions.isEmpty {
                entries.append("Windows on the captured display (some may be covered):\n" + windowDescriptions.joined(separator: "\n"))
            }
            if !recognizedText.isEmpty {
                entries.append("Text recognized from the visible display (may mix app controls and content from different windows):\n\(recognizedText)")
            }
            return entries
        }
    }

    @MainActor
    static func displayUnderPointer() -> CGDirectDisplayID? {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The image exists only in memory. The writing request receives text and window names.
    static func captureContext(on displayID: CGDirectDisplayID?) async throws -> Snapshot {
        let available = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = available.displays.first(where: { $0.displayID == displayID }) ?? available.displays.first else {
            return Snapshot(recognizedText: "", windowDescriptions: [])
        }
        let windows = available.windows
            .filter { window in
                window.isOnScreen && window.windowLayer == 0 && window.frame.intersects(display.frame) &&
                window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier &&
                window.frame.width >= 100 && window.frame.height >= 80
            }
            .sorted { first, second in
                let a = first.frame.intersection(display.frame)
                let b = second.frame.intersection(display.frame)
                return a.width * a.height > b.width * b.height
            }
        var windowDescriptions: [String] = []
        var seen = Set<String>()
        for window in windows {
            guard let app = window.owningApplication?.applicationName else { continue }
            let title = window.title?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
            let description = title.isEmpty ? String(app.prefix(80)) : "\(app.prefix(80)) — \(title.prefix(120))"
            if seen.insert(description).inserted { windowDescriptions.append(description) }
            if windowDescriptions.count == 5 { break }
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        let scale = min(1, min(2560.0 / Double(display.width), 1600.0 / Double(display.height)))
        configuration.width = max(1, Int(Double(display.width) * scale))
        configuration.height = max(1, Int(Double(display.height) * scale))
        configuration.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? [])
            .sorted { first, second in
                let yDifference = abs(first.boundingBox.midY - second.boundingBox.midY)
                return yDifference > 0.015
                    ? first.boundingBox.midY > second.boundingBox.midY
                    : first.boundingBox.minX < second.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 1 }
        var retained: [String] = []
        var size = 0
        for line in lines {
            guard size + line.count <= 4_000 else { break }
            retained.append(line)
            size += line.count
        }
        return Snapshot(recognizedText: retained.joined(separator: "\n"), windowDescriptions: windowDescriptions)
    }
}
