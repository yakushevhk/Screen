import Foundation
import ApplicationServices
import CoreGraphics

/// Small synchronous wrapper around the macOS Accessibility hit-testing API.
///
/// Pixel-based hover analysis remains useful as a fallback for arbitrary or
/// incorrectly authored applications, but when Accessibility permission is
/// available macOS can tell us the actual control role/title/frame under the
/// pointer. This metadata is much more precise for automatic zoom planning:
/// a button remains a stable target even if its hover highlight is subtle or
/// disabled in the current appearance.
enum AccessibilityElementInspector {
    private static var promptedThisLaunch = false

    static func isTrusted(prompt: Bool) -> Bool {
        if AXIsProcessTrusted() { return true }
        guard prompt, !promptedThisLaunch else { return false }
        promptedThisLaunch = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func element(at screenPoint: CGPoint, displayBounds: CGRect) -> SemanticUIElement? {
        guard isTrusted(prompt: false) else { return nil }
        let system = AXUIElementCreateSystemWide()
        var rawElement: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(system, Float(screenPoint.x), Float(screenPoint.y), &rawElement)
        guard result == .success, let hitElement = rawElement else { return nil }

        // Hit testing often returns a static text/image child inside the actual
        // control. Walk a short parent chain and prefer the nearest interactive
        // ancestor; otherwise retain the original hit so probes still explain what
        // is on screen. The floating recorder controls are deliberately excluded
        // from captured video, so this process is never a zoom target.
        var current: AXUIElement? = hitElement
        var firstMetadata: SemanticUIElement?
        for _ in 0..<6 {
            guard let element = current else { break }
            var elementPID = pid_t()
            if AXUIElementGetPid(element, &elementPID) == .success, elementPID == getpid() {
                return nil
            }
            if let metadata = makeMetadata(for: element, fallbackPoint: screenPoint, displayBounds: displayBounds) {
                if firstMetadata == nil { firstMetadata = metadata }
                if isInteractive(role: metadata.role) { return metadata }
            }
            var parentValue: AnyObject?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parent = parentValue else { break }
            current = (parent as! AXUIElement)
        }
        return firstMetadata
    }

    private static func makeMetadata(for element: AXUIElement, fallbackPoint: CGPoint, displayBounds: CGRect) -> SemanticUIElement? {
        guard let role = copyString(kAXRoleAttribute, from: element), !role.isEmpty else { return nil }
        let title = copyString(kAXTitleAttribute, from: element)
            ?? copyString(kAXDescriptionAttribute, from: element)
            ?? copyString(kAXRoleDescriptionAttribute, from: element)
            ?? ""
        let position = copyPosition(kAXPositionAttribute, from: element) ?? fallbackPoint
        let size = copySize(kAXSizeAttribute, from: element) ?? CGSize(width: 24, height: 24)
        guard displayBounds.width > 0, displayBounds.height > 0 else { return nil }

        // Accessibility positions use the same global top-left desktop coordinate
        // space as CGEvent locations on macOS. Store normalized display coordinates
        // because recordings/projects must remain independent of a particular monitor.
        let x = (position.x - displayBounds.minX) / displayBounds.width
        let y = (position.y - displayBounds.minY) / displayBounds.height
        return SemanticUIElement(
            role: role,
            title: String(title.prefix(160)),
            x: max(0, min(1, x)),
            y: max(0, min(1, y)),
            width: max(0, min(1, size.width / displayBounds.width)),
            height: max(0, min(1, size.height / displayBounds.height))
        )
    }

    static func isInteractive(role: String) -> Bool {
        let interactiveRoles: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox",
            "AXMenuItem", "AXMenuButton", "AXLink", "AXSlider", "AXTextField",
            "AXTextArea", "AXSearchField", "AXSecureTextField", "AXTab", "AXSegmentedControl",
            "AXStepper", "AXSwitch", "AXDisclosureTriangle", "AXIncrementor", "AXBusyIndicator"
        ]
        return interactiveRoles.contains(role)
    }

    private static func copyString(_ attribute: String, from element: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyPosition(_ attribute: String, from element: AXUIElement) -> CGPoint? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              CFGetTypeID(value!) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue((value as! AXValue), .cgPoint, &point) else { return nil }
        return point
    }

    private static func copySize(_ attribute: String, from element: AXUIElement) -> CGSize? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              CFGetTypeID(value!) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue((value as! AXValue), .cgSize, &size) else { return nil }
        return size
    }
}
