import AppKit
import CoreGraphics
import os

enum TextInserter {
    enum Intent: Equatable { case dictation, replaceSelection }
    enum DeliveryResult {
        case inserted
        case copied(reason: CopyReason)

        enum CopyReason: String {
            case accessibilityUnavailable
            case noFocusedField
            case selectionChanged
            case pasteUnavailable
            case pasteUnverified
        }

        var wasInserted: Bool {
            if case .inserted = self { return true }
            return false
        }
    }

    private static let logger = Logger(subsystem: "app.refinery.macos", category: "text-insertion")

    static func deliver(_ text: String, to target: TextTarget?, intent: Intent) async -> DeliveryResult {
        guard !text.isEmpty else { return .copied(reason: .pasteUnavailable) }
        guard AccessibilityBridge.isTrusted else {
            return copyFallback(text, reason: .accessibilityUnavailable)
        }
        let destination: TextTarget?
        var unavailableReason: DeliveryResult.CopyReason = .noFocusedField
        switch intent {
        case .dictation:
            // Use the editable field that is focused when the result arrives. If
            // the user selected context in the original field, restore its caret
            // only when the field's contents are still unchanged.
            var focused = AccessibilityBridge.capture(requireEditable: true)
            // Some editors briefly stop advertising their editable role during
            // transcription. Keep the field captured at the start only while
            // it is still the focused element in the same frontmost app.
            if focused == nil, let target, target.isEditable,
               AccessibilityBridge.isFocused(target) {
                if let current = AccessibilityBridge.capture(),
                   AccessibilityBridge.sameElement(current, target) {
                    focused = TextTarget(element: current.element, appPID: current.appPID,
                                         isEditable: true, originalValue: current.originalValue,
                                         selectionRange: current.selectionRange,
                                         selectedText: current.selectedText)
                } else {
                    focused = target
                }
            }
            if let current = focused, !current.selectedText.isEmpty, let target,
               AccessibilityBridge.sameElement(current, target),
               current.selectedText != target.selectedText,
               AccessibilityBridge.restoreCaret(target) {
                focused = AccessibilityBridge.capture(requireEditable: true)
            }
            if let current = focused, !current.selectedText.isEmpty,
               !(target.map { AccessibilityBridge.sameElement(current, $0) && current.selectedText == $0.selectedText } ?? false) {
                destination = nil
                unavailableReason = .selectionChanged
            } else {
                destination = focused
            }
        case .replaceSelection:
            destination = target.flatMap { AccessibilityBridge.canReplaceSelection($0) ? $0 : nil }
            unavailableReason = .selectionChanged
        }
        guard let destination else {
            return copyFallback(text, reason: unavailableReason)
        }
        let pastedText = intent == .dictation ? dictationText(text, at: destination) : text
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(pastedText, forType: .string) else {
            return copyFallback(text, reason: .pasteUnavailable)
        }
        let source = CGEventSource(stateID: .privateState)
        let commandDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true)
        let pasteDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let pasteUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        let commandUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false)
        guard let commandDown, let pasteDown, let pasteUp, let commandUp else {
            return copyFallback(text, reason: .pasteUnavailable)
        }
        for event in [commandDown, pasteDown, pasteUp, commandUp] {
            RefineryGeneratedEvent.mark(event)
        }
        commandDown.flags = .maskCommand
        pasteDown.flags = .maskCommand
        pasteUp.flags = .maskCommand
        try? await Task.sleep(for: .milliseconds(80))
        commandDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(10))
        pasteDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(10))
        pasteUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)
        // A web editor may update its accessibility value after the paste event.
        // Give it a short, bounded chance to report the change before falling
        // back to the clipboard. Never send a second paste: that could duplicate
        // text in editors whose accessibility value is delayed or unavailable.
        var inserted = false
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(100))
            if destination.originalValue != nil, destination.selectionRange != nil {
                inserted = AccessibilityBridge.containsInsertedText(pastedText, in: destination)
                    || (intent == .dictation && AccessibilityBridge.valueChangedAndContains(pastedText, in: destination))
            } else {
                inserted = AccessibilityBridge.isFocused(destination)
            }
            if inserted { break }
        }
        if !inserted {
            // Clipboard managers or the destination app may change the pasteboard
            // during the paste attempt. Recopy the result before reporting it as copied.
            if board.string(forType: .string) != text { copy(text) }
            logger.info("Paste was not confirmed; result remains on clipboard")
            return .copied(reason: .pasteUnverified)
        }
        logger.info("Paste confirmed")
        return .inserted
    }

    private static func copyFallback(_ text: String, reason: DeliveryResult.CopyReason) -> DeliveryResult {
        copy(text)
        logger.info("Copied instead of inserting: \(reason.rawValue, privacy: .public)")
        return .copied(reason: reason)
    }

    private static func dictationText(_ text: String, at target: TextTarget) -> String {
        guard let value = target.originalValue, let range = target.selectionRange,
              range.length == 0, range.location > 0,
              let first = text.first,
              first.isLetter || first.isNumber || "\"'“‘(".contains(first) else { return text }
        let characters = value as NSString
        guard range.location <= characters.length else { return text }
        let before = characters.substring(to: range.location)
        let after = characters.substring(from: range.location)
        guard let previous = before.last,
              !(after.first?.isLetter == true || after.first?.isNumber == true) else { return text }
        if previous.isLetter || previous.isNumber { return ". " + text }
        if ".,!?;:)]}”’\"'".contains(previous) { return " " + text }
        return text
    }

    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}
