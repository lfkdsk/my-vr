import Foundation
import simd

/// Head angles in degrees relative to the last recentre.
public struct HeadAngles: Equatable, Sendable {
    /// Positive to the left.
    public var yaw: Float
    /// Positive upwards.
    public var pitch: Float
    /// Positive when the head leans to the right shoulder.
    public var roll: Float
    public init(yaw: Float = 0, pitch: Float = 0, roll: Float = 0) {
        self.yaw = yaw; self.pitch = pitch; self.roll = roll
    }
}

/// Fuses gyro and accelerometer on the Mac, for when another app has only the raw stream on.
///
/// World frame: +y up, -z forward at the last recentre, +x right. There is no magnetometer,
/// so yaw drifts slowly; pitch and roll are held by gravity.
public struct HeadTracker: Sendable {
    /// +1 if the sensor's +x points to the wearer's right, -1 if to the left.
    public var lateralSign: Float
    public var gravityGain: Float = 0.5
    public private(set) var gyroBias = SIMD3<Float>.zero
    public private(set) var isReady = false

    /// Sensor to world.
    private var q = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var sensorToHead = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var yawZero: Float = 0
    private var stillTime: Float = 0
    private var stillMean = SIMD3<Float>.zero

    public init(lateralSign: Float = 1) { self.lateralSign = lateralSign }

    public mutating func update(_ s: RawSample, dt: Float) { update(gyro: s.gyro, accel: s.accel, dt: dt) }

    public mutating func update(gyro: SIMD3<Float>, accel: SIMD3<Float>, dt rawDT: Float) {
        let g = simd_length(accel)
        guard g > 0.1 else { return }
        let up = accel / g
        if !isReady {
            q = simd_quatf(from: up, to: SIMD3(0, 1, 0))
            isReady = true
            recenter()
            return
        }
        let dt = min(max(rawDT, 0), 0.05)
        learnBias(gyro, accelMagnitude: g, dt: dt)
        var w = gyro - gyroBias
        if abs(g - 1) < 0.15 {
            let predictedUp = q.inverse.act(SIMD3(0, 1, 0))
            w += gravityGain * simd_cross(up, predictedUp)
        }
        let angle = simd_length(w) * dt
        if angle > 1e-9 { q = (q * simd_quatf(angle: angle, axis: simd_normalize(w))).normalized }
    }

    /// Makes the current direction and tilt the new zero. Call while looking straight ahead.
    public mutating func recenter() {
        let up = q.inverse.act(SIMD3(0, 1, 0))
        var right = SIMD3<Float>(lateralSign, 0, 0)
        right -= simd_dot(right, up) * up
        guard simd_length(right) > 0.1 else { return }
        right = simd_normalize(right)
        let back = simd_cross(right, up)
        sensorToHead = simd_quatf(simd_float3x3(columns: (right, up, back))).inverse
        yawZero = 0
        yawZero = Self.yaw(of: levelOrientation)
    }

    private var levelOrientation: simd_quatf { (q * sensorToHead.inverse).normalized }

    /// Head to world: identity right after `recenter()`.
    public var orientation: simd_quatf {
        (simd_quatf(angle: -yawZero, axis: SIMD3(0, 1, 0)) * levelOrientation).normalized
    }

    public var angles: HeadAngles {
        let o = orientation
        let f = o.act(SIMD3(0, 0, -1)), r = o.act(SIMD3(1, 0, 0)), u = o.act(SIMD3(0, 1, 0))
        let deg = 180 / Float.pi
        return HeadAngles(yaw: Self.yaw(of: o) * deg,
                          pitch: asin(min(max(f.y, -1), 1)) * deg,
                          roll: atan2(-r.y, u.y) * deg)
    }

    private static func yaw(of o: simd_quatf) -> Float {
        let f = o.act(SIMD3(0, 0, -1))
        return atan2(-f.x, -f.z)
    }

    private mutating func learnBias(_ gyro: SIMD3<Float>, accelMagnitude g: Float, dt: Float) {
        if simd_length(gyro - stillMean) < 0.02, simd_length(gyro) < 0.06, abs(g - 1) < 0.05 {
            stillTime += dt
            stillMean += (gyro - stillMean) * min(1, dt * 4)
            if stillTime > 1 { gyroBias += (stillMean - gyroBias) * min(1, dt) }
        } else {
            stillTime = 0
            stillMean = gyro
        }
    }
}
