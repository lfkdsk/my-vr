import Foundation
import simd

/// Extrapolates head orientation to the moment the frame is shown.
/// Turning speed comes from recent orientations because `HeadSession` does not publish the gyro.
public struct PosePredictor: Sendable {
    /// Longest extrapolation; beyond this overshoot looks worse than lag.
    public var limit = 0.045
    /// Span of samples used for the speed.
    public var window = 0.035
    private var samples: [(time: Double, q: simd_quatf)] = []

    public init() {}

    public mutating func reset() { samples.removeAll(keepingCapacity: true) }

    public mutating func add(_ q: simd_quatf, at time: Double) {
        if let last = samples.last {
            // A recentre or a long gap is not a movement.
            if time <= last.time || time - last.time > 0.1 || Self.rotation(from: last.q, to: q).angle > 0.35 { reset() }
        }
        samples.append((time, q))
        while samples.count > 2, time - samples[1].time >= window { samples.removeFirst() }
    }

    /// Rotation vector per second in the head's own frame.
    public var velocity: SIMD3<Float> {
        guard let a = samples.first, let b = samples.last, b.time - a.time > 0.004 else { return .zero }
        let r = Self.rotation(from: a.q, to: b.q)
        return r.axis * r.angle / Float(b.time - a.time)
    }

    public func predicted(at time: Double) -> simd_quatf {
        guard let last = samples.last else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        let w = velocity, speed = simd_length(w)
        let dt = Float(min(max(time - last.time, 0), limit))
        // Below about 1 deg/s it is mostly sensor noise: fade out so still text stays still.
        let gain = simd_smoothstep(0.01, 0.05, speed)
        let angle = speed * dt * gain
        guard angle > 1e-7 else { return last.q }
        return (last.q * simd_quatf(angle: angle, axis: w / speed)).normalized
    }

    static func rotation(from a: simd_quatf, to b: simd_quatf) -> (axis: SIMD3<Float>, angle: Float) {
        var d = a.inverse * b
        if d.real < 0 { d = simd_quatf(vector: -d.vector) }
        let s = simd_length(d.imag)
        guard s > 1e-7 else { return (SIMD3(0, 1, 0), 0) }
        return (d.imag / s, 2 * atan2(s, d.real))
    }
}
