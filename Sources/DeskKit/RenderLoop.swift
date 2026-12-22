import AppKit
import Metal
import QuartzCore
import SixDoFKit
import simd

/// What the render thread needs to know about the head. Must be callable from any thread.
public struct HeadInput {
    public var orientation: () -> simd_quatf
    public var position: () -> SIMD3<Float>
    public init(orientation: @escaping () -> simd_quatf, position: @escaping () -> SIMD3<Float> = { .zero }) {
        self.orientation = orientation; self.position = position
    }
}

public struct FrameStats: Equatable, Sendable {
    public var fps = 0.0
    /// 95th percentiles over the last second, in milliseconds.
    public var cpu = 0.0
    public var gpu = 0.0
}

/// Draws the scene into a CAMetalLayer on its own thread, in step with whichever display shows the layer.
public final class RenderLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    public let layer: CAMetalLayer
    /// Both run on the main queue.
    public var onGaze: ((UUID?) -> Void)?
    public var onStats: ((FrameStats) -> Void)?

    private let renderer: DeskRenderer
    private let head: HeadInput
    private let lock = NSLock()
    // Guarded by `lock`.
    private var scene = DeskScene()
    private var sideBySide = false
    private var extraPrediction = 0.008
    private var pendingSize: CGSize?
    private var pendingReset = false
    private var gpuTimes: [Double] = []
    private var stopped = false
    private var runLoop: CFRunLoop?
    // Render thread only.
    private var predictor = PosePredictor()
    private var dwell = GazeDwell()
    private var picked: UUID?
    private var highlights: [UUID: Float] = [:]
    private var lastFrame = 0.0
    private var statsStart = 0.0
    private var cpuTimes: [Double] = []

    public init(renderer: DeskRenderer, head: HeadInput) {
        self.renderer = renderer; self.head = head
        layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = DeskRenderer.pixelFormat
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        super.init()
    }

    public func set(scene: DeskScene) { lock.withLock { self.scene = scene } }
    public func set(sideBySide: Bool) { lock.withLock { self.sideBySide = sideBySide } }
    public func set(extraPrediction seconds: Double) { lock.withLock { extraPrediction = seconds } }
    public func set(drawableSize: CGSize) {
        guard drawableSize.width >= 2, drawableSize.height >= 2 else { return }
        lock.withLock { pendingSize = drawableSize }
    }
    /// Call after a recentre so the jump is not taken for a movement.
    public func resetPrediction() { lock.withLock { pendingReset = true } }

    /// The layer must already be in a window that is on screen.
    public func start() {
        if let size = lock.withLock({ pendingSize }) { layer.drawableSize = size }
        let thread = Thread { [self] in
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.delegate = self
            link.preferredFrameLatency = 1
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .current, forMode: .default)
            let go = lock.withLock { () -> Bool in runLoop = CFRunLoopGetCurrent(); return !stopped }
            while go, !lock.withLock({ stopped }) {
                autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25)) }
            }
            link.invalidate()
        }
        thread.name = "desk-render"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() {
        let loop = lock.withLock { () -> CFRunLoop? in stopped = true; return runLoop }
        if let loop { CFRunLoopStop(loop) }
    }

    public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let start = CACurrentMediaTime()
        let (scene, sideBySide, extra, size, reset, stopped) = lock.withLock {
            defer { pendingSize = nil; pendingReset = false }
            return (self.scene, self.sideBySide, extraPrediction, pendingSize, pendingReset, self.stopped)
        }
        guard !stopped else { return }
        if let size, layer.drawableSize != size { layer.drawableSize = size }
        if reset { predictor.reset() }

        predictor.add(head.orientation(), at: start)
        let view = ViewState(position: head.position(),
                             orientation: predictor.predicted(at: update.targetPresentationTimestamp + extra),
                             sideBySide: sideBySide)
        let target = updateGaze(scene, view, at: start)

        guard let commands = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(scene, target, into: update.drawable.texture, commands: commands)
        commands.present(update.drawable)
        commands.addCompletedHandler { [weak self] c in
            let t = (c.gpuEndTime - c.gpuStartTime) * 1000
            self?.lock.withLock { self?.gpuTimes.append(t) }
        }
        commands.commit()
        record(start: start)
    }

    private func updateGaze(_ scene: DeskScene, _ view: ViewState, at now: Double) -> ViewState {
        var view = view
        let hit = GazePicker.pick(Ray(position: view.position, orientation: view.orientation),
                                  panels: scene.panels.map { ($0.id, $0.geometry) }, sticky: dwell.current)
        let current = dwell.update(hit, at: now)
        if current != picked {
            picked = current
            DispatchQueue.main.async { [weak self] in self?.onGaze?(current) }
        }
        let step = Float(1 - exp(-min(max(now - lastFrame, 0), 0.1) / 0.06))
        lastFrame = now
        var next: [UUID: Float] = [:]
        for p in scene.panels {
            let old = highlights[p.id] ?? 0
            next[p.id] = old + ((p.id == current ? 1 : 0) - old) * step
        }
        highlights = next
        view.highlights = next
        return view
    }

    private func record(start: Double) {
        let now = CACurrentMediaTime()
        cpuTimes.append((now - start) * 1000)
        guard now - statsStart >= 1 else { return }
        let gpu = lock.withLock { defer { gpuTimes.removeAll(keepingCapacity: true) }; return gpuTimes }
        let s = FrameStats(fps: Double(cpuTimes.count) / (now - statsStart),
                           cpu: DeskBenchmark.Result.percentile(cpuTimes, 0.95), gpu: DeskBenchmark.Result.percentile(gpu, 0.95))
        let first = statsStart == 0
        statsStart = now
        cpuTimes.removeAll(keepingCapacity: true)
        if !first { DispatchQueue.main.async { [weak self] in self?.onStats?(s) } }
    }
}
