import AppKit
import StereoKit
import simd

/// Where the picture goes.
public enum OutputPlan: Equatable, Sendable {
    case paused
    /// An ordinary window on the Mac's own display.
    case preview(stereo: Bool)
    case glasses(sideBySide: Bool)

    /// `glassesSideBySide` is nil without glasses.
    public static func decide(glassesSideBySide: Bool?, spaceWalkerRunning: Bool, paused: Bool, previewStereo: Bool) -> OutputPlan {
        if let sbs = glassesSideBySide, !spaceWalkerRunning { return paused ? .paused : .glasses(sideBySide: sbs) }
        return .preview(stereo: previewStereo)
    }
}

/// Mouse look in the preview, read by the render thread.
final class LookOffset: @unchecked Sendable {
    private let lock = NSLock()
    private var yaw: Float = 0, pitch: Float = 0
    func turn(_ dx: Float, _ dy: Float) { lock.withLock { yaw += dx; pitch = min(max(pitch + dy, -1.4), 1.4) } }
    func reset() { lock.withLock { yaw = 0; pitch = 0 } }
    var rotation: simd_quatf {
        lock.withLock { simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)) }
    }
}

final class MetalView: NSView {
    var onResize: ((CGSize) -> Void)?
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?

    init(layer: CALayer) {
        super.init(frame: .zero)
        self.layer = layer
        wantsLayer = true
        layer.contentsGravity = .resizeAspect
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); sizeChanged() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); sizeChanged() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sizeChanged() }
    private func sizeChanged() {
        guard let window else { return }
        layer?.contentsScale = window.backingScaleFactor
        onResize?(convertToBacking(bounds).size)
    }
    override func mouseDragged(with e: NSEvent) { onDrag?(e.deltaX, e.deltaY) }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { onDoubleClick?() } }
}

@MainActor final class OutputController {
    private(set) var plan: OutputPlan?
    private var frame = NSRect.zero
    private var window: NSWindow?
    private(set) var loop: RenderLoop?
    private let renderer: DeskRenderer
    private let head: HeadInput
    private let look = LookOffset()
    var scene = DeskScene() { didSet { loop?.set(scene: scene) } }
    var extraPrediction = 0.008 { didSet { loop?.set(extraPrediction: extraPrediction) } }
    var onGaze: ((UUID?) -> Void)?
    var onStats: ((FrameStats) -> Void)?

    init(renderer: DeskRenderer, head: HeadInput) { self.renderer = renderer; self.head = head }

    func recentered() { look.reset(); loop?.resetPrediction() }

    /// Rebuilds the window only when something relevant changed.
    func apply(_ new: OutputPlan) {
        let glasses = GlassesScreen.find()
        var target = NSRect.zero
        if case .glasses = new {
            guard let glasses else { return apply(.preview(stereo: false)) }
            target = glasses.frame
        }
        guard new != plan || target != frame else { return }
        close()
        plan = new; frame = target
        switch new {
        case .paused: break
        case .preview(let stereo): openPreview(stereo: stereo, avoiding: glasses)
        case .glasses(let sbs): openGlasses(target, sideBySide: sbs)
        }
    }

    func close() {
        loop?.stop(); loop = nil
        window?.orderOut(nil); window = nil
        plan = nil
        onGaze?(nil)
    }

    private func makeLoop(sideBySide: Bool, mouseLook: Bool) -> (RenderLoop, MetalView) {
        let look = look, head = head
        let loop = RenderLoop(renderer: renderer, head: mouseLook
            ? HeadInput(orientation: { (look.rotation * head.orientation()).normalized }, position: head.position) : head)
        loop.set(scene: scene)
        loop.set(sideBySide: sideBySide)
        loop.set(extraPrediction: extraPrediction)
        loop.onGaze = { [weak self, weak loop] id in if let loop, self?.loop === loop { self?.onGaze?(id) } }
        loop.onStats = { [weak self, weak loop] s in if let loop, self?.loop === loop { self?.onStats?(s) } }
        let view = MetalView(layer: loop.layer)
        view.onResize = { [weak loop] in loop?.set(drawableSize: $0) }
        return (loop, view)
    }

    private func openGlasses(_ rect: NSRect, sideBySide: Bool) {
        let (loop, view) = makeLoop(sideBySide: sideBySide, mouseLook: false)
        let w = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.backgroundColor = .black
        w.contentView = view
        show(w, loop)
        w.setFrame(rect, display: true)
    }

    private func openPreview(stereo: Bool, avoiding glasses: NSScreen?) {
        guard let screen = NSScreen.screens.first(where: { $0 != glasses }) else { return }
        let (loop, view) = makeLoop(sideBySide: stereo, mouseLook: true)
        view.onDrag = { [look] dx, dy in look.turn(Float(dx) * 0.0025, Float(dy) * 0.0025) }
        view.onDoubleClick = { [look] in look.reset() }
        let aspect = stereo ? CGSize(width: 32, height: 9) : CGSize(width: 16, height: 9)
        let width = min(screen.visibleFrame.width * 0.6, stereo ? 1280 : 960)
        let size = CGSize(width: width, height: width * aspect.height / aspect.width)
        let v = screen.visibleFrame
        let w = NSWindow(contentRect: NSRect(x: v.maxX - size.width - 24, y: v.minY + 24, width: size.width, height: size.height),
                         styleMask: [.titled, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "预览（拖动可环顾，双击回正）"
        w.contentAspectRatio = aspect
        w.contentMinSize = CGSize(width: 480, height: 480 * aspect.height / aspect.width)
        w.contentView = view
        show(w, loop)
    }

    private func show(_ w: NSWindow, _ loop: RenderLoop) {
        w.isReleasedWhenClosed = false
        w.sharingType = .none
        w.animationBehavior = .none
        window = w
        self.loop = loop
        // Never takes the keyboard away from the application in use.
        w.orderFrontRegardless()
        loop.start()
    }
}
