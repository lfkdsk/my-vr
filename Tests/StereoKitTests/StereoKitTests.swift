import XCTest
import simd
@testable import StereoKit

final class StereoKitTests: XCTestCase {
    private func ndcX(_ c: StereoCamera, _ e: StereoCamera.Eye, _ p: SIMD3<Float>) -> Float {
        let v = c.projection * c.view(e, orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) * SIMD4(p, 1)
        return v.x / v.w
    }

    func testNearObjectsAreCrossedAndFarOnesAreNot() {
        let c = StereoCamera()
        XCTAssertGreaterThan(ndcX(c, .left, SIMD3(0, 0, -1)), ndcX(c, .right, SIMD3(0, 0, -1)))
        XCTAssertEqual(ndcX(c, .left, SIMD3(0, 0, -199)), ndcX(c, .right, SIMD3(0, 0, -199)), accuracy: 0.002)
    }

    func testDepthRangeAndFieldOfView() {
        let c = StereoCamera()
        for (z, expected) in [(c.near, Float(0)), (c.far, 1)] {
            let v = c.projection * SIMD4<Float>(0, 0, -z, 1)
            XCTAssertEqual(v.z / v.w, expected, accuracy: 0.001)
        }
        let h = 2 * atan(1 / c.projection.columns.0.x) * 180 / .pi
        XCTAssertEqual(h, 44.2, accuracy: 0.3)
    }
}
