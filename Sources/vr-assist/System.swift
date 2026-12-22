// Thin wrappers around macOS. No decisions here.
import AppKit
import ApplicationServices
import AssistKit
import Carbon.HIToolbox
import CoreAudio

struct Display {
    var key: String
    var name: String
    var id: CGDirectDisplayID
    /// Global coordinates with the origin at the top left, as CGEvent and Accessibility use.
    var bounds: CGRect
    var screen: NSScreen

    /// Everything except the glasses' own panel, SpaceWalker's virtual screens first.
    static func usable() -> [Display] {
        let all = NSScreen.screens.compactMap { s -> (NSScreen, CGDirectDisplayID, String)? in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let text = CFUUIDCreateString(nil, u) as String? else { return nil }
            return (s, id, text)
        }
        let bounds = all.map { CGDisplayBounds($0.1) }
        let keys = stableDisplayKeys(all.indices.map { (all[$0].2, bounds[$0].minX, bounds[$0].minY) })
        return all.indices
            .map { Display(key: keys[$0], name: all[$0].0.localizedName, id: all[$0].1, bounds: bounds[$0], screen: all[$0].0) }
            .filter { !$0.name.uppercased().contains("VITURE") }
            .sorted { (!$0.isVirtual ? 1 : 0, $0.bounds.minX, $0.bounds.minY) < (!$1.isVirtual ? 1 : 0, $1.bounds.minX, $1.bounds.minY) }
    }

    var isVirtual: Bool { name.hasPrefix("Dummy") }
}

enum Pointer {
    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func move(to p: CGPoint) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    static func age(_ types: CGEventType...) -> Double {
        types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    static var buttonDown: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
    }
}

enum WindowFocus {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func askForPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private static let queue = DispatchQueue(label: "window-focus")

    static func focusFrontmost(on display: CGRect) {
        guard isTrusted else { return }
        queue.async {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let windows = list.compactMap { w -> WindowInfo? in
                guard let pid = w[kCGWindowOwnerPID as String] as? Int32,
                      let layer = w[kCGWindowLayer as String] as? Int,
                      let b = w[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: b) else { return nil }
                return WindowInfo(pid: pid, layer: layer, alpha: w[kCGWindowAlpha as String] as? Double ?? 1, frame: frame)
            }
            var skip: Set<Int32> = [getpid()]
            for a in NSRunningApplication.runningApplications(withBundleIdentifier: HeadSession.spaceWalkerID) { skip.insert(a.processIdentifier) }
            guard let target = WindowInfo.frontmost(in: windows, on: display, excluding: skip) else { return }
            focus(target)
        }
    }

    private static func focus(_ target: WindowInfo) {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        // There is no public link between the window list and Accessibility, so match by frame.
        guard let window = windows.first(where: { w in
            guard let f = frame(w) else { return false }
            return abs(f.minX - target.frame.minX) < 3 && abs(f.minY - target.frame.minY) < 3
                && abs(f.width - target.frame.width) < 3 && abs(f.height - target.frame.height) < 3
        }) else { return }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private static func frame(_ w: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(w, 0.5)
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

enum Media {
    /// The keyboard's media keys. Needs the Accessibility permission. Play/pause is a toggle.
    static func pressKey(_ key: Int32) {
        for down in [true, false] {
            let state = down ? 0xa : 0xb
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state) << 8),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: Int(key) << 16 | state << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    enum Command: Int { case play = 0, pause = 1 }

    /// Discrete commands to the current player, through the private MediaRemote framework.
    /// Run inside osascript because macOS 15.4+ restricts that framework for ordinary processes.
    static func send(_ command: Command) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", """
        ObjC.import('Foundation');
        $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
        ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
        $.MRMediaRemoteSendCommand(\(command.rawValue), $());
        delay(0.3);
        """]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

struct AudioSystem: WearEnvironment {
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T>(_ object: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = a, v = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        return status == noErr ? v : nil
    }

    private static func objects(_ s: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(s), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uid(_ device: AudioObjectID) -> String? {
        read(device, address(kAudioDevicePropertyDeviceUID), nil as Unmanaged<CFString>?)??.takeRetainedValue() as String?
    }

    private static func device(_ wanted: String) -> AudioObjectID? {
        objects(kAudioHardwarePropertyDevices).first { uid($0) == wanted }
    }

    private static let mute = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    /// Empty before macOS 14.2, which then means media is never paused.
    func playingProcesses() -> Set<Int32> {
        guard #available(macOS 14.2, *) else { return [] }
        var skip: Set<Int32> = [getpid()]
        for a in NSRunningApplication.runningApplications(withBundleIdentifier: HeadSession.spaceWalkerID) { skip.insert(a.processIdentifier) }
        return Set(Self.objects(kAudioHardwarePropertyProcessObjectList).compactMap { p in
            guard Self.read(p, Self.address(kAudioProcessPropertyIsRunningOutput), UInt32(0)) == 1,
                  let pid = Self.read(p, Self.address(kAudioProcessPropertyPID), Int32(0)), !skip.contains(pid) else { return nil }
            return pid
        })
    }

    func outputDevice() -> String? {
        Self.read(AudioObjectID(kAudioObjectSystemObject), Self.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)).flatMap(Self.uid)
    }

    func isMuted(_ device: String) -> Bool? {
        guard let id = Self.device(device) else { return nil }
        var a = Self.mute, settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue else { return nil }
        return Self.read(id, a, UInt32(0)).map { $0 != 0 }
    }

    func setMuted(_ on: Bool, _ device: String) {
        guard let id = Self.device(device) else { return }
        var a = Self.mute, v: UInt32 = on ? 1 : 0
        AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }
}

enum Desktop {
    static func missionControl() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    /// Private, but the only way that needs neither a permission nor a simulated key press.
    private typealias Lock = @convention(c) () -> Int32
    private static let lockFunction: Lock? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
              let f = dlsym(h, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(f, to: Lock.self)
    }()
    static var canLock: Bool { lockFunction != nil }
    static func lock() { _ = lockFunction?() }
}

/// ⌃⌥⌘R anywhere. Carbon hot keys need no permission.
final class HotKey {
    private let action: () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(action: @escaping () -> Void) { self.action = action }

    func register() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().action()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        return RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey | cmdKey),
                                   EventHotKeyID(signature: 0x56524153, id: 1), GetApplicationEventTarget(), 0, &key) == noErr
    }
}
