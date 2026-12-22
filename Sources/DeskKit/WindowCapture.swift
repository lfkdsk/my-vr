import AppKit
import CoreGraphics
import CoreMedia
import ScreenCaptureKit

/// Lists windows. Everything here needs the Screen Recording permission, so callers check `isAllowed` first:
/// asking ScreenCaptureKit without it makes macOS show its dialog.
public enum WindowList {
    public static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func load() async throws -> [(info: WindowInfo, window: SCWindow)] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let me = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { w in
            guard w.windowLayer == 0, w.frame.width >= 120, w.frame.height >= 80,
                  let app = w.owningApplication, app.processID != me, !app.bundleIdentifier.isEmpty else { return nil }
            let title = w.title ?? ""
            guard w.isOnScreen || !title.isEmpty else { return nil }
            return (WindowInfo(id: w.windowID, pid: app.processID, bundleID: app.bundleIdentifier,
                               appName: app.applicationName, title: title, frame: w.frame, isOnScreen: w.isOnScreen), w)
        }.sorted { ($0.info.appName, $0.info.title, $0.info.id) < ($1.info.appName, $1.info.title, $1.info.id) }
    }

    /// Current frame, or nil once the window is gone. Needs no permission; the title is nil without it.
    static func current(_ id: CGWindowID) -> (frame: CGRect, title: String?)? {
        var value = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &value, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (frame, list.first?[kCGWindowName as String] as? String)
    }
}

/// One ScreenCaptureKit stream for one window, delivering into a `PanelSurface`.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let surface: PanelSurface
    /// Called on any thread when macOS or the user ends the capture.
    var onStop: (@Sendable (Error) -> Void)?
    /// Called on the capture queue when pictures begin or cease to arrive. macOS suspends a window that is
    /// minimised or on another desktop: the stream starts without an error but delivers nothing.
    var onDelivering: (@Sendable (Bool) -> Void)?
    private var delivering: Bool?
    private let queue = DispatchQueue(label: "desk-capture", qos: .userInteractive)
    private var stream: SCStream?
    private var scale: CGFloat = 2
    private var size = CGSize.zero

    init(surface: PanelSurface) { self.surface = surface }

    @MainActor func start(_ window: SCWindow) async throws {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        scale = max(1, CGFloat(filter.pointPixelScale))
        size = window.frame.size
        let s = SCStream(filter: filter, configuration: configuration(), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = s
        try await s.startCapture()
        // Stopped while starting.
        if stream == nil { try? await s.stopCapture() }
    }

    @MainActor func resize(_ newSize: CGSize) {
        guard newSize != size, let stream else { return }
        size = newSize
        stream.updateConfiguration(configuration()) { _ in }
    }

    @MainActor func stop() {
        onStop = nil
        let s = stream
        stream = nil
        s?.stopCapture { _ in }
    }

    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = min(8192, max(2, Int((size.width * scale).rounded())))
        c.height = min(8192, max(2, Int((size.height * scale).rounded())))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.minimumFrameInterval = CMTime(value: 1, timescale: 90)
        c.queueDepth = 4
        c.showsCursor = true
        c.capturesAudio = false
        c.ignoreShadowsSingleWindow = true
        c.shouldBeOpaque = true
        c.captureResolution = .best
        return c
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        // `.idle` means nothing changed: keep the old texture and do no work.
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        if status == .complete, let image = sample.imageBuffer { surface.submit(image) }
        if let now = Self.isDelivering(status), now != delivering {
            delivering = now
            onDelivering?(now)
        }
    }

    /// nil when the status says nothing either way.
    static func isDelivering(_ s: SCFrameStatus) -> Bool? {
        switch s {
        case .complete, .idle: return true
        case .suspended: return false
        default: return nil
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }
}
