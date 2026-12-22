import AppKit
import AVFoundation
import StereoKit
import UniformTypeIdentifiers

@MainActor public final class PlayerApp: NSObject, NSApplicationDelegate {
    private let model: PlayerModel
    private let display: DisplayController
    private let files: [URL]
    private var timer: Timer?
    private var keys: Any?

    init(files: [URL], windowed: Bool) throws {
        model = PlayerModel(renderer: try StereoRenderer())
        model.wantsGlasses = !windowed
        display = DisplayController(model: model)
        self.files = files
    }

    public static func run(files: [URL], windowed: Bool) throws {
        let app = NSApplication.shared
        let me = try PlayerApp(files: files, windowed: windowed)
        app.setActivationPolicy(.regular)
        app.delegate = me
        app.mainMenu = me.menu()
        withExtendedLifetime(me) { app.run() }
    }

    public func applicationDidFinishLaunching(_ n: Notification) {
        display.showControls()
        display.refresh()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            let w = n.object as? NSWindow
            MainActor.assumeIsolated { if self?.display.isControl(w) == true { NSApp.terminate(nil) } }
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.model.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Only this app's own key presses, so no permission is needed.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) == true } ? nil : e
        }
        NSApp.activate()
        if !files.isEmpty { model.open(files) }
    }

    private func handle(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, NSApp.modalWindow == nil,
              !(NSApp.keyWindow?.firstResponder is NSText) else { return false }
        let key: String = switch e.specialKey {
        case .leftArrow: "left"
        case .rightArrow: "right"
        case .upArrow: "up"
        case .downArrow: "down"
        case .pageUp: "pageup"
        case .pageDown: "pagedown"
        default: e.keyCode == 53 ? "escape" : e.charactersIgnoringModifiers ?? ""
        }
        guard let c = PlayerCommand.from(key: key, shift: e.modifierFlags.contains(.shift)) else { return false }
        model.perform(c)
        return true
    }

    public func applicationWillTerminate(_ n: Notification) {
        display.shutdown()
        model.shutdown()
    }

    public func application(_ a: NSApplication, open urls: [URL]) { model.open(urls) }

    @objc private func openFiles() { ControlPanel.openFiles(model) }

    private func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let i = NSMenuItem()
            i.submenu = m
            bar.addItem(i)
        }
        add("VR 播放器", [NSMenuItem(title: "隐藏", action: #selector(NSApplication.hide), keyEquivalent: "h"),
                       NSMenuItem(title: "退出 VR 播放器", action: #selector(NSApplication.terminate), keyEquivalent: "q")])
        let open = NSMenuItem(title: "打开…", action: #selector(openFiles), keyEquivalent: "o")
        open.target = self
        add("文件", [open])
        return bar
    }
}

/// Work without a window.
public enum Headless {
    @MainActor public static func describe(_ url: URL) async throws -> String {
        let item = try await MediaLoader.open(url, renderer: try StereoRenderer())
        defer { item.close() }
        let i = item.info
        var lines = ["文件:\(url.lastPathComponent)", "类型:\(i.isVideo ? "视频" : "图片")", "画面:\(Int(i.size.width))×\(Int(i.size.height))",
                     "3D 格式:\(i.detection.layout.title)\(i.detection.swapped ? "(左右互换)" : ""),依据:\(i.detection.reason)"]
        if i.depth != 0 { lines.append(String(format: "文件自带深度:%+.2f%%", i.depth * 100)) }
        if i.isVideo { lines.append(String(format: "时长:%.1f 秒", i.duration)) }
        if let w = i.warning { lines.append("注意:\(w)") }
        return lines.joined(separator: "\n")
    }

    /// What the glasses would show, as a picture.
    @MainActor public static func render(_ url: URL, layout: StereoLayout? = nil, mode: OutputMode = .sideBySide, seconds: Double = 0,
                                        settings: ScreenSettings = ScreenSettings()) async throws -> CGImage {
        let renderer = try StereoRenderer()
        let item = try await MediaLoader.open(url, renderer: renderer)
        defer { item.close() }
        var s = settings
        s.swapEyes = s.swapEyes != item.info.detection.swapped
        if s.depth == 0 { s.depth = item.info.depth }
        let frame = try await self.frame(of: item, seconds: seconds)
        return try renderer.image(frame, layout: layout ?? item.info.detection.layout, settings: s, mode: mode)
    }

    @MainActor static func frame(of item: MediaItem, seconds: Double, timeout: Double = 10) async throws -> StereoFrame {
        if let p = item.player {
            p.isMuted = true
            while p.currentItem?.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
            await p.seek(to: CMTime(seconds: seconds, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        let deadline = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < deadline {
            if let f = item.newFrame(hostTime: CACurrentMediaTime()) { return f }
            if let e = item.player?.currentItem?.error { throw MediaError(VideoItem.unplayableMessage(item.info.url, detail: e.localizedDescription)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MediaError("解码超时,没有得到画面")
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw MediaError("无法写入 \(url.path)") }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw MediaError("无法写入 \(url.path)") }
    }
}
