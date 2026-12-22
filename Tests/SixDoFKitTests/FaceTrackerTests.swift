import simd
import XCTest
@testable import SixDoFKit

/// Runs the real Vision models on a computer-drawn head wearing dark glasses. This shows that the pieces fit
/// together and the signs are right. It does not show how accurate tracking is on a real person.
final class FaceTrackerTests: XCTestCase {
    let neck = SIMD3<Float>(0, -0.1, 0.705)
    var camera: CameraCalibration {
        var c = CameraCalibration()
        c.tilt = 0
        return c
    }

    func studio() throws -> SyntheticHead {
        guard let s = SyntheticHead(horizontalFOV: camera.horizontalFOV) else { throw XCTSkip("no Metal device") }
        return s
    }

    /// Plays a movement and returns how far the tracked neck went from the first picture.
    func play(_ frames: Int, orientation: Bool = true,
              _ pose: (Float) -> (move: SIMD3<Float>, turn: simd_quatd)) throws -> [SIMD3<Double>] {
        let studio = try studio(), tracker = FaceTracker()
        var out: [SIMD3<Double>] = []
        for i in 0 ..< frames {
            let p = pose(Float(i) / Float(frames - 1))
            let picture = studio.picture(neck: neck + p.move, rotation: p.turn)
            let s = try XCTUnwrap(tracker.track(picture, camera: camera, headRotation: orientation ? p.turn : nil), "picture \(i)")
            out.append(s.pose.eyes - (orientation ? p.turn : s.pose.rotation).act(FaceModel.pivotToEyes))
        }
        return out.map { $0 - out[0] }
    }

    func testLeaningAndMovingSideways() throws {
        let side = try play(15) { (SIMD3(0.15 * $0, 0, 0), rotation()) }.last!
        print("rendered head, 150 mm to the wearer's right: \(side * 1000) mm")
        XCTAssertEqual(side.x, 0.15, accuracy: 0.03)
        XCTAssertEqual(side.y, 0, accuracy: 0.02)

        let lean = try play(15) { (SIMD3(0, 0, -0.25 * $0), rotation()) }.last!
        print("rendered head, 250 mm towards the Mac: \(lean * 1000) mm")
        XCTAssertEqual(lean.z, -0.25, accuracy: 0.1)
        XCTAssertEqual(lean.x, 0, accuracy: 0.02)

        let up = try play(10) { (SIMD3(0, 0.08 * $0, 0), rotation()) }.last!
        XCTAssertEqual(up.y, 0.08, accuracy: 0.025)
    }

    func testTurningTheHeadWithGlassesOrientation() throws {
        let r = try play(25) { (.zero, rotation(yaw: Double($0) * 25)) }
        let x = r.map { abs($0.x) }.max()!, z = r.map { abs($0.z) }.max()!
        print("rendered head, turning 25 degrees: up to \(x * 1000) mm sideways, \(z * 1000) mm in depth")
        XCTAssertLessThan(x, 0.02, "the face itself moves 44 mm")
        XCTAssertLessThan(z, 0.18)
    }

    func testNobodyThere() throws {
        let studio = try studio(), tracker = FaceTracker()
        let seen = studio.picture(neck: neck, rotation: rotation()), empty = studio.picture(neck: [5, 0, 1], rotation: rotation())
        XCTAssertNil(tracker.track(empty, camera: camera, headRotation: nil))
        XCTAssertNotNil(tracker.track(seen, camera: camera, headRotation: nil))
        for _ in 0 ..< 10 { XCTAssertNil(tracker.track(empty, camera: camera, headRotation: nil)) }
        XCTAssertNotNil(tracker.track(seen, camera: camera, headRotation: nil))
    }
}

/// Never calls start(): tests must not ask for or turn on the camera.
final class CameraHeadPositionTests: XCTestCase {
    func testTheTestRunnerMayNotAskForTheCamera() {
        XCTAssertFalse(CameraHeadPosition.canAskForCamera(.main))
    }

    func testBeforeStarting() {
        let c = CameraHeadPosition(defaults: UserDefaults(suiteName: "sixdof-tests")!)
        XCTAssertEqual(c.status, .stopped)
        XCTAssertEqual(c.position, .zero)
        XCTAssertFalse(c.isTracking)
        XCTAssertFalse(c.calibrate(distance: 0.6))
    }

    func testCalibrationIsSavedAndBadValuesAreIgnored() {
        let d = UserDefaults(suiteName: "sixdof-tests")!
        defer { d.removePersistentDomain(forName: "sixdof-tests") }
        var c = CameraCalibration()
        c.horizontalFOV = 81; c.tilt = 17; c.faceScale = 1.05
        CameraHeadPosition(defaults: d).calibration = c
        XCTAssertEqual(CameraHeadPosition(defaults: d).calibration, c)
        d.set(500.0, forKey: "sixdof.fov")
        XCTAssertEqual(CameraHeadPosition(defaults: d).calibration.horizontalFOV, 70)
    }
}
