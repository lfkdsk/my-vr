import ScreenCaptureKit
import XCTest
@testable import DeskKit

final class WindowCaptureTests: XCTestCase {
    func testOnlySuspendedCountsAsNoPicture() {
        XCTAssertEqual(WindowCapture.isDelivering(.complete), true)
        XCTAssertEqual(WindowCapture.isDelivering(.idle), true)
        XCTAssertEqual(WindowCapture.isDelivering(.suspended), false)
        XCTAssertNil(WindowCapture.isDelivering(.started))
        XCTAssertNil(WindowCapture.isDelivering(.blank))
    }
}
