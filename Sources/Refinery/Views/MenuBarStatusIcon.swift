import AppKit

// Every state uses the same 24-point canvas so the menu bar icon never shifts.
enum MenuBarStatusIcon {
    static func image(phase: AppState.Phase, frame: Int, level: Double) -> NSImage {
        switch phase {
        case .hidden, .preparing: recordIcon()
        case .recording: emptyCanvas()
        case .finalizing, .rewriting, .transcriptFallback: processing(frame: frame)
        case .complete, .copied: successIcon()
        case .noAudio: symbol("waveform.slash")
        case .failed: symbol("xmark.circle.fill")
        }
    }

    private static func recordIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            drawRing()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 9, y: 7, width: 6, height: 6)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func emptyCanvas() -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawRing() {
        NSColor.black.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 4, y: 2, width: 16, height: 16))
        ring.lineWidth = 1.72
        ring.stroke()
    }

    private static func successIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            NSColor.black.setStroke()
            let circle = NSBezierPath(ovalIn: NSRect(x: 4, y: 2, width: 16, height: 16))
            circle.lineWidth = 1.9
            circle.stroke()

            let check = NSBezierPath()
            check.move(to: NSPoint(x: 8.5, y: 10))
            check.line(to: NSPoint(x: 10.9, y: 7.6))
            check.line(to: NSPoint(x: 15.4, y: 12.3))
            check.lineWidth = 1.55
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func processing(frame: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            for index in 0..<3 {
                let wave = (sin(Double(frame) * 0.14 - Double(index) * 1.45) + 1) / 2
                let radius: CGFloat = 1.6
                NSColor.black.withAlphaComponent(0.3 + 0.65 * wave).setFill()
                NSBezierPath(ovalIn: NSRect(x: CGFloat(6 + index * 6) - radius,
                                            y: 10 - radius,
                                            width: radius * 2, height: radius * 2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func symbol(_ name: String) -> NSImage {
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        let canvas = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            guard let symbol else { return true }
            let side: CGFloat = 18
            symbol.draw(in: NSRect(x: (24 - side) / 2, y: (20 - side) / 2,
                                   width: side, height: side))
            return true
        }
        canvas.isTemplate = true
        return canvas
    }
}
