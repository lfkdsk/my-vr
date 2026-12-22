import AppKit
import CoreVideo
import Metal
import QuartzCore
import simd
import StereoKit
import SwiftUI
import XCTest
@testable import DeskKit

/// Everything here draws into textures; no window appears unless DESK_DISPLAY_TEST is set.
final class RenderTests: XCTestCase {
    struct Picture {
        var width: Int, height: Int, bytes: [UInt8]
        subscript(x: Int, y: Int) -> SIMD3<Int> { // r, g, b
            let i = (y * width + x) * 4
            return SIMD3(Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i]))
        }
        /// Centre and extents, relative to `x0`, of pixels where `test` holds.
        func blob(_ xs: Range<Int>, _ test: (SIMD3<Int>) -> Bool) -> (cx: Double, cy: Double, width: Int, height: Int, count: Int) {
            var sx = 0, sy = 0, n = 0, minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
            for y in 0..<height { for x in xs where test(self[x, y]) {
                sx += x - xs.lowerBound; sy += y; n += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            guard n > 0 else { return (0, 0, 0, 0, 0) }
            return (Double(sx) / Double(n) + 0.5, Double(sy) / Double(n) + 0.5, maxX - minX + 1, maxY - minY + 1, n)
        }
    }

    static func solid(_ w: Int, _ h: Int, _ rgb: UInt32) -> CVPixelBuffer { fill(w, h) { _, _ in rgb } }

    static func fill(_ w: Int, _ h: Int, _ f: (Int, Int) -> UInt32) -> CVPixelBuffer {
        let pb = PanelDrawing.makePixelBuffer(width: w, height: h)!
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        for y in 0..<h {
            let row = (CVPixelBufferGetBaseAddress(pb)! + y * CVPixelBufferGetBytesPerRow(pb)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<w { row[x] = 0xff000000 | f(x, y) }
        }
        return pb
    }

    static func panel(_ p: PanelPlacement, points: SIMD2<Float>, _ image: CVPixelBuffer) -> ScenePanel {
        let s = PanelSurface(); s.submit(image)
        return ScenePanel(id: UUID(), geometry: PanelGeometry(p, contentSize: points), surface: s)
    }

    static func render(_ scene: DeskScene, _ view: ViewState, width: Int = 3840, height: Int = 1080) throws -> Picture {
        let r = try DeskRenderer()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: DeskRenderer.pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .shared
        let t = r.device.makeTexture(descriptor: d)!, c = r.queue.makeCommandBuffer()!
        r.encode(scene, view, into: t, commands: c)
        c.commit(); c.waitUntilCompleted()
        XCTAssertNil(c.error)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        t.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return Picture(width: width, height: height, bytes: bytes)
    }

    let dark = EnvironmentOptions(gradient: false, stars: false, grid: false)
    func isRed(_ c: SIMD3<Int>) -> Bool { c.x > 128 && c.y < 100 && c.z < 100 }
    func isGreen(_ c: SIMD3<Int>) -> Bool { c.y > 128 && c.x < 100 && c.z < 100 }

    func testPerEyePlacementAndDisparity() throws {
        let scene = DeskScene(panels: [
            Self.panel(PanelPlacement(azimuth: -8, distance: 1), points: [200, 100], Self.solid(400, 200, 0xff0000)),
            Self.panel(PanelPlacement(azimuth: 8, distance: 4), points: [200, 100], Self.solid(400, 200, 0x00ff00)),
        ], environment: dark)
        let pic = try Self.render(scene, ViewState())
        let k = Double(EyePixels.perTangent)
        for (test, d, az) in [(isRed, 1.0, -8.0), (isGreen, 4.0, 8.0)] {
            let l = pic.blob(0..<1920, test), r = pic.blob(1920..<3840, test)
            XCTAssertGreaterThan(l.count, 1000); XCTAssertGreaterThan(r.count, 1000)
            let a = az * .pi / 180, depth = d * cos(a)
            XCTAssertEqual((l.cx + r.cx) / 2, 960 + k * tan(a), accuracy: 1.5)
            // Crossed disparity: the left eye sees it further right, by separation / depth.
            XCTAssertEqual(l.cx - r.cx, 0.063 / depth * k, accuracy: 1.5)
            XCTAssertEqual(l.cy, 540, accuracy: 1); XCTAssertEqual(r.cy, 540, accuracy: 1)
        }
        // Nothing but the two panels: black stays exactly black, so it is transparent.
        XCTAssertEqual(pic[5, 5], .zero); XCTAssertEqual(pic[1921, 1000], .zero); XCTAssertEqual(pic[960, 540], .zero)
    }

    func testMonoShowsOneCentredCopy() throws {
        let scene = DeskScene(panels: [Self.panel(PanelPlacement(), points: [300, 200], Self.solid(300, 200, 0xff0000))], environment: dark)
        let b = try Self.render(scene, ViewState(sideBySide: false), width: 1920).blob(0..<1920, isRed)
        XCTAssertEqual(b.cx, 960, accuracy: 0.6); XCTAssertEqual(b.width, 300, accuracy: 1); XCTAssertEqual(b.height, 200, accuracy: 1)
    }

    func testHeadTurnAndMove() throws {
        let scene = DeskScene(panels: [Self.panel(PanelPlacement(distance: 2), points: [200, 200], Self.solid(200, 200, 0xff0000))], environment: dark)
        let k = Double(EyePixels.perTangent)
        // Turning left moves the world right; looking up moves it down.
        let left = try Self.render(scene, ViewState(orientation: simd_quatf(angle: 0.1, axis: [0, 1, 0]), sideBySide: false), width: 1920).blob(0..<1920, isRed)
        XCTAssertEqual(left.cx, 960 + k * tan(0.1), accuracy: 2)
        let up = try Self.render(scene, ViewState(orientation: simd_quatf(angle: 0.1, axis: [1, 0, 0]), sideBySide: false), width: 1920).blob(0..<1920, isRed)
        XCTAssertEqual(up.cy, 540 + k * tan(0.1), accuracy: 2)
        // Moving right and closer.
        let moved = try Self.render(scene, ViewState(position: [0.2, 0, -1], sideBySide: false), width: 1920).blob(0..<1920, isRed)
        XCTAssertEqual(moved.cx, 960 - k * 0.2, accuracy: 2); XCTAssertEqual(moved.width, 400, accuracy: 3)
    }

    func testOneToOneIsPixelExactAndSRGBIsKept() throws {
        // Single-pixel checks with mid tones: any resampling or a wrong transfer curve changes them.
        func colour(_ x: Int, _ y: Int) -> UInt32 { (x + y) % 2 == 0 ? 0x2080c0 : 0xe0d010 }
        let scene = DeskScene(panels: [Self.panel(PanelPlacement(), points: [640, 400], Self.fill(640, 400, colour))], environment: dark)
        let pic = try Self.render(scene, ViewState(sideBySide: false), width: 1920)
        var worst = 0
        for y in stride(from: 20, to: 380, by: 7) { for x in stride(from: 20, to: 620, by: 7) {
            let c = pic[640 + x, 340 + y], e = colour(x, y)
            let d = SIMD3(Int(e >> 16 & 255), Int(e >> 8 & 255), Int(e & 255)) &- c
            worst = max(worst, abs(d.x), abs(d.y), abs(d.z))
        } }
        XCTAssertLessThanOrEqual(worst, 6)
    }

    func testRetinaCaptureShrinksToLinearAverage() throws {
        // 2x capture at 1 point per pixel. Black and white averaged in linear light is sRGB 188, not 128.
        let scene = DeskScene(panels: [Self.panel(PanelPlacement(), points: [640, 400], Self.fill(1280, 800) { x, y in (x + y) % 2 == 0 ? 0 : 0xffffff })], environment: dark)
        let pic = try Self.render(scene, ViewState(sideBySide: false), width: 1920)
        for (x, y) in [(960, 540), (800, 450), (1100, 600)] { XCTAssertEqual(pic[x, y].x, 188, accuracy: 6) }
    }

    func testCurvedPanelBendsTowardsViewer() throws {
        func widthAndSide(_ c: Float) throws -> (Int, Int) {
            let scene = DeskScene(panels: [Self.panel(PanelPlacement(curvature: c), points: [1400, 300], Self.solid(700, 150, 0xff0000))], environment: dark)
            let pic = try Self.render(scene, ViewState(sideBySide: false), width: 1920)
            let b = pic.blob(0..<1920, isRed), x = Int(b.cx) - b.width / 2 + 12
            return (b.width, pic.blob(x..<x + 1, isRed).height)
        }
        let flat = try widthAndSide(0), curved = try widthAndSide(1)
        XCTAssertEqual(flat.0, 1400, accuracy: 3); XCTAssertEqual(flat.1, 300, accuracy: 3)
        // Arc of 1400 / k rad seen from its centre: tan stretches it, and the edges are 1 / cos taller.
        let half = Double(700 / EyePixels.perTangent)
        XCTAssertEqual(Double(curved.0), 2 * tan(half) * Double(EyePixels.perTangent), accuracy: 4)
        XCTAssertEqual(Double(curved.1), 300 / cos(half), accuracy: 5)
    }

    func testNearPanelCoversFarAndHighlightFramesOnlyGazed() throws {
        let far = Self.panel(PanelPlacement(distance: 4), points: [500, 400], Self.solid(100, 80, 0x00ff00))
        let near = Self.panel(PanelPlacement(distance: 1), points: [200, 150], Self.solid(100, 80, 0xff0000))
        for panels in [[near, far], [far, near]] {
            // Resubmit: a new renderer means new textures.
            near.surface.submit(Self.solid(100, 80, 0xff0000)); far.surface.submit(Self.solid(100, 80, 0x00ff00))
            let pic = try Self.render(DeskScene(panels: panels, environment: dark), ViewState(sideBySide: false, highlights: [far.id: 1]), width: 1920)
            XCTAssertTrue(isRed(pic[960, 540])); XCTAssertTrue(isGreen(pic[960, 400]))
            let blue: (SIMD3<Int>) -> Bool = { $0.z > 200 && $0.x < 120 }
            let ring = pic.blob(0..<1920, blue)
            XCTAssertGreaterThan(ring.width, 500); XCTAssertLessThan(ring.width, 516)
        }
    }

    func testUnchangedContentIsNotUploadedAgain() throws {
        let r = try DeskRenderer(), p = Self.panel(PanelPlacement(), points: [100, 100], Self.solid(100, 100, 0xff0000))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: DeskRenderer.pixelFormat, width: 64, height: 64, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .private
        let t = r.device.makeTexture(descriptor: d)!
        func frame() { let c = r.queue.makeCommandBuffer()!; r.encode(DeskScene(panels: [p]), ViewState(sideBySide: false), into: t, commands: c); c.commit(); c.waitUntilCompleted() }
        for _ in 0..<5 { frame() }
        XCTAssertEqual(p.surface.uploads, 1)
        p.surface.submit(Self.solid(120, 90, 0x00ff00)); p.surface.submit(Self.solid(100, 100, 0x00ff00)); frame(); frame()
        XCTAssertEqual(p.surface.uploads, 2)
    }

    func testEnvironmentIsDarkAndFloorHasDepth() throws {
        let grad = try Self.render(DeskScene(environment: EnvironmentOptions()), ViewState())
        XCTAssertLessThan(stride(from: 0, to: grad.bytes.count, by: 4).map { Int(max(grad.bytes[$0], grad.bytes[$0 + 1], grad.bytes[$0 + 2])) }.max()!, 40)
        let all = try Self.render(DeskScene(environment: EnvironmentOptions(gradient: false, stars: true, grid: true)), ViewState(orientation: simd_quatf(angle: -0.35, axis: [1, 0, 0])))
        func lit(_ xs: Range<Int>) -> Int { all.blob(xs) { $0.z > 40 }.count }
        XCTAssertGreaterThan(lit(0..<1920), 500)
        XCTAssertNotEqual(Array(all.bytes[(900 * 3840 * 4)..<(900 * 3840 + 1920) * 4]), Array(all.bytes[(900 * 3840 + 1920) * 4..<(901 * 3840 * 4)]))
    }

    /// Fails only when far outside a 90 Hz frame; the printed numbers are the result.
    func testFrameTime() throws {
        for (changing, paced) in [(false, false), (true, false), (true, true)] {
            let r = try DeskBenchmark.run(frames: 200, changing: changing, paced: paced)
            print(r.summary)
            XCTAssertLessThan(DeskBenchmark.Result.percentile(r.gpu, 0.5), 11.1)
            XCTAssertLessThan(DeskBenchmark.Result.percentile(r.cpu, 0.5), 5)
        }
    }

    /// Writes pictures for a person to look at when DESK_SNAPSHOTS names a folder.
    @MainActor func testSnapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["DESK_SNAPSHOTS"] else { throw XCTSkip("DESK_SNAPSHOTS") }
        func write(_ rep: NSBitmapImageRep, _ name: String) throws {
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        var m = SystemMetrics(); m.cpu = 0.37; m.memoryUsed = 21 << 30; m.memoryTotal = 48 << 30; m.down = 3_400_000; m.up = 120_000
        let metrics = PanelDrawing.metrics(m, cpuHistory: (0..<60).map { 0.35 + 0.25 * sin(Double($0) / 5) })!
        let log = PanelDrawing.log((1...60).map { $0 % 7 == 0 ? "12:00:\($0) 警告：" + String(repeating: "这一行很长需要换行 long line ", count: 6) : "12:00:\($0) [info] frame \($0 * 90) ok" }, title: "app.log", exists: true)!
        let store = LayoutStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("desk-\(UUID()).json"))
        let sizes: [SIMD2<Float>] = [[900, 560], [440, 300], [700, 500]]
        let placed = Arranger.arrange(sizes.map { (PanelPlacement(curvature: 0.4), $0) }, style: .mainAndSides)
        let text = PanelDrawing.placeholder("等待窗口「文档」", size: CGSize(width: 700, height: 500))!
        let panels = zip(zip(placed, sizes), [log, metrics, text]).map { Self.panel($0.0, points: $0.1, $1) }
        let pic = try Self.render(DeskScene(panels: panels, environment: EnvironmentOptions(gradient: true, stars: true, grid: true)),
                                  ViewState(orientation: simd_quatf(angle: -0.2, axis: [0, 1, 0]), highlights: [panels[0].id: 1]))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3840, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 3840 * 4, bitsPerPixel: 32)!
        for i in 0..<3840 * 1080 {
            rep.bitmapData![i * 4] = pic.bytes[i * 4 + 2]; rep.bitmapData![i * 4 + 1] = pic.bytes[i * 4 + 1]
            rep.bitmapData![i * 4 + 2] = pic.bytes[i * 4]; rep.bitmapData![i * 4 + 3] = 255
        }
        try write(rep, "stereo.png")

        let model = try DeskModel(store: store)
        model.addMetrics(); model.addLog(URL(fileURLWithPath: "/tmp/app.log"))
        model.saveLayout("写代码"); model.notice = "视线没有落在任何面板上。"
        let host = NSHostingView(rootView: ControlView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: 860, height: 860)
        let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = host // never ordered in
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let b = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: b)
        try write(b, "control.png")
    }

    /// The real display link, in a tiny window behind everything on the built-in display. Never on the glasses, never active.
    @MainActor func testDisplayLink() throws {
        guard ProcessInfo.processInfo.environment["DESK_DISPLAY_TEST"] != nil else { throw XCTSkip("DESK_DISPLAY_TEST") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { CGDisplayIsBuiltin(($0.deviceDescription[key] as? NSNumber)?.uint32Value ?? 0) != 0 }) else { throw XCTSkip("no built-in display") }
        var read = 0
        let lock = NSLock()
        let loop = RenderLoop(renderer: try DeskRenderer(), head: HeadInput(orientation: { lock.withLock { read += 1 }; return simd_quatf(angle: 0, axis: [0, 1, 0]) }))
        let view = MetalView(layer: loop.layer)
        view.onResize = { loop.set(drawableSize: $0) }
        let panel = Self.panel(PanelPlacement(), points: [600, 400], Self.solid(600, 400, 0x202020))
        loop.set(scene: DeskScene(panels: [panel]))
        var stats: [FrameStats] = [], gaze: [UUID?] = []
        loop.onStats = { stats.append($0) }; loop.onGaze = { gaze.append($0) }
        let f = screen.visibleFrame
        let w = NSWindow(contentRect: NSRect(x: f.minX + 2, y: f.minY + 2, width: 32, height: 18), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = view; w.ignoresMouseEvents = true
        w.orderBack(nil)
        loop.start()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3.5))
        loop.stop(); w.orderOut(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let after = lock.withLock { read }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        print("display link:", stats, "drawable", loop.layer.drawableSize)
        XCTAssertGreaterThan(after, 100); XCTAssertEqual(lock.withLock { read }, after, "still drawing after stop")
        XCTAssertEqual(gaze, [panel.id])
    }
}
