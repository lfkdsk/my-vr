import Foundation

public enum HeadGesture: Sendable, Equatable { case nodTwice, shakeTwice }

/// Finds four quick alternating swings on one axis while the other stays comparatively quiet.
public struct GestureDetector: Sendable {
    public struct Config: Sendable {
        public var minSwing = 7.0
        public var maxSwing = 50.0
        public var maxSwingTime = 0.6
        /// Longest pause at a turning point; looking somewhere and back pauses longer.
        public var maxPause = 0.3
        public var maxTotal = 2.0
        /// Largest movement on the other axis, as a share of the mean swing.
        public var crossRatio = 0.6
        public var cooldown = 1.5
        public init() {}
    }

    private let config: Config
    private var pitch: SwingTrack
    private var yaw: SwingTrack
    private var history: [(time: Double, pitch: Double, yaw: Double)] = []
    private var unwrapped = 0.0
    private var lastYaw: Double?
    private var quietUntil = -Double.infinity

    public init(config: Config = Config()) {
        self.config = config
        pitch = SwingTrack(reversal: config.minSwing * 0.6)
        yaw = pitch
    }

    public mutating func reset() {
        let q = quietUntil
        self = GestureDetector(config: config)
        quietUntil = q
    }

    public mutating func step(time: Double, angles: HeadAngles) -> HeadGesture? {
        if let last = history.last, time - last.time > 0.3 || time < last.time || time < quietUntil { reset() }
        let y = Double(angles.yaw), p = Double(angles.pitch)
        unwrapped += ScreenAngle.wrap(y - (lastYaw ?? y))
        lastYaw = y
        history.append((time, p, unwrapped))
        history.removeAll { time - $0.time > config.maxTotal }
        pitch.add(p, at: time)
        yaw.add(unwrapped, at: time)
        guard time >= quietUntil else { return nil }

        let found: HeadGesture?
        if matches(pitch, at: time, cross: \.yaw) { found = .nodTwice }
        else if matches(yaw, at: time, cross: \.pitch) { found = .shakeTwice }
        else { found = nil }
        if found != nil {
            reset()
            quietUntil = time + config.cooldown
        }
        return found
    }

    private func matches(_ track: SwingTrack, at time: Double,
                         cross: KeyPath<(time: Double, pitch: Double, yaw: Double), Double>) -> Bool {
        let p = track.turns.suffix(5).map { $0 }
        guard p.count == 5, time - p[0].last <= config.maxTotal else { return false }
        var sum = 0.0
        for i in 1...4 {
            let size = abs(p[i].value - p[i - 1].value)
            guard size >= config.minSwing, size <= config.maxSwing,
                  p[i].first - p[i - 1].last <= config.maxSwingTime else { return false }
            if i < 4, p[i].last - p[i].first > config.maxPause { return false }
            sum += size
        }
        let others = history.filter { $0.time >= p[0].last }.map { $0[keyPath: cross] }
        guard let lo = others.min(), let hi = others.max() else { return false }
        return hi - lo <= config.crossRatio * sum / 4
    }
}

/// Reduces a signal to its turning points, ignoring wobble smaller than `reversal`.
struct SwingTrack: Sendable {
    struct Turn: Sendable {
        var value: Double
        /// First and last time the signal was close to `value`.
        var first: Double
        var last: Double
        fileprivate var firstValue: Double
        init(_ v: Double, at t: Double) { value = v; firstValue = v; first = t; last = t }
    }

    private static let near = 1.5
    private static let linger = 0.5
    private let reversal: Double
    /// 0 while at rest at a single point.
    private var direction = 0.0
    /// The last element is the extreme of the swing still under way.
    private(set) var turns: [Turn] = []

    init(reversal: Double) { self.reversal = reversal }

    mutating func add(_ v: Double, at t: Double) {
        guard var top = turns.last else { turns = [Turn(v, at: t)]; return }
        let delta = v - top.value
        if direction != 0, delta * direction > 0 {
            top.value = v
            top.last = t
            if abs(v - top.firstValue) > Self.near { top.first = t; top.firstValue = v }
            turns[turns.count - 1] = top
        } else if abs(delta) >= reversal {
            direction = delta > 0 ? 1 : -1
            turns.append(Turn(v, at: t))
            if turns.count > 6 { turns.removeFirst() }
        } else if abs(delta) < Self.near {
            top.last = t
            // Slow drift at rest must not add up to a swing.
            if direction == 0 { top.value += delta * 0.05 }
            turns[turns.count - 1] = top
        } else if t - top.last > Self.linger {
            direction = 0
            turns = [Turn(v, at: t)]
        }
    }
}
