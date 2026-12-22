import simd
import StereoKit
import XCTest
@testable import PlayerKit

final class LayoutTests: XCTestCase {
    private func detect(_ name: String, _ aspect: Float = 16 / 9, _ m: LayoutMetadata = .none) -> LayoutDetection {
        .detect(metadata: m, filename: name, frameAspect: aspect)
    }

    func testFilenameMarkers() {
        XCTAssertEqual(detect("Film.3D.HSBS.1080p.mkv").layout, .sbsHalf)
        XCTAssertEqual(detect("Film.3D.H-SBS.mkv", 32 / 9).layout, .sbsHalf)
        XCTAssertEqual(detect("Film Half-SBS.mp4").layout, .sbsHalf)
        XCTAssertEqual(detect("film_sbs.mp4").layout, .sbsHalf)
        XCTAssertEqual(detect("film_sbs.mp4", 32 / 9).layout, .sbsFull)
        XCTAssertEqual(detect("Film.FSBS.mp4").layout, .sbsFull)
        XCTAssertEqual(detect("Film Full SBS.mp4").layout, .sbsFull)
        XCTAssertEqual(detect("Film.3D.HOU.mkv").layout, .ouHalf)
        XCTAssertEqual(detect("Film.3D.ou.mkv", 8 / 9).layout, .ouFull)
        XCTAssertEqual(detect("Film.TAB.mkv").layout, .ouHalf)
        XCTAssertEqual(detect("clip_3D_LR.mp4", 32 / 9).layout, .sbsFull)
        XCTAssertTrue(detect("clip_SBS_RL.mp4").swapped)
        XCTAssertTrue(detect("old.jps", 32 / 9).swapped)
    }

    func testOrdinaryNamesStayFlat() {
        for n in ["hier ou demain.mp4", "IMG_1234_LR.jpg", "tab.png", "holiday 2TB.mov", "SBSomething.mp4", "3D打印.mov"] {
            XCTAssertEqual(detect(n).layout, .mono, n)
        }
        XCTAssertEqual(detect("scope.mp4", 2.39).layout, .mono)
        XCTAssertEqual(detect("portrait.mp4", 9 / 16).layout, .mono)
    }

    func testOrderMetadataThenNameThenShape() {
        XCTAssertEqual(detect("x_OU.mov", 16 / 9, .pair).layout, .pair)
        XCTAssertEqual(detect("x_OU.mov", 32 / 9, .sideBySide).layout, .sbsFull)
        XCTAssertEqual(detect("x_HOU.mov", 32 / 9).layout, .ouHalf)
        XCTAssertEqual(detect("x.mov", 32 / 9).layout, .sbsFull)
        XCTAssertEqual(detect("x.mov", 1920 / 2160).layout, .ouFull)
        XCTAssertEqual(LayoutDetection.detect(metadata: .none, filename: "panorama.jpg", frameAspect: 3.56) { _ in false }.layout, .mono)
    }

    func testHalvesComparison() {
        let w = 64, h = 64
        func image(_ f: (Int, Int) -> Float) -> [Float] { (0..<h).flatMap { y in (0..<w).map { f($0, y) } } }
        let scene: (Int, Int) -> Float = { x, y in 0.5 + 0.3 * sin(Float(x) / 5) * cos(Float(y) / 9) }
        XCTAssertGreaterThan(HalfComparison.correlation(image { x, y in scene(x % 32 + x / 32, y) }, width: w, height: h, layout: .sbsFull), 0.9)
        XCTAssertGreaterThan(HalfComparison.correlation(image { x, y in scene(x, y % 32) }, width: w, height: h, layout: .ouFull), 0.9)
        XCTAssertLessThan(HalfComparison.correlation(image { x, _ in Float(x) / 64 * (x < 32 ? 1 : -1) }, width: w, height: h, layout: .sbsFull), 0)
    }

    func testAspects() {
        XCTAssertEqual(StereoLayout.sbsFull.eyeAspect(frameAspect: 32 / 9), 16 / 9, accuracy: 1e-5)
        XCTAssertEqual(StereoLayout.sbsHalf.eyeAspect(frameAspect: 16 / 9), 16 / 9, accuracy: 1e-5)
        XCTAssertEqual(StereoLayout.ouFull.eyeAspect(frameAspect: 8 / 9), 16 / 9, accuracy: 1e-5)
    }
}

final class GeometryTests: XCTestCase {
    private let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    private func project(_ p: SIMD2<Float>, eye: StereoCamera.Eye, mode: OutputMode = .sideBySide, _ s: ScreenSettings, head: simd_quatf? = nil) -> SIMD2<Float> {
        let v = ScreenGeometry.transform(eye: eye, mode: mode, settings: s, aspect: 16 / 9, head: head ?? still) * SIMD4(p.x, p.y, 0, 1)
        return SIMD2(v.x, v.y) / v.w
    }

    func testFillWidthFillsTheView() {
        var s = ScreenSettings()
        s.width = ScreenSettings.fillWidth(distance: s.distance)
        let c = project(SIMD2(1, 1), eye: .left, mode: .single, s)
        XCTAssertEqual(c.x, 1, accuracy: 1e-3)
        XCTAssertEqual(c.y, 1, accuracy: 1e-3)
    }

    func testNearerScreenHasMoreCrossedDisparity() {
        var s = ScreenSettings()
        func disparity() -> Float { project(.zero, eye: .left, s).x - project(.zero, eye: .right, s).x }
        let far = disparity()
        XCTAssertGreaterThan(far, 0)
        s.distance = 1
        XCTAssertGreaterThan(disparity(), far)
        XCTAssertEqual(project(.zero, eye: .left, mode: .single, s).x, 0, accuracy: 1e-6)
    }

    func testAnchors() {
        var s = ScreenSettings()
        // Head turned 10° left: a screen fixed in space moves right in view.
        let left = simd_quatf(angle: 10 * .pi / 180, axis: SIMD3(0, 1, 0))
        XCTAssertEqual(project(.zero, eye: .left, mode: .single, s, head: left).x, 0, accuracy: 1e-6)
        s.anchor = .space
        XCTAssertGreaterThan(project(.zero, eye: .left, mode: .single, s, head: left).x, 0.2)
    }

    func testSizeKeepsAspect() {
        XCTAssertEqual(ScreenGeometry.size(aspect: 2, width: 2), SIMD2(2, 1))
        let portrait = ScreenGeometry.size(aspect: 0.5, width: 1.6)
        XCTAssertEqual(portrait.y, 0.9, accuracy: 1e-5)
        XCTAssertEqual(portrait.x, 0.45, accuracy: 1e-5)
    }

    func testFit() {
        XCTAssertEqual(ScreenGeometry.fit(mode: .sideBySide, in: CGSize(width: 3840, height: 1080)), CGRect(x: 0, y: 0, width: 3840, height: 1080))
        XCTAssertEqual(ScreenGeometry.fit(mode: .single, in: CGSize(width: 1920, height: 1080)), CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(ScreenGeometry.fit(mode: .sideBySide, in: CGSize(width: 3200, height: 1800)), CGRect(x: 0, y: 450, width: 3200, height: 900))
    }

    func testRotatedVideo() {
        // The transform an iPhone writes for upright video: stored 1920x1080, shown 1080x1920.
        let r = ScreenGeometry.displayToBuffer(preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0), natural: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(r.displaySize, CGSize(width: 1080, height: 1920))
        let topLeft = r.matrix * SIMD3<Float>(0, 0, 1)
        XCTAssertEqual(topLeft.x, 0, accuracy: 1e-5)
        XCTAssertEqual(topLeft.y, 1, accuracy: 1e-5)
        let i = ScreenGeometry.displayToBuffer(preferredTransform: .identity, natural: CGSize(width: 10, height: 5)).matrix
        XCTAssertEqual(i, matrix_identity_float3x3)
    }

    func testPresentation() {
        XCTAssertEqual(Presentation.decide(glassesSideBySide: true, spaceWalkerRunning: false, wanted: true), .glasses(.sideBySide))
        XCTAssertEqual(Presentation.decide(glassesSideBySide: false, spaceWalkerRunning: false, wanted: true), .glasses(.single))
        XCTAssertEqual(Presentation.decide(glassesSideBySide: true, spaceWalkerRunning: true, wanted: true), .preview)
        XCTAssertEqual(Presentation.decide(glassesSideBySide: true, spaceWalkerRunning: false, wanted: false), .preview)
        XCTAssertEqual(Presentation.decide(glassesSideBySide: nil, spaceWalkerRunning: false, wanted: true), .preview)
    }
}

final class PlaylistTests: XCTestCase {
    private func u(_ s: String) -> URL { URL(fileURLWithPath: "/x/\(s)") }

    func testFolderOrderAndWrap() {
        var p = Playlist(folderContents: ["b10.mp4", "b2.mp4", "a.heic", "notes.txt", ".hidden.mp4"].map(u), current: u("b2.mp4"))
        XCTAssertEqual(p.files.map(\.lastPathComponent), ["a.heic", "b2.mp4", "b10.mp4"])
        XCTAssertEqual(p.current, u("b2.mp4"))
        XCTAssertEqual(p.advance(1), u("b10.mp4"))
        XCTAssertEqual(p.advance(1), u("a.heic"))
        XCTAssertEqual(p.advance(-1), u("b10.mp4"))
    }

    func testCurrentIsKeptAndSingleFileDoesNotAdvance() {
        var p = Playlist(folderContents: [], current: u("odd.bin"))
        XCTAssertEqual(p.current, u("odd.bin"))
        XCTAssertNil(p.advance(1))
        XCTAssertNil(Playlist().current)
    }

    func testKeys() {
        XCTAssertEqual(PlayerCommand.from(key: " ", shift: false), .playPause)
        XCTAssertEqual(PlayerCommand.from(key: "right", shift: true), .seek(30))
        XCTAssertEqual(PlayerCommand.from(key: "S", shift: true), .swapEyes)
        XCTAssertEqual(PlayerCommand.from(key: "`", shift: false), .layout(nil))
        XCTAssertNil(PlayerCommand.from(key: "z", shift: false))
    }
}
