import Foundation
import simd

// Frames. World: +x the wearer's right, +y up, +z away from the Mac, origin at the camera, metres.
// Head: the same axes when the head looks straight at the Mac (so it looks along -z), origin between the eyes.
// Image: origin at the picture centre, +x right and +y up in an UNMIRRORED picture, in units of picture width.
// The camera faces the wearer, so the wearer's right is on the picture's left.

/// What the user can calibrate.
public struct CameraCalibration: Equatable, Sendable {
    /// macOS does not report the camera's field of view, so 70 degrees is an assumption until calibrated.
    public var horizontalFOV: Double = 70
    /// The wearer's face relative to the average adult face. Scales every axis.
    public var faceScale: Double = 1
    /// Degrees the camera looks up from horizontal, about how far the laptop lid leans back past vertical.
    public var tilt: Double = 10

    public static let fovRange = 40.0 ... 120.0
    public init() {}

    var focal: Double { 0.5 / tan(horizontalFOV * .pi / 360) }

    /// nil when the point is behind the camera.
    func project(_ p: SIMD3<Double>) -> SIMD2<Double>? {
        let a = tilt * .pi / 180
        let depth = p.y * sin(a) + p.z * cos(a)
        guard depth > 0.05 else { return nil }
        return SIMD2(-p.x, p.y * cos(a) - p.z * sin(a)) * (focal / depth)
    }

    /// World direction through an image point, with unit depth along the camera axis.
    func ray(_ i: SIMD2<Double>) -> SIMD3<Double> {
        let a = tilt * .pi / 180, x = -i.x / focal, y = i.y / focal
        return SIMD3(x, y * cos(a) + sin(a), cos(a) - y * sin(a))
    }

    /// Makes an observed face position land `distance` metres from the camera.
    /// Only the field of view changes: sideways scale depends on face size alone.
    mutating func fit(face: SIMD3<Double>, distance: Double) -> Bool {
        let lateral = face.x * face.x + face.y * face.y
        guard face.z > 0.05, distance * distance > lateral else { return false }
        let f = focal * (distance * distance - lateral).squareRoot() / face.z
        let fov = atan(0.5 / f) * 360 / .pi
        guard Self.fovRange.contains(fov) else { return false }
        horizontalFOV = fov
        return true
    }
}

/// Facial features seen in one picture.
struct FaceMeasurement: Sendable {
    /// Points on the head paired with where they appear in the image, in image units.
    var points: [(model: FaceModel.Point, image: SIMD2<Double>)]
    /// Width of a face-sized box around them, for the noise scale.
    var width: Double
    var confidence: Double
}

enum FaceModel {
    struct Point: Sendable {
        var position: SIMD3<Double>
        /// Relative trust. Low for the jaw and lower lip, which move while talking.
        var weight: Double
        init(_ xMM: Double, _ yMM: Double, forward: Double, weight: Double = 1) {
            position = SIMD3(xMM, yMM, -forward) / 1000
            self.weight = weight
        }
    }

    /// From the neck pivot to the point between the eyes, head frame, metres.
    static let pivotToEyes = SIMD3<Double>(0, 0.12, -0.105)

    // Average adult proportions, in the order of Vision's 76-point constellation (revision 3).
    // Only features below the glasses. Vision guesses the eyes behind dark lenses, so they are left out.
    static let nose: [Point] = [
        .init(0, -7, forward: 6, weight: 0.5),
        .init(16, -24, forward: 0), .init(16, -38, forward: 1), .init(8, -39, forward: 6),
        .init(0, -40, forward: 9), .init(-8, -39, forward: 6), .init(-16, -38, forward: 1), .init(-16, -24, forward: 0),
    ]
    /// The last two points repeat the nostrils.
    static let noseCrest: [Point] = [
        .init(0, 4, forward: 3, weight: 0), .init(0, -7, forward: 6, weight: 0),
        .init(0, -19, forward: 14), .init(0, -31, forward: 20, weight: 2),
        .init(12, -32, forward: 9, weight: 0.5), .init(-12, -32, forward: 9, weight: 0.5),
    ]
    static let outerLips: [Point] = [
        .init(21, -54, forward: 1), .init(14, -51, forward: 5), .init(7, -49, forward: 7), .init(0, -50, forward: 7),
        .init(-7, -49, forward: 7), .init(-14, -51, forward: 5), .init(-21, -54, forward: 1), .init(-25, -58, forward: -3),
        .init(-17, -65, forward: 1, weight: 0.4), .init(-9, -70, forward: 5, weight: 0.4), .init(0, -71, forward: 6, weight: 0.4),
        .init(9, -70, forward: 5, weight: 0.4), .init(17, -65, forward: 1, weight: 0.4), .init(25, -58, forward: -3),
    ]
}

struct FacePose: Sendable {
    /// Between the eyes, world frame.
    var eyes: SIMD3<Double>
    /// Head to world.
    var rotation: simd_quatd
    /// RMS image error as a fraction of the face width.
    var residual: Double
}

enum FaceSolver {
    /// Landmark error as a fraction of the face width, including where this face differs from the average one.
    static let pointNoise = 0.015

    /// Radians. Landmark noise alone leaves rotation poorly known, so it is held near a prior.
    struct RotationPrior {
        var rotation: simd_quatd
        var sigma: SIMD3<Double>
    }

    /// Fits the face model to the observed points: least squares on image error, resistant to a few bad points.
    static func solve(_ m: FaceMeasurement, camera: CameraCalibration, prior: RotationPrior) -> FacePose? {
        guard m.points.count >= 6, m.width > 0.01 else { return nil }
        let sigma = pointNoise * m.width
        var q = prior.rotation
        let centroid = m.points.reduce(SIMD2<Double>.zero) { $0 + $1.image } / Double(m.points.count)
        let modelCentre = m.points.reduce(SIMD3<Double>.zero) { $0 + $1.model.position } / Double(m.points.count) * camera.faceScale
        var t = camera.ray(centroid) * (0.14 * camera.faceScale * camera.focal / m.width) - q.act(modelCentre)

        var residual = 0.0
        for step in 0 ..< 12 {
            var h = [Double](repeating: 0, count: 36), g = [Double](repeating: 0, count: 6)
            var sum = 0.0, weights = 0.0
            func add(_ j: [Double], _ r: Double, _ w: Double) {
                for a in 0 ..< 6 { g[a] -= w * j[a] * r; for b in 0 ..< 6 { h[a * 6 + b] += w * j[a] * j[b] } }
            }
            for p in m.points where p.model.weight > 0 {
                let arm = q.act(p.model.position * camera.faceScale)
                guard let i = camera.project(arm + t) else { return nil }
                let e = i - p.image
                let size = simd_length(e) / sigma
                // Cauchy weighting, once the first steps have brought the model roughly into place.
                let w = p.model.weight * (step < 3 ? 1 : 1 / (1 + size * size / 6.25))
                sum += w * simd_length_squared(e); weights += w
                let eps = 1e-5
                var columns: [SIMD2<Double>] = []
                for k in 0 ..< 6 {
                    var d = SIMD3<Double>.zero
                    d[k % 3] = eps
                    guard let j = camera.project(arm + t + (k < 3 ? d : simd_cross(d, arm))) else { return nil }
                    columns.append((j - i) / eps)
                }
                add(columns.map(\.x), e.x, w / (sigma * sigma))
                add(columns.map(\.y), e.y, w / (sigma * sigma))
            }
            let off = rotationVector(q * prior.rotation.inverse)
            for k in 0 ..< 3 {
                var j = [Double](repeating: 0, count: 6)
                j[3 + k] = 1
                add(j, off[k], 1 / (prior.sigma[k] * prior.sigma[k]))
            }
            guard weights > 0, let d = solve6(h, g) else { return nil }
            residual = (sum / weights).squareRoot() / m.width
            t += SIMD3(d[0], d[1], d[2])
            let r = SIMD3(d[3], d[4], d[5]), angle = simd_length(r)
            if angle > 1e-12 { q = (simd_quatd(angle: min(angle, 0.3), axis: r / angle) * q).normalized }
            if step > 4, simd_length(SIMD3(d[0], d[1], d[2])) < 1e-5, angle < 1e-5 { break }
        }
        guard t.x.isFinite, t.y.isFinite, t.z.isFinite, (0.12 ... 4).contains(t.z), residual < 0.08 else { return nil }
        return FacePose(eyes: t, rotation: q, residual: residual)
    }

    static func rotationVector(_ q: simd_quatd) -> SIMD3<Double> {
        let p = q.real < 0 ? simd_quatd(vector: -q.vector) : q
        let s = simd_length(p.imag)
        return s < 1e-12 ? .zero : p.imag / s * (2 * atan2(s, p.real))
    }

    /// Symmetric positive definite 6x6 solve (Cholesky).
    private static func solve6(_ a: [Double], _ b: [Double]) -> [Double]? {
        var l = [Double](repeating: 0, count: 36), x = b
        for i in 0 ..< 6 {
            for j in 0 ... i {
                var s = a[i * 6 + j]
                for k in 0 ..< j { s -= l[i * 6 + k] * l[j * 6 + k] }
                if i == j { guard s > 1e-12 else { return nil }; l[i * 6 + i] = s.squareRoot() }
                else { l[i * 6 + j] = s / l[j * 6 + j] }
            }
        }
        for i in 0 ..< 6 { for k in 0 ..< i { x[i] -= l[i * 6 + k] * x[k] }; x[i] /= l[i * 6 + i] }
        for i in (0 ..< 6).reversed() { for k in i + 1 ..< 6 { x[i] -= l[k * 6 + i] * x[k] }; x[i] /= l[i * 6 + i] }
        return x
    }
}
