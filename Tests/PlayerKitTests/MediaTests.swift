import AVFoundation
import ImageIO
import StereoKit
import SwiftUI
import VideoToolbox
import XCTest
@testable import PlayerKit

/// Leaves nothing in ~/Library/Preferences.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey k: String) -> Any? { values[k] }
    override func set(_ v: Any?, forKey k: String) { values[k] = v }
    override func set(_ v: Float, forKey k: String) { values[k] = v }
}

/// Synthesised media, rendered off screen. No window is ever shown.
@MainActor final class MediaTests: XCTestCase {
    typealias RGB = SIMD3<Int>
    let red = RGB(220, 30, 30), green = RGB(30, 200, 40), blue = RGB(30, 40, 220), yellow = RGB(210, 200, 30)
    var folder: URL!
    var renderer: StereoRenderer!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("player-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        renderer = try StereoRenderer()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: Making media

    func cg(_ c: RGB) -> CGColor { CGColor(srgbRed: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255, alpha: 1) }

    /// Blocks are (rect with y down in 0...1, colour).
    func paint(_ ctx: CGContext, _ w: Int, _ h: Int, _ blocks: [(CGRect, RGB)]) {
        for (r, c) in blocks {
            ctx.setFillColor(cg(c))
            ctx.fill(CGRect(x: r.minX * CGFloat(w), y: (1 - r.maxY) * CGFloat(h), width: r.width * CGFloat(w), height: r.height * CGFloat(h)))
        }
    }

    func image(_ w: Int, _ h: Int, _ blocks: [(CGRect, RGB)]) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        paint(ctx, w, h, blocks)
        return ctx.makeImage()!
    }

    func buffer(_ w: Int, _ h: Int, _ blocks: [(CGRect, RGB)]) -> CVPixelBuffer {
        var b: CVPixelBuffer!
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        paint(ctx, w, h, blocks)
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    let leftHalf = CGRect(x: 0, y: 0, width: 0.5, height: 1), rightHalf = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    let topHalf = CGRect(x: 0, y: 0, width: 1, height: 0.5), bottomHalf = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)

    func write(_ images: [CGImage], _ name: String, type: UTType, properties: [[CFString: Any]] = []) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let d = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil))
        for (i, im) in images.enumerated() { CGImageDestinationAddImage(d, im, (properties.isEmpty ? nil : properties[i]) as CFDictionary?) }
        XCTAssertTrue(CGImageDestinationFinalize(d))
        return url
    }

    /// `frame(second)` gives one picture, or two for MV-HEVC. One frame per 1/10 s.
    func writeVideo(_ name: String, _ w: Int, _ h: Int, frames: Int = 20, stereo: Bool = false, transform: CGAffineTransform = .identity,
                    disparity: Int = 0, frame: @escaping (Int) -> [CVPixelBuffer]) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String: Any] = [AVVideoCodecKey: stereo ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
                                       AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                                                   AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if stereo {
            settings[AVVideoCompressionPropertiesKey] = [
                kVTCompressionPropertyKey_MVHEVCVideoLayerIDs: [0, 1],
                kVTCompressionPropertyKey_MVHEVCViewIDs: [0, 1],
                kVTCompressionPropertyKey_MVHEVCLeftAndRightViewIDs: [0, 1],
                kVTCompressionPropertyKey_HasLeftStereoEyeView: true,
                kVTCompressionPropertyKey_HasRightStereoEyeView: true,
                kVTCompressionPropertyKey_HorizontalDisparityAdjustment: disparity,
            ] as [CFString: Any]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        let single = stereo ? nil : AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        let tagged = stereo ? AVAssetWriterInputTaggedPixelBufferGroupAdaptor(assetWriterInput: input) : nil
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MediaError("writer") }
                try await Task.sleep(for: .milliseconds(2))
            }
            let t = CMTime(value: CMTimeValue(i), timescale: 10), p = frame(i)
            if let single { XCTAssertTrue(single.append(p[0], withPresentationTime: t)) }
            else {
                XCTAssertTrue(tagged!.appendTaggedBuffers([
                    CMTaggedBuffer(tags: [.videoLayerID(0), .stereoView(.leftEye)], pixelBuffer: p[0]),
                    CMTaggedBuffer(tags: [.videoLayerID(1), .stereoView(.rightEye)], pixelBuffer: p[1]),
                ], withPresentationTime: t))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    // MARK: Checking pixels

    func pixel(_ im: CGImage, _ x: Double, _ y: Double) -> RGB {
        let d = CFDataGetBytePtr(im.dataProvider!.data)!, o = Int(y * Double(im.height)) * im.bytesPerRow + Int(x * Double(im.width)) * 4
        return RGB(Int(d[o + 2]), Int(d[o + 1]), Int(d[o]))
    }

    func expect(_ im: CGImage, _ x: Double, _ y: Double, _ c: RGB, tolerance: Int = 3, file: StaticString = #filePath, line: UInt = #line) {
        let p = pixel(im, x, y), d = p &- c
        XCTAssertLessThanOrEqual(max(abs(d.x), abs(d.y), abs(d.z)), tolerance, "(\(x), \(y)) is \(p), expected \(c)", file: file, line: line)
    }

    /// The middle and near the corners of each eye's picture.
    func expectEyes(_ im: CGImage, _ left: RGB, _ right: RGB, tolerance: Int = 3, file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(0.5, 0.5), (0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9)] {
            expect(im, x / 2, y, left, tolerance: tolerance, file: file, line: line)
            expect(im, 0.5 + x / 2, y, right, tolerance: tolerance, file: file, line: line)
        }
    }

    // MARK: Images

    func testSideBySideImage() async throws {
        let url = try write([image(1280, 360, [(leftHalf, red), (rightHalf, green)])], "a_FSBS.png", type: .png)
        let im = try await Headless.render(url)
        XCTAssertEqual(im.width, 3840)
        expectEyes(im, red, green)
        expect(im, 0.002, 0.5, .zero)
        var s = ScreenSettings()
        s.swapEyes = true
        let swapped = try await Headless.render(url, settings: s)
        expectEyes(swapped, green, red)
        let single = try await Headless.render(url, mode: .single)
        XCTAssertEqual(single.width, 1920)
        expect(single, 0.1, 0.5, red); expect(single, 0.9, 0.5, red)
        let flat = try await Headless.render(url, layout: .mono)
        expect(flat, 0.1, 0.5, red); expect(flat, 0.4, 0.5, green); expect(flat, 0.6, 0.5, red); expect(flat, 0.9, 0.5, green)
    }

    func testNoColourLeaksAcrossTheSeamWhenShrunk() async throws {
        // Large picture, small screen: deep mip levels.
        let url = try write([image(4096, 1152, [(leftHalf, red), (rightHalf, green)])], "big_FSBS.png", type: .png)
        var s = ScreenSettings()
        s.width = 0.5
        let im = try await Headless.render(url, settings: s)
        for x in stride(from: 0.0, to: 0.5, by: 0.0005) { XCTAssertLessThanOrEqual(pixel(im, x, 0.5).y, red.y + 3, "left eye at \(x)") }
        for x in stride(from: 0.5, to: 1.0, by: 0.0005) { XCTAssertLessThanOrEqual(pixel(im, x, 0.5).x, green.x + 3, "right eye at \(x)") }
    }

    func testHalfSideBySideAndTopBottomKeepShape() async throws {
        let sbs = try write([image(640, 360, [(leftHalf, red), (rightHalf, green)])], "a_HSBS.png", type: .png)
        expectEyes(try await Headless.render(sbs), red, green)
        let ou = try write([image(640, 360, [(topHalf, red), (bottomHalf, green)])], "a_HOU.png", type: .png)
        expectEyes(try await Headless.render(ou), red, green)
        let full = try write([image(640, 720, [(topHalf, red), (bottomHalf, green)])], "a_FOU.png", type: .png)
        expectEyes(try await Headless.render(full), red, green)
    }

    func testDepthMovesTheEyesApart() async throws {
        // A yellow bar in the middle of both eyes.
        let bar = { (x: Double) in CGRect(x: x + 0.225, y: 0, width: 0.05, height: 1) }
        let url = try write([image(1280, 360, [(whole, blue), (bar(0), yellow), (bar(0.5), yellow)])], "bar_FSBS.png", type: .png)
        func centre(_ im: CGImage, eye: Int) -> Double {
            let xs = (0..<1920).filter { pixel(im, (Double($0 + eye * 1920) + 0.5) / 3840, 0.5).x > 120 }
            return Double(xs.reduce(0, +)) / Double(xs.count)
        }
        var s = ScreenSettings()
        let before = try await Headless.render(url, settings: s)
        s.depth = 0.04
        let after = try await Headless.render(url, settings: s)
        // Further away: the left eye's picture moves left, the right eye's moves right, by 2 % of the width each.
        let step = 0.02 * Double(s.width / ScreenSettings.fillWidth(distance: s.distance)) * 1920
        XCTAssertEqual(centre(after, eye: 0) - centre(before, eye: 0), -step, accuracy: 1.5)
        XCTAssertEqual(centre(after, eye: 1) - centre(before, eye: 1), step, accuracy: 1.5)
    }

    func testStereoHEIC() async throws {
        func props(left: Bool) -> [CFString: Any] {
            [kCGImagePropertyGroups: [kCGImagePropertyGroupIndex: 0, kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
                                      (left ? kCGImagePropertyGroupImageIsLeftImage : kCGImagePropertyGroupImageIsRightImage): true,
                                      kCGImagePropertyGroupImageDisparityAdjustment: 200] as [CFString: Any]]
        }
        // Right first, so that taking the pictures in file order would fail.
        let url = try write([image(640, 360, [(whole, green)]), image(640, 360, [(whole, red)])], "IMG_1.heic", type: .heic,
                            properties: [props(left: false), props(left: true)])
        let item = try await MediaLoader.open(url, renderer: renderer)
        XCTAssertEqual(item.info.detection.layout, .pair)
        XCTAssertTrue(item.info.hasPair)
        XCTAssertEqual(item.info.depth, 0.02, accuracy: 1e-5)
        expectEyes(try await Headless.render(url), red, green, tolerance: 6)
        let flat = try await Headless.render(url, layout: .mono)
        expectEyes(flat, red, red, tolerance: 6)
    }

    func testFlatPortraitImageWithOrientation() async throws {
        // Stored sideways: orientation 6 turns the left edge to the top.
        let url = try write([image(640, 360, [(leftHalf, red), (rightHalf, green)])], "p.jpg", type: .jpeg, properties: [[kCGImagePropertyOrientation: 6]])
        let item = try await MediaLoader.open(url, renderer: renderer)
        XCTAssertEqual(item.info.size, CGSize(width: 360, height: 640))
        XCTAssertEqual(item.info.detection.layout, .mono)
        let im = try await Headless.render(url, mode: .single)
        expect(im, 0.5, 0.2, red, tolerance: 6)
        expect(im, 0.5, 0.8, green, tolerance: 6)
        expect(im, 0.2, 0.5, .zero)
    }

    func testPanoramaIsNotTakenForSideBySide() async throws {
        let pano = try write([image(1280, 360, [(leftHalf, red), (topHalf, green), (rightHalf, blue)])], "pano.png", type: .png)
        let p = try await MediaLoader.open(pano, renderer: renderer)
        XCTAssertEqual(p.info.detection.layout, .mono)
        let quarter = { (x: Double) in CGRect(x: x + 0.1, y: 0.3, width: 0.2, height: 0.4) }
        let sbs = try write([image(1280, 360, [(whole, blue), (quarter(0), yellow), (quarter(0.5), yellow)])], "unnamed.png", type: .png)
        let s = try await MediaLoader.open(sbs, renderer: renderer)
        XCTAssertEqual(s.info.detection.layout, .sbsFull)
    }

    // MARK: Video

    func testSideBySideVideoAndSeek() async throws {
        let first = [buffer(1280, 360, [(leftHalf, red), (rightHalf, green)])], second = [buffer(1280, 360, [(leftHalf, blue), (rightHalf, yellow)])]
        let url = try await writeVideo("clip.mov", 1280, 360) { $0 < 10 ? first : second }
        let item = try await MediaLoader.open(url, renderer: renderer)
        XCTAssertEqual(item.info.detection.layout, .sbsFull)
        XCTAssertEqual(item.info.duration, 2, accuracy: 0.11)
        expectEyes(try await Headless.render(url, seconds: 0.5), red, green, tolerance: 14)
        expectEyes(try await Headless.render(url, seconds: 1.5), blue, yellow, tolerance: 14)
    }

    func testRotatedFlatVideo() async throws {
        let b = [buffer(640, 360, [(leftHalf, red), (rightHalf, green)])]
        let url = try await writeVideo("up.mov", 640, 360, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 360, ty: 0)) { _ in b }
        let im = try await Headless.render(url, mode: .single, seconds: 0.5)
        expect(im, 0.5, 0.2, red, tolerance: 14)
        expect(im, 0.5, 0.8, green, tolerance: 14)
        expect(im, 0.2, 0.5, .zero)
    }

    private func spatial() async throws -> URL {
        try XCTSkipUnless(VTIsStereoMVHEVCEncodeSupported() && VTIsStereoMVHEVCDecodeSupported(), "no MV-HEVC on this Mac")
        let a = [buffer(1280, 720, [(whole, red)]), buffer(1280, 720, [(whole, green)])]
        let b = [buffer(1280, 720, [(whole, blue)]), buffer(1280, 720, [(whole, yellow)])]
        return try await writeVideo("spatial.mov", 1280, 720, stereo: true, disparity: 200) { $0 < 10 ? a : b }
    }

    func testSpatialVideo() async throws {
        let url = try await spatial()
        let item = try await MediaLoader.open(url, renderer: renderer)
        XCTAssertEqual(item.info.detection.layout, .pair)
        XCTAssertEqual(item.info.depth, 0.02, accuracy: 1e-5)
        expectEyes(try await Headless.render(url, seconds: 0.5), red, green, tolerance: 14)
        expectEyes(try await Headless.render(url, seconds: 1.5), blue, yellow, tolerance: 14)
    }

    // MARK: The model, as the app uses it

    private func model() -> PlayerModel {
        let m = PlayerModel(renderer: renderer, defaults: MemoryDefaults(), spaceWalkerRunning: false)
        m.setVolume(0)
        return m
    }

    private func wait(_ what: String, _ m: PlayerModel, seconds: Double = 8, until done: () throws -> Bool) async throws {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end {
            m.refresh()
            if try done() { return }
            try await Task.sleep(for: .milliseconds(11))
        }
        XCTFail("timed out: \(what)")
    }

    func testModelPlaysSpatialVideoToTheEndAndReplays() async throws {
        let url = try await spatial()
        let m = model()
        defer { m.shutdown() }
        m.open([url])
        var last: CGImage?
        var colours = Set<String>()
        try await wait("end of file", m) {
            last = try m.snapshot(mode: .sideBySide) ?? last
            if let last {
                let l = pixel(last, 0.25, 0.5), r = pixel(last, 0.75, 0.5)
                colours.insert(l.x > 128 ? (r.x < 128 && r.y > 128 ? "first" : "mixed") : (r.x > 128 && r.y > 128 ? "second" : "mixed"))
            }
            return m.error != nil || m.info != nil && !m.playing && m.time > 1.8
        }
        // Both eyes always changed together.
        XCTAssertEqual(colours, ["first", "second"])
        m.perform(.playPause)
        try await wait("replay from the start", m) { m.playing && m.time > 0.1 && m.time < 1 }
        m.perform(.playPause)
        XCTAssertFalse(m.playing)
        m.perform(.seek(-30)); m.perform(.seek(5)); m.perform(.seek(-0.5))
        try await wait("last of several seeks", m) {
            guard let im = try m.snapshot(mode: .sideBySide) else { return false }
            return abs(m.time - 1.5) < 0.11 && pixel(im, 0.25, 0.5).z > 128
        }
    }

    func testModelStepsThroughFolderAndReportsErrors() async throws {
        let a = try write([image(1280, 360, [(leftHalf, red), (rightHalf, green)])], "1_SBS_RL.png", type: .png)
        _ = try write([image(640, 360, [(whole, blue)])], "2.png", type: .png)
        let mkv = folder.appendingPathComponent("3.mkv")
        try Data([0x1a, 0x45, 0xdf, 0xa3] + [UInt8](repeating: 0, count: 500)).write(to: mkv)
        try Data(repeating: 7, count: 500).write(to: folder.appendingPathComponent("4.mp4"))
        let m = model()
        defer { m.shutdown() }
        m.open([a])
        try await wait("first", m) { m.info != nil }
        XCTAssertTrue(m.settings.swapEyes)
        expectEyes(try XCTUnwrap(m.snapshot(mode: .sideBySide)), green, red)
        m.perform(.layout(.pair))
        XCTAssertEqual(m.layout, .sbsFull, "no second picture to show")
        m.perform(.layout(.mono))
        XCTAssertEqual(m.layout, .mono)
        m.perform(.next)
        try await wait("second", m) { m.info?.url.lastPathComponent == "2.png" }
        XCTAssertFalse(m.settings.swapEyes)
        XCTAssertNil(m.layoutOverride)
        expectEyes(try XCTUnwrap(m.snapshot(mode: .sideBySide)), blue, blue)
        m.perform(.next)
        try await wait("mkv error", m) { m.error != nil }
        XCTAssertTrue(m.error!.contains("AVFoundation") && m.error!.contains("ffmpeg"), m.error!)
        XCTAssertNil(try m.snapshot(mode: .sideBySide), "the previous picture must not stay up")
        m.perform(.next)
        try await wait("broken mp4", m) { m.error?.contains("4.mp4") == true }
        m.perform(.next)
        try await wait("wrapped", m) { m.info?.url.lastPathComponent == a.lastPathComponent }
    }

    func testDrawsIntoALayerThatIsOnNoScreen() async throws {
        let url = try write([image(1280, 360, [(leftHalf, red), (rightHalf, green)])], "a_FSBS.png", type: .png)
        let m = model()
        defer { m.shutdown() }
        let layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = StereoRenderer.format
        layer.drawableSize = CGSize(width: 1120, height: 315)
        m.draw(to: layer, hostTime: CACurrentMediaTime())
        m.open([url])
        try await wait("open", m) { m.info != nil }
        // More than a layer has drawables: they must come back.
        for _ in 0..<8 { m.markDirty(); m.draw(to: layer, hostTime: CACurrentMediaTime()) }
    }

    /// Lays the panel out without showing it. Set PANEL_PNG to keep a picture for review.
    func testControlPanelLaysOut() async throws {
        let url = try await spatial()
        let m = model()
        defer { m.shutdown() }
        m.open([url])
        try await wait("open", m) { m.info != nil }
        m.perform(.playPause)
        if ProcessInfo.processInfo.environment["PANEL_SPACEWALKER"] != nil { m.update(glasses: true, spaceWalker: true, presentation: .preview) }
        let v = NSHostingView(rootView: ControlPanel(model: m).background(Color(nsColor: .windowBackgroundColor)))
        v.frame.size = v.fittingSize
        v.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(v.frame.height, 300)
        XCTAssertLessThan(v.frame.height, 800)
        guard let path = ProcessInfo.processInfo.environment["PANEL_PNG"] else { return }
        try await Task.sleep(for: .milliseconds(200))
        let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
