import AppKit
import ApplicationServices
import CoreGraphics

struct TextTarget {
    let element: AXUIElement
    let appPID: pid_t
    let isEditable: Bool
    let originalValue: String?
    let selectionRange: CFRange?
    let selectedText: String
}

enum AccessibilityBridge {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func capture(requireSelection: Bool = false, requireEditable: Bool = false) -> TextTarget? {
        guard isTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        guard let element: AXUIElement = attribute(system, kAXFocusedUIElementAttribute) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        let role: String = attribute(element, kAXRoleAttribute) ?? ""
        let subrole: String = attribute(element, kAXSubroleAttribute) ?? ""
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else { return nil }
        // Browsers often keep the focus on a child of the read-only web area.
        // Its selected text belongs to an ancestor rather than the focused node.
        let selectionOwner = requireSelection ? selectedTextOwner(startingAt: element) : nil
        let textElement = selectionOwner?.element ?? element
        let textRole: String = attribute(textElement, kAXRoleAttribute) ?? ""
        let textSubrole: String = attribute(textElement, kAXSubroleAttribute) ?? ""
        guard textRole != "AXSecureTextField", textSubrole != "AXSecureTextField" else { return nil }
        let textRoles = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        var settable: DarwinBoolean = false
        let valueIsSettable = AXUIElementIsAttributeSettable(textElement, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
        let isEditable = textRoles.contains(textRole) || valueIsSettable
        if requireEditable && !isEditable { return nil }
        let selectedText = selectionOwner?.text ?? (attribute(element, kAXSelectedTextAttribute) as String? ?? "")
        if requireSelection && selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let value: String? = attribute(textElement, kAXValueAttribute)
        var selection: CFRange?
        if let axValue: AXValue = attribute(textElement, kAXSelectedTextRangeAttribute) {
            var range = CFRange(location: 0, length: 0)
            if AXValueGetType(axValue) == .cfRange && AXValueGetValue(axValue, .cfRange, &range) { selection = range }
        }
        return TextTarget(element: textElement, appPID: pid, isEditable: isEditable, originalValue: value,
                          selectionRange: selection, selectedText: selectedText)
    }

    private static func selectedTextOwner(startingAt element: AXUIElement) -> (element: AXUIElement, text: String)? {
        var current = element
        for _ in 0..<10 {
            if let text: String = attribute(current, kAXSelectedTextAttribute),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (current, text)
            }
            guard let parent: AXUIElement = attribute(current, kAXParentAttribute) else { break }
            current = parent
        }
        return nil
    }

    static func captureSelection() -> String? {
        guard let target = capture(requireSelection: true) else { return nil }
        return target.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Describe where a draft is going without reading the field's contents.
    /// This is only added to a request when the user captures screen context.
    static func destinationContext(for target: TextTarget?) -> String {
        guard let target else { return "" }
        var details: [String] = []
        if let name = NSRunningApplication(processIdentifier: target.appPID)?.localizedName,
           let name = shortLabel(name, limit: 80) {
            details.append("App: \(name)")
        }
        if let window: AXUIElement = attribute(target.element, kAXWindowAttribute),
           let title: String = attribute(window, kAXTitleAttribute),
           let title = shortLabel(title, limit: 120) {
            details.append("Window: \(title)")
        }
        if target.isEditable {
            let role: String = attribute(target.element, kAXRoleAttribute) ?? ""
            let roles = ["AXTextField": "text field", "AXTextArea": "text area",
                         "AXSearchField": "search field", "AXComboBox": "combo box"]
            details.append("Focused input: \(roles[role] ?? "editable field")")
            let title: String? = attribute(target.element, kAXTitleAttribute)
            let description: String? = attribute(target.element, kAXDescriptionAttribute)
            if let label = shortLabel(title ?? description ?? "", limit: 100) {
                details.append("Input label: \(label)")
            }
        }
        return details.joined(separator: "\n")
    }

    private static func shortLabel(_ text: String, limit: Int) -> String? {
        let cleaned = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(limit))
    }

    /// Read selections from apps that do not expose AXSelectedText (notably some
    /// browser content) without leaving the user's clipboard changed.
    @MainActor static func captureSelectionByCopy() async -> TextTarget? {
        guard let focused = capture() else { return nil }
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item -> [NSPasteboard.PasteboardType: Data] in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        } ?? []
        let source = CGEventSource(stateID: .privateState)
        guard let commandDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true),
              let copyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true),
              let copyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false),
              let commandUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) else { return nil }
        let initialChangeCount = board.changeCount
        for event in [commandDown, copyDown, copyUp, commandUp] {
            event.flags = .maskCommand
            RefineryGeneratedEvent.mark(event)
        }
        commandDown.post(tap: .cghidEventTap)
        copyDown.post(tap: .cghidEventTap)
        copyUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)
        // Give the frontmost app time to answer Cmd-C even if the shortcut is
        // cancelled; restoring the pasteboard too early could lose its copy.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { continuation.resume() }
        }
        let copiedChangeCount = board.changeCount
        let copied = copiedChangeCount != initialChangeCount && !(board.types ?? []).contains(.fileURL)
            ? board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        if copiedChangeCount != initialChangeCount && board.changeCount == copiedChangeCount {
            board.clearContents()
            let items = saved.map { representations -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in representations { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { board.writeObjects(items) }
        }
        guard !Task.isCancelled, let copied, !copied.isEmpty, copied.count <= 50_000,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == focused.appPID else { return nil }
        return TextTarget(element: focused.element, appPID: focused.appPID, isEditable: false,
                          originalValue: nil, selectionRange: nil, selectedText: copied)
    }

    static func isFocused(_ target: TextTarget) -> Bool {
        guard isTrusted, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.appPID else { return false }
        let system = AXUIElementCreateSystemWide()
        guard let focused: AXUIElement = attribute(system, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(focused, target.element)
    }

    static func sameElement(_ lhs: TextTarget, _ rhs: TextTarget) -> Bool {
        lhs.appPID == rhs.appPID && CFEqual(lhs.element, rhs.element)
    }

    static func restoreCaret(_ target: TextTarget) -> Bool {
        guard isFocused(target), let range = target.selectionRange, range.length == 0,
              let before = target.originalValue,
              let current: String = attribute(target.element, kAXValueAttribute),
              current == before else { return false }
        var caret = range
        guard let value = AXValueCreate(.cfRange, &caret) else { return false }
        return AXUIElementSetAttributeValue(target.element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    static func isUnchanged(_ target: TextTarget) -> Bool {
        guard isFocused(target) else { return false }
        let focused = target.element
        guard let original = target.originalValue,
              let current: String = attribute(focused, kAXValueAttribute), current == original else { return false }
        guard let originalRange = target.selectionRange,
              let currentRangeValue: AXValue = attribute(focused, kAXSelectedTextRangeAttribute) else { return false }
        var currentRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(currentRangeValue, .cfRange, &currentRange),
              currentRange.location == originalRange.location,
              currentRange.length == originalRange.length else { return false }
        let currentSelection: String = attribute(focused, kAXSelectedTextAttribute) ?? ""
        return currentSelection == target.selectedText
    }

    static func canReplaceSelection(_ target: TextTarget) -> Bool {
        guard target.isEditable, !target.selectedText.isEmpty, isFocused(target) else { return false }
        if target.originalValue != nil && target.selectionRange != nil { return isUnchanged(target) }
        let currentSelection: String = attribute(target.element, kAXSelectedTextAttribute) ?? ""
        return currentSelection == target.selectedText
    }

    static func containsInsertedText(_ text: String, in target: TextTarget) -> Bool {
        guard let before = target.originalValue, let range = target.selectionRange,
              let after: String = attribute(target.element, kAXValueAttribute) else { return false }
        let nsBefore = before as NSString
        guard range.location >= 0, range.length >= 0,
              range.location + range.length <= nsBefore.length else { return false }
        let expected = nsBefore.replacingCharacters(in: NSRange(location: range.location, length: range.length), with: text)
        return after == expected
    }

    static func valueChangedAndContains(_ text: String, in target: TextTarget) -> Bool {
        guard let before = target.originalValue,
              let after: String = attribute(target.element, kAXValueAttribute) else { return false }
        return after != before && after.contains(text)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
