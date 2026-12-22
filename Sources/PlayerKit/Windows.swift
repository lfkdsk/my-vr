import AppKit
import GlassesKit
import QuartzCore
import StereoKit
import SwiftUI

/// Draws the model at the refresh rate of whatever screen it is on.
@MainActor final class RenderView: NSView {
    private let model: PlayerModel
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?

    init(model: PlayerModel) {
        self.model = model
        super.init(frame: .zero)
        metal.device = model.renderer.device
        metal.pixelFormat = StereoRenderer.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.backgroundColor = .black
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { metal }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The link retains its target, so it must end with the window.
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        resize()
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); resize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }

    private func resize() {
        let size = convertToBacking(bounds).size
        metal.contentsScale = window?.backingScaleFactor ?? 1
        if metal.drawableSize != size { metal.drawableSize = size }
        model.markDirty()
    }

    @objc private func tick(_ link: CADisplayLink) { model.draw(to: metal, hostTime: link.targetTimestamp) }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { urls(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let u = urls(sender)
        model.open(u)
        return !u.isEmpty
    }
}

private final class GlassesWindow: NSWindow {
    // Keys stay with the control window on the Mac's display.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

/// Puts the picture on the glasses or in a preview window, and follows changes of the display.
@MainActor final class DisplayController {
    private let model: PlayerModel
    private var glassesWindow: NSWindow?
    private var previewWindow: NSWindow?
    private var controlWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []

    init(model: PlayerModel) {
        self.model = model
        model.presentationChanged = { [weak self] in self?.refresh() }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == HeadSession.spaceWalkerID else { return }
                MainActor.assumeIsolated { self?.refresh(spaceWalker: name == NSWorkspace.didLaunchApplicationNotification) }
            })
        }
    }

    private var macScreen: NSScreen? {
        let glasses = GlassesScreen.find()
        return NSScreen.screens.first { $0 != glasses } ?? NSScreen.main
    }

    func showControls() {
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "VR 播放器"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: ControlPanel(model: model))
        w.setContentSize(w.contentView!.fittingSize)
        if let s = macScreen { w.setFrameOrigin(NSPoint(x: s.visibleFrame.minX + 40, y: s.visibleFrame.midY - w.frame.height / 2)) }
        w.makeKeyAndOrderFront(nil)
        controlWindow = w
    }

    func isControl(_ w: NSWindow?) -> Bool { w != nil && w === controlWindow }

    func refresh(spaceWalker: Bool = HeadSession.spaceWalkerIsRunning) {
        let screen = GlassesScreen.find()
        let p = Presentation.decide(glassesSideBySide: screen.map(GlassesScreen.isSideBySide), spaceWalkerRunning: spaceWalker, wanted: model.wantsGlasses)
        model.update(glasses: screen != nil, spaceWalker: spaceWalker, presentation: p)
        if case .glasses = p, let screen {
            hide(&previewWindow)
            if glassesWindow == nil {
                let w = GlassesWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.level = .screenSaver
                w.backgroundColor = .black
                w.ignoresMouseEvents = true
                w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
                w.contentView = RenderView(model: model)
                glassesWindow = w
            }
            glassesWindow?.setFrame(screen.frame, display: true)
            glassesWindow?.orderFrontRegardless()
            if let c = controlWindow, c.screen == screen, let mac = macScreen, mac != screen { c.setFrameOrigin(mac.visibleFrame.origin) }
        } else {
            hide(&glassesWindow)
            guard previewWindow == nil else { return }
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 315), styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "VR 播放器预览"
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.contentMinSize = NSSize(width: 480, height: 135)
            w.contentView = RenderView(model: model)
            if let s = macScreen {
                w.setFrameOrigin(NSPoint(x: max(s.visibleFrame.minX, min(s.visibleFrame.minX + 520, s.visibleFrame.maxX - w.frame.width)), y: s.visibleFrame.midY - w.frame.height / 2))
            }
            w.orderFront(nil)
            previewWindow = w
        }
    }

    private func hide(_ window: inout NSWindow?) {
        window?.contentView = nil
        window?.close()
        window = nil
    }

    func shutdown() {
        hide(&glassesWindow)
        hide(&previewWindow)
    }
}
