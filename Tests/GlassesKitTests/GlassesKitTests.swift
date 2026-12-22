import XCTest
import simd
@testable import GlassesKit

final class GlassesKitTests: XCTestCase {
    func testCommandBytesMatchDocumentedCapture() {
        let f = Frame(id: MessageID.imuControl, payload: [1, 2])
        XCTAssertEqual(f.bytes, [0x10, 0, 1, 3, 2, 0, 3, 0, 1, 2])
        XCTAssertEqual(Frame(bytes: f.bytes + [UInt8](repeating: 0, count: 54)), f)
    }

    func testRejectsCorruptAndShortFrames() {
        var b = Frame(id: 0x5122, payload: [0, 3]).bytes
        XCTAssertNotNil(Frame(bytes: b))
        XCTAssertNil(Frame(bytes: Array(b.dropLast())))
        b[9] = 4
        XCTAssertNil(Frame(bytes: b))
        XCTAssertNil(Frame(bytes: []))
    }

    /// Simulates a head turning at `rate` (rad/s, head axes: x right, y up, z back) with a mounted, tilted sensor.
    private func run(rate: SIMD3<Float>, seconds: Float, bias: SIMD3<Float> = .zero, still: Float = 0, sign: Float = 1) -> HeadAngles {
        let tilt = simd_quatf(angle: 0.4, axis: SIMD3(1, 0, 0))
        let flip = sign > 0 ? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) : simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0))
        let toSensor = tilt * flip
        var head = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), t = HeadTracker(lateralSign: sign)
        let dt: Float = 1 / 400
        func feed(_ w: SIMD3<Float>) {
            t.update(gyro: toSensor.act(w) + bias, accel: toSensor.act(head.inverse.act(SIMD3(0, 1, 0))), dt: dt)
        }
        feed(.zero)
        for _ in 0..<Int(still / dt) { feed(.zero) }
        t.recenter()
        for _ in 0..<Int(seconds / dt) {
            if simd_length(rate) > 0 { head = (head * simd_quatf(angle: simd_length(rate) * dt, axis: simd_normalize(rate))).normalized }
            feed(rate)
        }
        return t.angles
    }

    func testAxesAndSigns() {
        for sign: Float in [1, -1] {
            let left = run(rate: SIMD3(0, 0.5, 0), seconds: 1, sign: sign)
            XCTAssertEqual(left.yaw, 28.6, accuracy: 0.5); XCTAssertEqual(left.pitch, 0, accuracy: 0.5)
            let up = run(rate: SIMD3(0.5, 0, 0), seconds: 1, sign: sign)
            XCTAssertEqual(up.pitch, 28.6, accuracy: 0.5); XCTAssertEqual(up.yaw, 0, accuracy: 0.5)
            let right = run(rate: SIMD3(0, 0, -0.5), seconds: 1, sign: sign)
            XCTAssertEqual(right.roll, 28.6, accuracy: 0.5); XCTAssertEqual(right.pitch, 0, accuracy: 0.5)
        }
    }

    func testLearnsBiasSoYawHoldsStill() {
        let a = run(rate: .zero, seconds: 30, bias: SIMD3(0.01, 0.01, -0.01), still: 8)
        XCTAssertEqual(a.yaw, 0, accuracy: 0.6)
        XCTAssertEqual(a.pitch, 0, accuracy: 0.6)
    }
}
