import AppKit
import ApplicationServices

/// Brings a real window to the front through Accessibility.
@MainActor public enum WindowFocus {
    public enum Outcome: Equatable { case done, appOnly, notAllowed, gone }

    public static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Shows the system dialog. Only call from a button.
    public static func requestPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    public static func focus(_ w: WindowInfo) -> Outcome {
        guard isAllowed else { return .notAllowed }
        guard let app = NSRunningApplication(processIdentifier: w.pid) else { return .gone }
        let ax = AXUIElementCreateApplication(w.pid)
        // A hung application must not hang this one.
        AXUIElementSetMessagingTimeout(ax, 0.5)
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &value)
        let windows = value as? [AXUIElement] ?? []
        let match = WindowMatcher.indexOfAccessibilityWindow(for: w, among: windows.map { (string($0), frame($0)) })
        if let match {
            let target = windows[match]
            AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        }
        // Setting frontmost works from the background, where plain activation is only a request.
        AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app.activate()
        return match == nil ? .appOnly : .done
    }

    private static func string(_ e: AXUIElement) -> String {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &v)
        return v as? String ?? ""
    }

    private static func frame(_ e: AXUIElement) -> CGRect {
        var p: CFTypeRef?, s: CFTypeRef?
        var r = CGRect.zero
        AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p)
        AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s)
        if let p, CFGetTypeID(p) == AXValueGetTypeID() { AXValueGetValue(p as! AXValue, .cgPoint, &r.origin) }
        if let s, CFGetTypeID(s) == AXValueGetTypeID() { AXValueGetValue(s as! AXValue, .cgSize, &r.size) }
        return r
    }
}
