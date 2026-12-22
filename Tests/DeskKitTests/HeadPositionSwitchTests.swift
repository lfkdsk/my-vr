import SixDoFKit
import XCTest
import simd
@testable import DeskKit

private final class FakeSource: HeadPositionSource {
    var starts = 0, stops = 0
    var position: SIMD3<Float> { .zero }
    var isTracking: Bool { false }
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func recenter() {}
}

/// `start()` on the model opens windows and the glasses, so these cover only what happens without it.
@MainActor final class HeadPositionSwitchTests: XCTestCase {
    func testIsOffByDefaultAndRemembered() throws {
        let name = "desk-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = LayoutStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json"))
        let fake = FakeSource()

        let first = try DeskModel(makeHeadPosition: { _ in fake }, store: store, defaults: defaults)
        XCTAssertFalse(first.usesHeadPosition)
        first.usesHeadPosition = true
        XCTAssertEqual(fake.starts, 0, "must not start before the app does")

        let second = try DeskModel(makeHeadPosition: { _ in fake }, store: store, defaults: defaults)
        XCTAssertTrue(second.usesHeadPosition)
        second.usesHeadPosition = false
        XCTAssertFalse(try DeskModel(makeHeadPosition: { _ in fake }, store: store, defaults: defaults).usesHeadPosition)
    }
}
