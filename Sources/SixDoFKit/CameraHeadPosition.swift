import AVFoundation
import GlassesKit
import os
import simd

/// Head position from the Mac's camera. Pictures are analysed on this Mac and dropped at once.
///
/// `start()` turns the camera on, and the first time makes macOS ask for permission. That needs an app bundle
/// with NSCameraUsageDescription (see scripts/make-app.sh); without one, `status` says so and position stays zero.
public final class CameraHeadPosition: HeadPositionSource, @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case stopped
        /// Not running from an app bundle that explains why it wants the camera.
        case needsAppBundle
        case waitingForPermission
        case permissionDenied
        case noCamera
        case failed(String)
        /// The camera is on, but no face has been found or it was lost.
        case searching
        case tracking
    }

    public struct Diagnostics: Sendable {
        /// 0...1, from Vision. 0 when no face is being followed.
        public var confidence = 0.0
        public var framesPerSecond = 0.0
        /// Seconds from the picture being taken to its position being ready.
        public var latency = 0.0
        /// Metres from the camera to between the eyes. Only as good as the calibration.
        public var distance: Double?
        /// Whether the glasses supply head rotation. Without it, turning the head leaks into position.
        public var usesGlassesOrientation = false
        public var cameraName: String?
        public init() {}
    }

    /// For AVCaptureVideoPreviewLayer. Do not start, stop or reconfigure it.
    public let session = AVCaptureSession()

    private struct State {
        var filter = PositionFilter()
        var calibration = CameraCalibration()
        var status = Status.stopped
        var diagnostics = Diagnostics()
        var history = OrientationHistory()
        var recentEyes: [SIMD3<Double>] = []
        /// Bumped when results still being computed with old settings must be thrown away.
        var generation = 0
        var arrivals: [Double] = []
        var lastSeen = 0.0
        var wanted = false
    }

    private let state: OSAllocatedUnfairLock<State>
    private let orientation: (@Sendable () -> simd_quatf?)?
    private let defaults: UserDefaults
    private let control = DispatchQueue(label: "sixdof.control")
    private let video = DispatchQueue(label: "sixdof.video", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private lazy var receiver = Receiver { [weak self] in self?.receive($0) }
    // `control` queue only.
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    // `video` queue only.
    private let tracker = FaceTracker()
    private var trackerGeneration = 0

    /// - Parameter orientation: head to world as in `HeadSession.orientation`, nil while unknown. Called about
    ///   120 times a second from a background thread. Recentre both sources together, looking at the Mac.
    public init(orientation: (@Sendable () -> simd_quatf?)? = nil, defaults: UserDefaults = HeadSession.sharedDefaults) {
        self.orientation = orientation
        self.defaults = defaults
        var s = State()
        s.calibration = CameraCalibration(defaults)
        state = OSAllocatedUnfairLock(initialState: s)
    }

    public convenience init(head: HeadSession) {
        self.init(orientation: { [weak head] in
            guard let head, head.isTracking else { return nil }
            return head.orientation
        })
    }

    deinit {
        timer?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        let session = session
        control.async { if session.isRunning { session.stopRunning() } }
    }

    // MARK: HeadPositionSource

    public var position: SIMD3<Float> {
        let now = Self.now()
        return state.withLock { $0.filter.position(at: now) }
    }

    public var isTracking: Bool {
        let now = Self.now()
        return state.withLock { $0.filter.isTracking(at: now) }
    }

    public func recenter() {
        let now = Self.now()
        state.withLock { $0.filter.recenter(at: now) }
    }

    public func start() {
        guard Self.canAskForCamera(Bundle.main) else {
            state.withLock { $0.status = .needsAppBundle }
            return
        }
        state.withLock { $0.wanted = true; $0.status = .waitingForPermission }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            control.async {
                guard self.state.withLock({ $0.wanted }) else { return }
                if granted { self.run() } else { self.state.withLock { $0.status = .permissionDenied } }
            }
        }
    }

    public func stop() {
        state.withLock { $0.wanted = false }
        control.async { [self] in
            guard !state.withLock({ $0.wanted }) else { return }
            timer?.cancel(); timer = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            output.setSampleBufferDelegate(nil, queue: nil)
            if session.isRunning { session.stopRunning() }
            state.withLock {
                $0.status = .stopped
                $0.diagnostics = Diagnostics()
                $0.history = OrientationHistory()
                $0.arrivals = []
                $0.generation += 1
            }
        }
    }

    // MARK: Status and calibration

    public var status: Status {
        let now = Self.now()
        return state.withLock {
            guard $0.status == .searching || $0.status == .tracking else { return $0.status }
            return $0.filter.isTracking(at: now) ? .tracking : .searching
        }
    }

    public var diagnostics: Diagnostics {
        let now = Self.now()
        return state.withLock {
            var d = $0.diagnostics
            if now - $0.lastSeen > 0.4 { d.confidence = 0; d.distance = nil }
            if let last = $0.arrivals.last, now - last > 1 { d.framesPerSecond = 0 }
            return d
        }
    }

    /// Saved across launches and shared by all apps in this package. Setting it recentres.
    public var calibration: CameraCalibration {
        get { state.withLock { $0.calibration } }
        set {
            newValue.save(defaults)
            state.withLock {
                guard $0.calibration != newValue else { return }
                $0.calibration = newValue
                $0.filter.recenter()
                $0.recentEyes = []
                $0.generation += 1
            }
        }
    }

    /// Call while the wearer sits still with this many metres between the camera and the bridge of the glasses.
    /// Returns false, changing nothing, without enough recent sightings or if the result is implausible.
    @discardableResult
    public func calibrate(distance: Double) -> Bool {
        let now = Self.now()
        let eyes: SIMD3<Double>? = state.withLock {
            guard $0.recentEyes.count >= 15, now - $0.lastSeen < 0.4 else { return nil }
            return $0.recentEyes.reduce(.zero, +) / Double($0.recentEyes.count)
        }
        var c = calibration
        guard let eyes, c.fit(face: eyes, distance: distance) else { return false }
        calibration = c
        return true
    }

    // MARK: Capture

    /// Asking for the camera without a usage description makes macOS kill the process. The bundle must also be a
    /// real app: Xcode's test runner has a usage description, and tests must never reach the camera.
    static func canAskForCamera(_ bundle: Bundle) -> Bool {
        bundle.bundleURL.pathExtension == "app" && bundle.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    private static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// Built-in first, then a USB camera. Never an iPhone: that would wake the phone, and it can be anywhere.
    private static func findCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video,
                                         position: .unspecified).devices
            .filter { !$0.isContinuityCamera }
            .min { ($0.deviceType == .builtInWideAngleCamera ? 0 : 1) < ($1.deviceType == .builtInWideAngleCamera ? 0 : 1) }
    }

    private func run() {
        guard !session.isRunning else { return }
        guard let camera = Self.findCamera() else { return state.withLock { $0.status = .noCamera } }
        // Center Stage pans and zooms to keep the face centred, which hides exactly the movement being measured.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.inputs.forEach(session.removeInput)
            let input = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(input) else { return fail("camera unavailable") }
            session.addInput(input)
            if !session.outputs.contains(output) {
                guard session.canAddOutput(output) else { return fail("no video output") }
                output.alwaysDiscardsLateVideoFrames = true
                session.addOutput(output)
            }
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            if let c = output.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
        } catch { return fail(error.localizedDescription) }
        // After the preset is applied, which resets the rate. Asks for 30 fps even in dim light.
        if (try? camera.lockForConfiguration()) != nil {
            let ranges = camera.activeFormat.videoSupportedFrameRateRanges
            if let r = ranges.first(where: { (29.9 ..< 31).contains($0.maxFrameRate) }) {
                camera.activeVideoMinFrameDuration = r.minFrameDuration
                camera.activeVideoMaxFrameDuration = r.minFrameDuration
            }
            camera.unlockForConfiguration()
        }

        output.setSampleBufferDelegate(receiver, queue: video)
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] n in
            self?.fail((n.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "capture error")
        })
        session.startRunning()
        guard session.isRunning else { return fail("capture did not start") }
        state.withLock {
            $0.status = .searching
            $0.diagnostics.cameraName = camera.localizedName
        }
        guard let orientation else { return }
        let t = DispatchSource.makeTimerSource(queue: control)
        t.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self, let q = orientation() else { return }
            let now = Self.now()
            self.state.withLock { $0.history.add(simd_quatd(vector: SIMD4<Double>(q.vector)), at: now) }
        }
        t.resume()
        timer = t
    }

    private func fail(_ message: String) { state.withLock { $0.status = .failed(message) } }

    private func receive(_ sample: CMSampleBuffer) {
        guard let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        var stamp = CMSampleBufferGetPresentationTimeStamp(sample)
        if let clock = session.synchronizationClock { stamp = clock.convertTime(stamp, to: CMClockGetHostTimeClock()) }
        let arrived = Self.now()
        let captured = stamp.isNumeric && (0 ... 1).contains(arrived - stamp.seconds) ? stamp.seconds : arrived - 0.03

        let (camera, rotation, generation) = state.withLock { ($0.calibration, $0.history.orientation(at: captured), $0.generation) }
        if generation != trackerGeneration { tracker.reset(); trackerGeneration = generation }
        let seen = tracker.track(picture, camera: camera, headRotation: rotation)
        let now = Self.now()

        state.withLock {
            guard $0.generation == generation else { return }
            $0.arrivals.append(arrived)
            if $0.arrivals.count > 31 { $0.arrivals.removeFirst() }
            if let first = $0.arrivals.first, arrived > first {
                $0.diagnostics.framesPerSecond = Double($0.arrivals.count - 1) / (arrived - first)
            }
            $0.diagnostics.usesGlassesOrientation = rotation != nil
            guard let seen else { return }
            let q = rotation ?? seen.pose.rotation
            // Only the neck counts as movement: turning the head swings the face around it.
            let neck = seen.pose.eyes - q.act(FaceModel.pivotToEyes * camera.faceScale)
            let turn = 2 * acos(min(abs(q.real), 1))
            $0.filter.add(neck, turn: turn, captured: captured, now: now)
            if now - $0.lastSeen > 1 { $0.recentEyes = [] }
            $0.recentEyes.append(seen.pose.eyes)
            if $0.recentEyes.count > 30 { $0.recentEyes.removeFirst() }
            $0.lastSeen = now
            $0.diagnostics.confidence = seen.confidence
            $0.diagnostics.latency = now - captured
            $0.diagnostics.distance = simd_length(seen.pose.eyes)
        }
    }

    private final class Receiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        let handler: (CMSampleBuffer) -> Void
        init(_ handler: @escaping (CMSampleBuffer) -> Void) { self.handler = handler }
        func captureOutput(_ o: AVCaptureOutput, didOutput sample: CMSampleBuffer, from c: AVCaptureConnection) { handler(sample) }
    }
}

extension CameraCalibration {
    private static let fovKey = "sixdof.fov", scaleKey = "sixdof.faceScale", tiltKey = "sixdof.tilt"

    init(_ d: UserDefaults) {
        self.init()
        func read(_ key: String, _ range: ClosedRange<Double>) -> Double? {
            (d.object(forKey: key) as? Double).flatMap { range.contains($0) ? $0 : nil }
        }
        horizontalFOV = read(Self.fovKey, Self.fovRange) ?? horizontalFOV
        faceScale = read(Self.scaleKey, 0.7 ... 1.4) ?? faceScale
        tilt = read(Self.tiltKey, -45 ... 45) ?? tilt
    }

    func save(_ d: UserDefaults) {
        d.set(horizontalFOV, forKey: Self.fovKey)
        d.set(faceScale, forKey: Self.scaleKey)
        d.set(tilt, forKey: Self.tiltKey)
    }
}
