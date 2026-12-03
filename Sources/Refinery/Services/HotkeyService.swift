import AppKit
import Carbon
import os

enum RefineryGeneratedEvent {
    static let tag: Int64 = 0x524546494E455259

    static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
    }
}

final class HotkeyService {
    private let logger = Logger(subsystem: "app.refinery.macos", category: "shortcuts")
    enum Action { case recordDown, recordUp, functionDown, functionUp, functionAborted, rewrite, cancel }
    var onAction: ((Action) -> Void)?
    var shortcuts: (Shortcut, Shortcut) = (.record, .rewrite)
    var functionKeyEnabled = true {
        didSet { if !functionKeyEnabled { interruptFunctionGesture() } }
    }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var recordHeld = false
    private var functionKeyDown = false
    private var functionRecording = false
    private static let chordModifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskHelp]

    func start() -> Bool {
        if let tap {
            if CFMachPortIsValid(tap) {
                if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
                if CGEvent.tapIsEnabled(tap: tap) { return true }
            }
            stop()
        }
        logger.info("Starting active event tap. Accessibility: \(AXIsProcessTrusted())")
        let observed: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown,
                                       .rightMouseDown, .otherMouseDown, .scrollWheel,
                                       .tapDisabledByTimeout, .tapDisabledByUserInput]
        let mask = observed.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<HotkeyService>.fromOpaque(info).takeUnretainedValue()
            return service.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                              callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            logger.error("CGEvent.tapCreate failed")
            return false
        }
        tap = newTap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: newTap, enable: true)
        guard CFMachPortIsValid(newTap), CGEvent.tapIsEnabled(tap: newTap) else {
            logger.error("Event tap was created but did not enable")
            stop()
            return false
        }
        logger.info("Event tap active")
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
        if recordHeld { emit(.recordUp) }
        recordHeld = false
        functionKeyDown = false
        if functionRecording { emit(.functionAborted) }
        functionRecording = false
    }

    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if recordHeld { emit(.recordUp) }
            recordHeld = false
            if functionRecording { emit(.functionAborted) }
            functionRecording = false
            functionKeyDown = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == RefineryGeneratedEvent.tag {
            return false
        }
        if type == .flagsChanged {
            handleFunctionFlags(event.flags)
            return false
        }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].contains(type) { return false }
        let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if type == .keyDown && functionKeyDown { interruptFunctionGesture() }
        var modifiers: UInt64 = 0
        if flags.contains(.maskControl) { modifiers |= UInt64(controlKey) }
        if flags.contains(.maskAlternate) { modifiers |= UInt64(optionKey) }
        if flags.contains(.maskShift) { modifiers |= UInt64(shiftKey) }
        if flags.contains(.maskCommand) { modifiers |= UInt64(cmdKey) }
        let (record, rewrite) = shortcuts
        if type == .keyDown && key == 53 {
            emit(.cancel)
            return false
        }
        // Fn remains available to macOS and other apps. A chord never triggers a Refinery shortcut.
        if functionKeyDown || flags.contains(.maskSecondaryFn) { return false }
        if key == record.keyCode {
            if type == .keyDown && modifiers == record.modifiers {
                if !recordHeld {
                    recordHeld = true
                    emit(.recordDown)
                }
                return true
            }
            if type == .keyUp && recordHeld {
                recordHeld = false
                emit(.recordUp)
                return true
            }
        }
        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            if key == rewrite.keyCode && modifiers == rewrite.modifiers {
                emit(.rewrite)
                return true
            }
        }
        return false
    }

    private func handleFunctionFlags(_ flags: CGEventFlags) {
        let down = flags.contains(.maskSecondaryFn)
        if down && !functionKeyDown {
            functionKeyDown = true
            guard functionKeyEnabled, flags.intersection(Self.chordModifiers).isEmpty else { return }
            functionRecording = true
            logger.info("Fn pressed; starting recording")
            emit(.functionDown)
        } else if !down && functionKeyDown {
            functionKeyDown = false
            if functionRecording {
                logger.info("Fn released; finishing recording")
                emit(.functionUp)
            }
            functionRecording = false
        } else if down && functionKeyDown && functionRecording && !flags.intersection(Self.chordModifiers).isEmpty {
            interruptFunctionGesture()
        }
    }

    private func interruptFunctionGesture() {
        if functionRecording {
            logger.info("Fn used with another action; discarding recording")
            emit(.functionAborted)
        }
        functionRecording = false
    }

    private func emit(_ action: Action) {
        DispatchQueue.main.async { [weak self] in self?.onAction?(action) }
    }
}
