import AppKit
import ApplicationServices
import Combine
import Foundation
import GlassesKit

/// The small, safe control surface for a VITURE Pro 2.
///
/// It deliberately uses the shared HID listener. Queries do not take ownership of
/// the IMU stream, so SpaceWalker can keep rendering while this menu bar app runs.
@MainActor
public final class ControlModel: ObservableObject {
    public enum DisplayMode: UInt8 {
        case twoD = 0x31
        case threeD = 0x32

        var title: String { self == .twoD ? "2D" : "3D" }
    }

    @Published public private(set) var connected = false
    @Published public private(set) var product = "VITURE Pro 2"
    @Published public private(set) var firmware = "—"
    @Published public private(set) var serial = "—"
    @Published public private(set) var brightness: Int?
    @Published public private(set) var volume: Int?
    @Published public private(set) var displayMode: DisplayMode?
    @Published public private(set) var lastPose: PoseSample?
    @Published public private(set) var error: String?
    @Published public private(set) var accessibilityAllowed = AXIsProcessTrusted()

    private lazy var glasses: Glasses = Glasses { [weak self] event in
        guard let self else { return }
        Task { @MainActor in self.receive(event) }
    }
    private var refreshTask: Task<Void, Never>?

    public init() {
        _ = glasses.start()
    }

    private func receive(_ event: GlassesEvent) {
        switch event {
        case .connected(let name):
            connected = true
            product = name
            refresh()
        case .disconnected:
            connected = false
        case .pose(let pose):
            lastPose = pose
        case .raw:
            break
        case .message(let frame):
            parse(frame)
        }
    }

    private func parse(_ frame: Frame) {
        guard frame.payload.count >= 2, frame.payload[0] == 0 else { return }
        let value = frame.payload[1]
        switch frame.id {
        case MessageID.firmwareVersion + MessageID.replyOffset:
            let bytes = Array(frame.payload.dropFirst()).prefix { $0 != 0 }
            firmware = String(decoding: bytes, as: UTF8.self)
        case MessageID.serial + MessageID.replyOffset:
            let bytes = Array(frame.payload.dropFirst()).prefix { $0 != 0 }
            serial = String(decoding: bytes, as: UTF8.self)
        case MessageID.brightness + MessageID.replyOffset:
            brightness = Int(value)
        case MessageID.volume + MessageID.replyOffset:
            volume = Int(value)
        case MessageID.displayMode + MessageID.replyOffset:
            displayMode = DisplayMode(rawValue: value)
        default:
            break
        }
    }

    public func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            // Let the HID match callback settle before issuing read-only requests.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            glasses.queue.sync {
                _ = glasses.query(MessageID.firmwareVersion)
                _ = glasses.query(MessageID.serial)
                _ = glasses.query(MessageID.brightness)
                _ = glasses.query(MessageID.volume)
                _ = glasses.query(MessageID.displayMode)
            }
        }
    }

    public func setDisplayMode(_ mode: DisplayMode) {
        glasses.queue.async { [glasses] in
            _ = glasses.send(Frame(id: MessageID.setDisplayMode, payload: [mode.rawValue]))
        }
        displayMode = mode
    }

    /// Sends SpaceWalker's standard recenter shortcut. It affects the running
    /// SpaceWalker session and is intentionally separate from IMU calibration.
    public func recenterSpaceWalker() {
        accessibilityAllowed = AXIsProcessTrusted()
        guard accessibilityAllowed else {
            requestAccessibilityPermission()
            return
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 15, keyDown: true) // R
        let up = CGEvent(keyboardEventSource: source, virtualKey: 15, keyDown: false)
        down?.flags = [.maskControl, .maskAlternate, .maskCommand]
        up?.flags = [.maskControl, .maskAlternate, .maskCommand]
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    public func requestAccessibilityPermission() {
        // Ask TCC to show the standard macOS prompt first. The user still has
        // to approve the permission in System Settings; we never toggle it.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityAllowed = AXIsProcessTrustedWithOptions(options)
        if accessibilityAllowed { return }
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
}
