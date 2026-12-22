import Foundation
import simd

/// Turns noisy, late, irregular camera positions into a smooth position that can be read at any time.
/// All times are seconds on one monotonic clock supplied by the caller.
struct PositionFilter: Sendable {
    struct Axis: Sendable {
        /// Hz. Lower is steadier and slower when the head is still.
        var minCutoff: Double
        /// Hz per m/s. Higher follows fast movement more closely.
        var beta: Double
        /// Hz, for the speed estimate.
        var speedCutoff: Double
        /// m/s. Slower apparent movement is treated as noise and not extrapolated.
        var speedFloor: Double
    }

    struct Tuning: Sendable {
        var lateral = Axis(minCutoff: 0.8, beta: 25, speedCutoff: 2, speedFloor: 0.04)
        /// Distance comes from apparent face size, which is many times noisier than sideways position.
        var depth = Axis(minCutoff: 0.5, beta: 4, speedCutoff: 0.5, speedFloor: 0.1)
        /// The most the output runs ahead of the last picture, seconds.
        var maxLead = 0.12
        /// Smooths the step when a new picture corrects the prediction.
        var correctionTime = 0.04
        /// After the last sighting: stay put, then drift to the recentred position.
        var hold = 0.4
        var ease = 1.5
        /// Time constant for coming back after a loss.
        var returnTime = 0.3
        /// A bigger jump than this between pictures is ignored unless it persists.
        var jump = 0.25
        var jumpPersistence = 5
        var originSamples = 10
        var lower = SIMD3(-0.5, -0.35, -0.45)
        var upper = SIMD3(0.5, 0.35, 0.6)
        /// Radians. Beyond about this much head turn, distance readings are mostly error and change slowly.
        var depthTrustAngle = 0.4
        init() {}
    }

    let tuning: Tuning
    private var origin: SIMD3<Double>?
    private var originSum = SIMD3<Double>.zero
    private var originCount = 0

    private var smooth = SIMD3<Double>.zero
    private var raw = SIMD3<Double>.zero
    private var speed = SIMD3<Double>.zero
    private var lag = SIMD3<Double>.zero
    private var captured: Double?
    private var jumps = 0

    /// Offsets that fade out, so the output stays continuous when a picture arrives or tracking returns.
    private var correction = SIMD3<Double>.zero, corrected = 0.0
    private var comeback = SIMD3<Double>.zero, returned = 0.0

    init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    func isTracking(at now: Double) -> Bool {
        guard origin != nil, let captured else { return false }
        return now - captured < tuning.hold
    }

    mutating func recenter() { self = PositionFilter(tuning: tuning) }

    /// Makes the current position zero without waiting for new pictures when tracking is good.
    mutating func recenter(at now: Double) {
        let here = smooth, tracking = isTracking(at: now), time = captured
        recenter()
        guard tracking else { return }
        origin = here; smooth = here; raw = here; captured = time
    }

    /// `turn`: how far the head is turned away from the camera, radians.
    mutating func add(_ p: SIMD3<Double>, turn: Double = 0, captured t: Double, now: Double) {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return }
        if let captured, t <= captured { return }
        guard origin != nil else {
            // A gap means the head may have moved since the first samples.
            if let captured, t - captured > tuning.hold { originSum = .zero; originCount = 0 }
            originSum += p; originCount += 1; captured = t
            if originCount >= tuning.originSamples {
                origin = originSum / Double(originCount)
                smooth = origin!; raw = p
            }
            return
        }
        let fresh = isTracking(at: t)
        if fresh, simd_distance(p, raw) > tuning.jump {
            jumps += 1
            if jumps < tuning.jumpPersistence { return }
        }
        let restart = !fresh || jumps > 0 && simd_distance(p, raw) > tuning.jump
        jumps = 0
        if restart {
            let before = value(at: now)
            smooth = p; raw = p; speed = .zero; lag = .zero; captured = t
            correction = .zero; comeback = .zero
            comeback = before - value(at: now); returned = now
            return
        }
        let before = target(at: now) + fading(correction, since: corrected, over: tuning.correctionTime, at: now)
        let dt = max(t - captured!, 0.001)
        let trust = 1 / (1 + pow(turn / tuning.depthTrustAngle, 4))
        for k in 0 ..< 3 {
            let a = k == 2 ? tuning.depth : tuning.lateral
            let scale = k == 2 ? trust : 1
            speed[k] += Self.gain(a.speedCutoff * scale, dt) * ((p[k] - raw[k]) / dt - speed[k])
            let cutoff = (a.minCutoff + a.beta * abs(speed[k])) * scale
            smooth[k] += Self.gain(cutoff, dt) * (p[k] - smooth[k])
            lag[k] = 1 / (2 * .pi * cutoff)
        }
        raw = p; captured = t
        correction = before - target(at: now); corrected = now
    }

    func position(at now: Double) -> SIMD3<Float> {
        SIMD3<Float>(simd_clamp(value(at: now), tuning.lower, tuning.upper))
    }

    private func value(at now: Double) -> SIMD3<Double> {
        target(at: now)
            + fading(correction, since: corrected, over: tuning.correctionTime, at: now)
            + fading(comeback, since: returned, over: tuning.returnTime, at: now)
    }

    /// Where the head should be now: filtered, moved ahead by its speed, and eased to zero once lost.
    private func target(at now: Double) -> SIMD3<Double> {
        guard let origin, let captured else { return .zero }
        let age = max(now - captured, 0)
        var p = smooth - origin
        for k in 0 ..< 3 {
            let floor = k == 2 ? tuning.depth.speedFloor : tuning.lateral.speedFloor
            let v = speed[k] - min(max(speed[k], -floor), floor)
            // Levels off, so a lost face does not carry the view away.
            p[k] += v * tuning.maxLead * (1 - exp(-(age + min(lag[k], 0.05)) / tuning.maxLead))
        }
        let x = min(max((age - tuning.hold) / tuning.ease, 0), 1)
        return p * (1 - x * x * (3 - 2 * x))
    }

    private func fading(_ v: SIMD3<Double>, since t: Double, over tau: Double, at now: Double) -> SIMD3<Double> {
        v * exp(-max(now - t, 0) / tau)
    }

    private static func gain(_ cutoff: Double, _ dt: Double) -> Double { 1 - exp(-2 * .pi * cutoff * dt) }
}

/// Recent head orientations, so a picture is paired with the orientation from when it was taken.
struct OrientationHistory: Sendable {
    private var samples: [(time: Double, q: simd_quatd)] = []
    private let span = 0.5

    mutating func add(_ q: simd_quatd, at t: Double) {
        if let last = samples.last, t <= last.time { return }
        samples.append((t, q))
        if let keep = samples.firstIndex(where: { $0.time >= t - span }), keep > 0 { samples.removeFirst(keep) }
    }

    /// nil when there is nothing within 50 ms.
    func orientation(at t: Double) -> simd_quatd? {
        guard let after = samples.firstIndex(where: { $0.time >= t }) else {
            guard let last = samples.last, t - last.time < 0.05 else { return nil }
            return last.q
        }
        let b = samples[after]
        guard after > 0 else { return b.time - t < 0.05 ? b.q : nil }
        let a = samples[after - 1]
        guard b.time - a.time < 0.1 else { return nil }
        return simd_slerp(a.q, b.q, (t - a.time) / (b.time - a.time))
    }
}
