import simd
import XCTest
@testable import SixDoFKit

/// yaw + to the wearer's left, pitch + up, roll + to the right shoulder, degrees. As in HeadAngles.
func rotation(yaw: Double = 0, pitch: Double = 0, roll: Double = 0) -> simd_quatd {
    let d = Double.pi / 180
    return simd_quatd(angle: yaw * d, axis: [0, 1, 0]) * simd_quatd(angle: pitch * d, axis: [1, 0, 0])
        * simd_quatd(angle: -roll * d, axis: [0, 0, 1])
}

final class FaceGeometryTests: XCTestCase {
    let camera = CameraCalibration()
    let neck = SIMD3(0.03, -0.15, 0.75)

    /// What a perfect detector would report for a head at this neck position.
    func observe(neck: SIMD3<Double>, _ q: simd_quatd = rotation(), with camera: CameraCalibration? = nil,
                 noise: Double = 0) -> FaceMeasurement {
        let camera = camera ?? self.camera
        var n = Noise()
        let eyes = neck + q.act(FaceModel.pivotToEyes)
        let width = 0.195 * camera.focal / eyes.z
        let points = (FaceModel.nose + FaceModel.noseCrest + FaceModel.outerLips).map { m in
            (model: m, image: camera.project(eyes + q.act(m.position))! + SIMD2(n.next(), n.next()) * noise * width)
        }
        return FaceMeasurement(points: points, width: width, confidence: 1)
    }

    func solveNeck(_ m: FaceMeasurement, _ q: simd_quatd? = nil, with camera: CameraCalibration? = nil) throws -> SIMD3<Double> {
        let prior = FaceSolver.RotationPrior(rotation: q ?? rotation(), sigma: q == nil ? SIMD3(0.15, 0.3, 0.15) : SIMD3(repeating: 0.05))
        let p = try XCTUnwrap(FaceSolver.solve(m, camera: camera ?? self.camera, prior: prior))
        return p.eyes - (q ?? p.rotation).act(FaceModel.pivotToEyes)
    }

    func testDirectionsInAnUnmirroredPicture() throws {
        var level = CameraCalibration()
        level.tilt = 0
        // Facing the camera, the wearer's right hand is on the picture's left.
        XCTAssertLessThan(level.project([0.1, 0, 0.6])!.x, 0)
        XCTAssertGreaterThan(level.project([0, 0.1, 0.6])!.y, 0)
        XCTAssertNil(level.project([0, 0, -0.5]))

        let from = try solveNeck(observe(neck: neck))
        let right = try solveNeck(observe(neck: neck + [0.1, 0, 0])) - from
        let up = try solveNeck(observe(neck: neck + [0, 0.1, 0])) - from
        let closer = try solveNeck(observe(neck: neck + [0, 0, -0.2])) - from
        XCTAssertLessThan(simd_distance(right, [0.1, 0, 0]), 1e-4)
        XCTAssertLessThan(simd_distance(up, [0, 0.1, 0]), 1e-4)
        XCTAssertLessThan(simd_distance(closer, [0, 0, -0.2]), 1e-4)
    }

    func testRayInvertsProjection() {
        let p = SIMD3(0.12, -0.2, 0.7), r = camera.ray(camera.project(p)!)
        XCTAssertLessThan(simd_distance(simd_normalize(r), simd_normalize(p)), 1e-12)
    }

    func testTurningTheHeadIsNotMovement() throws {
        let still = try solveNeck(observe(neck: neck), rotation())
        var worst = 0.0, eyesMoved = 0.0
        for (y, p, r) in [(30, 0, 0), (-30, 0, 0), (0, 20, 0), (0, -20, 0), (0, 0, 20), (25, -15, 10)] as [(Double, Double, Double)] {
            let q = rotation(yaw: y, pitch: p, roll: r)
            worst = max(worst, simd_distance(try solveNeck(observe(neck: neck, q), q), still))
            eyesMoved = max(eyesMoved, simd_distance(q.act(FaceModel.pivotToEyes), FaceModel.pivotToEyes))
        }
        print("rotation only, exact points: neck off by \(worst * 1000) mm while the eyes move \(eyesMoved * 1000) mm")
        XCTAssertLessThan(worst, 0.001)
    }

    func testTurningWithoutGlassesOrientation() throws {
        for yaw in [-25.0, 25] {
            let q = rotation(yaw: yaw)
            XCTAssertLessThan(simd_distance(try solveNeck(observe(neck: neck, q)), neck), 0.02)
        }
    }

    func testGlassesOrientationOffByAFewDegrees() throws {
        let q = rotation(yaw: 20), told = rotation(yaw: 24, pitch: 2)
        let e = try solveNeck(observe(neck: neck, q), told) - neck
        print("orientation wrong by 4 and 2 degrees: \(e * 1000) mm")
        XCTAssertLessThan(simd_length(e), 0.03)
    }

    func testBadPointsAreOutvoted() throws {
        var m = observe(neck: neck)
        for i in [2, 15, 20] { m.points[i].image += SIMD2(0.02, 0.02) }
        XCTAssertLessThan(simd_distance(try solveNeck(m, rotation()), neck), 0.02)
    }

    func testNoiseGivesUsableSidewaysAndPoorDepth() throws {
        let e = try solveNeck(observe(neck: neck, noise: 0.005), rotation()) - neck
        XCTAssertLessThan(abs(e.x), 0.003)
        XCTAssertLessThan(abs(e.z), 0.06)
    }

    func testTiltedCameraKeepsALeanLevel() throws {
        var tilted = CameraCalibration()
        tilted.tilt = 20
        let a = try solveNeck(observe(neck: neck, with: tilted), rotation(), with: tilted)
        let b = try solveNeck(observe(neck: neck + [0, 0, -0.2], with: tilted), rotation(), with: tilted)
        XCTAssertLessThan(simd_distance(b - a, [0, 0, -0.2]), 1e-3)
    }

    func testDistanceCalibrationRecoversTheFieldOfView() throws {
        var actual = CameraCalibration(), assumed = CameraCalibration()
        actual.horizontalFOV = 82
        let m = observe(neck: neck, with: actual)
        for _ in 0 ..< 3 {
            let eyes = try solveNeck(m, rotation(), with: assumed) + FaceModel.pivotToEyes
            XCTAssertTrue(assumed.fit(face: eyes, distance: simd_length(neck + FaceModel.pivotToEyes)))
        }
        XCTAssertEqual(assumed.horizontalFOV, 82, accuracy: 0.5)
        XCTAssertFalse(assumed.fit(face: [0, 0, 0.6], distance: 5), "out of range leaves it alone")
        XCTAssertEqual(assumed.horizontalFOV, 82, accuracy: 0.5)
    }

    func testRubbishIsRejected() {
        var m = observe(neck: neck)
        var n = Noise()
        for i in m.points.indices { m.points[i].image = SIMD2(n.next(), n.next()) * 0.2 }
        XCTAssertNil(FaceSolver.solve(m, camera: camera, prior: .init(rotation: rotation(), sigma: SIMD3(repeating: 0.05))))
        m.points = []
        XCTAssertNil(FaceSolver.solve(m, camera: camera, prior: .init(rotation: rotation(), sigma: SIMD3(repeating: 0.05))))
    }
}
