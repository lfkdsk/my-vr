import Foundation
import simd
import XCTest
@testable import DeskKit

final class LayoutTests: XCTestCase {
    let window = SIMD2<Float>(1280, 800)

    func testPanelFacesViewerAndRightIsPositive() {
        for az: Float in [-70, 0, 40] {
            let g = PanelGeometry(PanelPlacement(azimuth: az, height: 0.4), contentSize: window)
            XCTAssertEqual(simd_dot(g.normal, simd_normalize(-g.center)), 1, accuracy: 1e-5)
            XCTAssertGreaterThan(simd_determinant(simd_float3x3(columns: (g.right, g.up, g.normal))), 0.999)
            XCTAssertGreaterThan(g.up.y, 0.9)
            XCTAssertEqual(g.center.x.sign, az < 0 ? .minus : .plus)
        }
    }

    func testScaleIsDisplayPixelsPerPointAtAnyDistance() {
        for d: Float in [0.8, 2, 4] {
            let g = PanelGeometry(PanelPlacement(height: 0.3, distance: d), contentSize: window)
            XCTAssertEqual(g.size.x / simd_length(g.center) * EyePixels.perTangent, 1280, accuracy: 0.1)
        }
        // 1920 px must span the 43.6 degrees of the 50 degree diagonal.
        XCTAssertEqual(2 * atan(960 / EyePixels.perTangent) * 180 / .pi, 44.2, accuracy: 0.2)
    }

    func testCurvedPointsLieOnCylinderAroundViewer() {
        let g = PanelGeometry(PanelPlacement(distance: 2, curvature: 1), contentSize: window)
        for x in stride(from: -g.size.x / 2, through: g.size.x / 2, by: g.size.x / 8) {
            XCTAssertEqual(simd_length(g.point(x: x, y: 0)), 2, accuracy: 1e-4)
        }
    }

    func testNonsenseIsClamped() {
        let g = PanelGeometry(PanelPlacement(azimuth: .nan, height: .infinity, distance: 0, scale: -1, curvature: 9), contentSize: .zero)
        XCTAssertTrue(g.center.x.isFinite && g.size.x > 0 && g.bendRadius.isFinite)
    }

    private func spans(_ p: [PanelPlacement], _ sizes: [SIMD2<Float>]) -> [(Float, Float)] {
        zip(p, sizes).map { let h = PanelGeometry($0, contentSize: $1).halfSpan; return ($0.azimuth - h, $0.azimuth + h) }.sorted { $0.0 < $1.0 }
    }

    func testRowIsCentredWithExactGaps() {
        let sizes: [SIMD2<Float>] = [window, [600, 900], [1000, 500]]
        let out = Arranger.arrange(sizes.map { (PanelPlacement(curvature: 0.5), $0) }, style: .row)
        let s = spans(out, sizes)
        XCTAssertEqual(s[0].0, -s[2].1, accuracy: 0.01)
        for i in 0..<2 { XCTAssertEqual(s[i + 1].0 - s[i].1, 2, accuracy: 0.01) }
    }

    func testMainAndSidesKeepsFirstInFrontWithoutOverlap() {
        let sizes = Array(repeating: window, count: 5)
        let out = Arranger.arrange(sizes.map { (PanelPlacement(azimuth: 9), $0) }, style: .mainAndSides)
        XCTAssertEqual(out[0].azimuth, 0)
        XCTAssertGreaterThan(out[1].azimuth, 0); XCTAssertLessThan(out[2].azimuth, 0)
        let s = spans(out, sizes)
        for i in 0..<4 { XCTAssertGreaterThan(s[i + 1].0, s[i].1) }
    }

    func testTwoRowsDoNotOverlapVertically() {
        let out = Arranger.arrange(Array(repeating: (PanelPlacement(), window), count: 6), style: .twoRows)
        func edge(_ p: PanelPlacement, _ s: Float) -> Float {
            let g = PanelGeometry(p, contentSize: window), v = g.point(x: 0, y: s * g.size.y / 2)
            return atan2(v.y, simd_length(SIMD2(v.x, v.z)))
        }
        XCTAssertLessThan(out[..<3].map { edge($0, 1) }.max()!, 0)
        XCTAssertGreaterThan(out[3...].map { edge($0, -1) }.min()!, 0)
        XCTAssertEqual(Arranger.arrange([], style: .twoRows), [])
        XCTAssertEqual(Arranger.arrange([(PanelPlacement(azimuth: 30, height: 1), window)], style: .twoRows)[0].azimuth, 0, accuracy: 1e-4)
    }

    func testNewPanelsTakeFreeSpots() {
        var e: [(placement: PanelPlacement, size: SIMD2<Float>)] = []
        for _ in 0..<5 { e.append((Arranger.next(after: e, size: window), window)) }
        XCTAssertEqual(e[0].placement.azimuth, 0)
        let s = spans(e.map(\.placement), e.map(\.size))
        for i in 0..<4 { XCTAssertGreaterThan(s[i + 1].0, s[i].1) }
    }
}

final class GazeTests: XCTestCase {
    func testHitAndMissFlatAndCurved() {
        for curve: Float in [0, 0.5, 1] {
            let g = PanelGeometry(PanelPlacement(azimuth: 30, height: 0.2, curvature: curve), contentSize: [1280, 800])
            for (x, y): (Float, Float) in [(0, 0), (0.48, 0.45), (-0.48, -0.45)] {
                let p = g.point(x: x * g.size.x, y: y * g.size.y)
                XCTAssertEqual(g.hit(Ray(direction: p)) ?? -1, simd_length(p), accuracy: 1e-3)
                // Also from a moved head.
                let o = SIMD3<Float>(0.2, -0.1, 0.15)
                XCTAssertEqual(g.hit(Ray(origin: o, direction: p - o)) ?? -1, simd_length(p - o), accuracy: 1e-3)
            }
            XCTAssertNil(g.hit(Ray(direction: g.point(x: 0.52 * g.size.x, y: 0))))
            XCTAssertNil(g.hit(Ray(direction: -g.center)))
        }
    }

    func testNearestWinsAndStickyMargin() {
        let near = UUID(), far = UUID()
        let gn = PanelGeometry(PanelPlacement(distance: 1), contentSize: [400, 400])
        let gf = PanelGeometry(PanelPlacement(distance: 3), contentSize: [1200, 800])
        let list = [(id: far, geometry: gf), (id: near, geometry: gn)]
        XCTAssertEqual(GazePicker.pick(Ray(direction: [0, 0, -1]), panels: list), near)
        let justOutside = Ray(direction: gn.point(x: gn.size.x / 2 + 0.01, y: 0))
        XCTAssertEqual(GazePicker.pick(justOutside, panels: list), far)
        XCTAssertEqual(GazePicker.pick(justOutside, panels: list, sticky: near), near)
    }

    func testDwell() {
        var d = GazeDwell(dwell: 0.1); let a = UUID(), b = UUID()
        XCTAssertNil(d.update(a, at: 0)); XCTAssertEqual(d.update(a, at: 0.11), a)
        XCTAssertEqual(d.update(b, at: 0.12), a); XCTAssertEqual(d.update(a, at: 0.15), a)
        XCTAssertEqual(d.update(b, at: 0.2), a); XCTAssertEqual(d.update(b, at: 0.31), b)
        XCTAssertEqual(d.update(nil, at: 0.32), b); XCTAssertNil(d.update(nil, at: 0.5))
    }
}

final class PredictionTests: XCTestCase {
    func testSteadyTurnIsPredicted() {
        var p = PosePredictor(); let axis = simd_normalize(SIMD3<Float>(0.2, 1, 0.1)), speed: Float = 1.7
        func truth(_ t: Double) -> simd_quatf { simd_quatf(angle: speed * Float(t), axis: axis) }
        for i in 0...20 { p.add(truth(Double(i) / 90), at: Double(i) / 90) }
        let now = 20.0 / 90
        XCTAssertLessThan(PosePredictor.rotation(from: p.predicted(at: now + 0.02), to: truth(now + 0.02)).angle, 0.0005)
        XCTAssertGreaterThan(PosePredictor.rotation(from: truth(now), to: truth(now + 0.02)).angle, 0.03)
    }

    /// The glasses report at 240 Hz while frames are drawn at 90 Hz, so each read is up to 4 ms old.
    func testPredictionHelpsDespiteSampleAge() {
        var p = PosePredictor(); var with: Float = 0, without: Float = 0
        func truth(_ t: Double) -> simd_quatf { simd_quatf(angle: 0.5 * Float(sin(t * 4)), axis: [0, 1, 0]) }
        for i in 0..<360 {
            let t = Double(i) / 90, read = truth((t * 240).rounded(.down) / 240)
            p.add(read, at: t)
            guard i > 10 else { continue }
            with = max(with, PosePredictor.rotation(from: p.predicted(at: t + 0.02), to: truth(t + 0.02)).angle)
            without = max(without, PosePredictor.rotation(from: read, to: truth(t + 0.02)).angle)
        }
        XCTAssertLessThan(with, without * 0.4, "\(with) \(without)")
    }

    func testStillRecentreAndLimit() {
        var p = PosePredictor()
        for i in 0...10 { p.add(simd_quatf(angle: i % 2 == 0 ? 0 : 0.0001, axis: [1, 0, 0]), at: Double(i) / 90) }
        XCTAssertLessThan(PosePredictor.rotation(from: p.predicted(at: 0.15), to: simd_quatf(angle: 0, axis: [1, 0, 0])).angle, 0.0003)
        let jump = simd_quatf(angle: 1, axis: [0, 1, 0])
        p.add(jump, at: 11.0 / 90)
        XCTAssertLessThan(PosePredictor.rotation(from: p.predicted(at: 0.15), to: jump).angle, 1e-4)
        var q = PosePredictor()
        for i in 0...9 { q.add(simd_quatf(angle: Float(i) / 90, axis: [0, 1, 0]), at: Double(i) / 90) }
        XCTAssertEqual(PosePredictor.rotation(from: simd_quatf(angle: 0.1, axis: [0, 1, 0]), to: q.predicted(at: 5)).angle, 0.045, accuracy: 0.001)
    }
}

final class WindowMatchTests: XCTestCase {
    private func w(_ id: UInt32, _ bundle: String, _ title: String, app: String = "App", frame: CGRect = .zero) -> WindowInfo {
        WindowInfo(id: id, pid: 1, bundleID: bundle, appName: app, title: title, frame: frame)
    }

    func testLooseTitles() {
        let k = WindowKey(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "(3) Inbox - Google Chrome")
        XCTAssertEqual(WindowMatcher.score(k, w(1, "com.google.chrome", "Inbox", app: "Google Chrome")), 0.95)
        XCTAssertEqual(WindowMatcher.score(k, w(1, "com.apple.Safari", "(3) Inbox - Google Chrome")), 0)
        let doc = WindowKey(bundleID: "a", appName: "Xcode", title: "my-vr — Layout.swift")
        XCTAssertGreaterThan(WindowMatcher.score(doc, w(1, "a", "my-vr — Gaze.swift")), WindowMatcher.score(doc, w(1, "a", "other — README")))
        XCTAssertGreaterThan(WindowMatcher.score(doc, w(1, "a", "")), 0)
    }

    func testAssignmentIsGlobalAndUnique() {
        let keys = [WindowKey(bundleID: "t", appName: "T", title: "zsh"), WindowKey(bundleID: "t", appName: "T", title: "build logs"),
                    WindowKey(bundleID: "gone", appName: "G", title: "x")]
        let out = WindowMatcher.assign(keys, to: [w(1, "t", "build logs"), w(2, "t", "vim")])
        XCTAssertEqual(out.map { $0?.id }, [2, 1, nil])
    }

    func testAccessibilityWindow() {
        let f = CGRect(x: 10, y: 20, width: 800, height: 600)
        let t = w(1, "a", "One", frame: f)
        XCTAssertEqual(WindowMatcher.indexOfAccessibilityWindow(for: t, among: [("One", f.offsetBy(dx: 200, dy: 0)), ("One", f)]), 1)
        XCTAssertEqual(WindowMatcher.indexOfAccessibilityWindow(for: t, among: [("Renamed", f)]), 0)
        XCTAssertNil(WindowMatcher.indexOfAccessibilityWindow(for: t, among: [("Two", f.offsetBy(dx: 500, dy: 0))]))
        XCTAssertNil(WindowMatcher.indexOfAccessibilityWindow(for: t, among: []))
    }
}

final class LogTailTests: XCTestCase {
    func testChunksSplitCharactersAndColours() {
        var b = LineBuffer(capacity: 3)
        let bytes = Array("一\u{1b}[31m红\u{1b}[0m\r\n二\n三\n四\n半".utf8)
        for x in bytes { b.append(Data([x])) }
        XCTAssertEqual(b.lines, ["二", "三", "四"]); XCTAssertEqual(b.visible.last, "半")
        var c = LineBuffer(); c.append(Data("一\u{1b}[31m红\u{1b}[0m\r\n".utf8)); XCTAssertEqual(c.visible, ["一红"])
    }

    func testFollowsAppendTruncateReplaceAndMissing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("desk-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: url) }
        func append(_ s: String) throws { let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
        let t = FileTail(url: url)
        XCTAssertFalse(t.poll()); XCTAssertFalse(t.exists)
        try "a\nb\n".write(to: url, atomically: false, encoding: .utf8)
        XCTAssertTrue(t.poll()); XCTAssertEqual(t.buffer.visible, ["a", "b"]); XCTAssertFalse(t.poll())
        try append("c"); XCTAssertTrue(t.poll()); try append("d\n"); XCTAssertTrue(t.poll())
        XCTAssertEqual(t.buffer.visible, ["a", "b", "cd"])
        try "x\n".write(to: url, atomically: false, encoding: .utf8)
        XCTAssertTrue(t.poll()); XCTAssertEqual(t.buffer.visible, ["x"])
        try "new file, longer\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(t.poll()); XCTAssertEqual(t.buffer.visible, ["new file, longer"])
        try FileManager.default.removeItem(at: url); XCTAssertTrue(t.poll()); XCTAssertFalse(t.exists)
    }

    func testLargeBacklogReadsOnlyWholeLinesFromTheEnd() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("desk-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: url) }
        try (0..<5000).map { "line \($0)\n" }.joined().write(to: url, atomically: false, encoding: .utf8)
        let t = FileTail(url: url, backlog: 100)
        XCTAssertTrue(t.poll())
        XCTAssertEqual(t.buffer.visible.last, "line 4999"); XCTAssertLessThan(t.buffer.visible.count, 12)
        XCTAssertTrue(t.buffer.visible.allSatisfy { $0.hasPrefix("line ") })
    }
}

final class StoreAndMetricsTests: XCTestCase {
    func testLayoutsRoundTripAndBadFileIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("desk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LayoutStore(url: dir.appendingPathComponent("d.json"))
        XCTAssertEqual(store.load(), DeskDocument())
        var doc = DeskDocument()
        doc.save(NamedLayout(name: "写代码", panels: [SavedPanel(source: .window(WindowKey(bundleID: "a", appName: "b", title: "c")), placement: PanelPlacement(azimuth: 12)),
                                                    SavedPanel(source: .log(path: "/x"), placement: PanelPlacement()), SavedPanel(source: .metrics, placement: PanelPlacement())]))
        doc.save(NamedLayout(name: "写代码", panels: Array(doc.layouts[0].panels.prefix(2))))
        XCTAssertEqual(doc.layouts.count, 1)
        try store.save(doc); XCTAssertEqual(store.load(), doc)
        try Data("oops".utf8).write(to: store.url)
        XCTAssertEqual(store.load(), DeskDocument())
        XCTAssertEqual(try String(contentsOf: store.url.appendingPathExtension("bad"), encoding: .utf8), "oops")
    }

    func testMetricsRates() {
        var a = SystemCounters(), b = SystemCounters()
        a.cpuBusy = 10; a.cpuTotal = 100; b.cpuBusy = 35; b.cpuTotal = 200; b.time = 2; b.received = 4_000_000; a.sent = 9; b.sent = 1
        let m = SystemMetrics(from: a, to: b)
        XCTAssertEqual(m.cpu, 0.25); XCTAssertEqual(m.down, 2_000_000); XCTAssertEqual(m.up, 0)
        XCTAssertEqual(SystemMetrics.rate(2_000_000), "2.0 MB/s"); XCTAssertEqual(SystemMetrics(from: a, to: a).cpu, 0)
    }

    func testRealCountersArePlausible() {
        let a = SystemCounters.read()
        XCTAssertGreaterThan(a.cpuTotal, a.cpuBusy); XCTAssertGreaterThan(a.memoryUsed, 1 << 30); XCTAssertLessThan(a.memoryUsed, a.memoryTotal)
    }

    func testOutputPlan() {
        func plan(_ sbs: Bool?, sw: Bool = false, paused: Bool = false) -> OutputPlan {
            .decide(glassesSideBySide: sbs, spaceWalkerRunning: sw, paused: paused, previewStereo: false)
        }
        XCTAssertEqual(plan(nil), .preview(stereo: false)); XCTAssertEqual(plan(true), .glasses(sideBySide: true))
        XCTAssertEqual(plan(false), .glasses(sideBySide: false)); XCTAssertEqual(plan(true, sw: true), .preview(stereo: false))
        XCTAssertEqual(plan(true, paused: true), .paused); XCTAssertEqual(plan(nil, paused: true), .preview(stereo: false))
    }
}
