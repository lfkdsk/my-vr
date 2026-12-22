import AppKit
import simd

/// The usual entry point: tracked head pose plus wear status, alongside SpaceWalker or without it.
/// The callbacks run on the main queue; `orientation` and `angles` can be read from any thread.
public final class HeadSession: @unchecked Sendable {
    public struct State: Sendable {
        public var connected = false
        /// nil until the glasses have answered.
        public var worn: Bool?
        public init(connected: Bool = false, worn: Bool? = nil) {
            self.connected = connected; self.worn = worn
        }
    }

    public static let spaceWalkerID = "com.viture.spacewalker"
    /// Shared by all apps in this package: +1 or -1, see `HeadTracker.lateralSign`.
    public static let lateralSignKey = "lateralSign"
    public static let sharedDefaults = UserDefaults(suiteName: "my-vr.shared")!

    public var onState: ((State) -> Void)?
    /// About 60 times a second while data arrives.
    public var onAngles: ((HeadAngles) -> Void)?

    private let lock = NSLock()
    private var tracker: HeadTracker
    private var state = State()
    private var glasses: Glasses!
    private var lastSample: UInt64 = 0
    private var lastAngles: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var startedStream = false

    public init() {
        let saved = Self.sharedDefaults.object(forKey: Self.lateralSignKey) as? Double ?? 1
        tracker = HeadTracker(lateralSign: saved < 0 ? -1 : 1)
        glasses = Glasses { [unowned self] in handle($0) }
    }

    public var orientation: simd_quatf { lock.withLock { tracker.orientation } }
    public var angles: HeadAngles { lock.withLock { tracker.angles } }
    public var isTracking: Bool {
        lock.withLock { tracker.isReady && DispatchTime.now().uptimeNanoseconds - lastSample < 500_000_000 }
    }

    public func recenter() { lock.withLock { tracker.recenter() } }

    public func setLateralSign(_ sign: Float) {
        Self.sharedDefaults.set(Double(sign), forKey: Self.lateralSignKey)
        lock.withLock { tracker.lateralSign = sign; tracker.recenter() }
    }

    public func start() {
        glasses.start()
        let t = DispatchSource.makeTimerSource(queue: glasses.queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1)
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    public func stop() {
        glasses.queue.sync {
            timer?.cancel(); timer = nil
            if startedStream, !Self.spaceWalkerIsRunning { glasses.setStream(.off) }
            startedStream = false
        }
        glasses.stop()
    }

    public static var spaceWalkerIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: spaceWalkerID).isEmpty
    }

    private func poll() {
        guard state.connected else { return }
        glasses.query(MessageID.wearStatus)
        // Turn the stream on only when nobody else owns it and nothing is arriving.
        if !isTracking, !Self.spaceWalkerIsRunning {
            startedStream = glasses.setStream(.raw, rate: .hz240) == kIOReturnSuccess
        }
    }

    private func handle(_ event: GlassesEvent) {
        switch event {
        case .connected: state = State(connected: true); publish()
        case .disconnected: state = State(); startedStream = false; publish()
        case .raw(let r):
            let now = DispatchTime.now().uptimeNanoseconds
            let a: HeadAngles = lock.withLock {
                tracker.update(r, dt: lastSample == 0 ? 0 : Float(now - lastSample) / 1e9)
                lastSample = now
                return tracker.angles
            }
            if now - lastAngles > 16_000_000 {
                lastAngles = now
                DispatchQueue.main.async { [weak self] in self?.onAngles?(a) }
            }
        case .message(let f) where f.id == MessageID.wearStatus + MessageID.replyOffset && f.payload.count >= 2 && f.payload[0] == 0:
            let worn = f.payload[1] != 0
            if state.worn != worn { state.worn = worn; publish() }
        case .pose, .message: break
        }
    }

    private func publish() {
        let s = state
        DispatchQueue.main.async { [weak self] in self?.onState?(s) }
    }
}
