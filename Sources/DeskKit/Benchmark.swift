import CoreVideo
import Foundation
import Metal
import QuartzCore
import simd

/// Off-screen frame times with synthetic windows. Needs no permission and shows nothing.
public enum DeskBenchmark {
    public struct Result: Sendable {
        public var name: String
        public var cpu: [Double]
        public var gpu: [Double]
        public static func percentile(_ v: [Double], _ p: Double) -> Double {
            let s = v.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))]
        }
        public var summary: String {
            func f(_ v: [Double]) -> String { String(format: "中位 %.2f  P95 %.2f  最大 %.2f ms", Self.percentile(v, 0.5), Self.percentile(v, 0.95), v.max() ?? 0) }
            return "\(name)\n  CPU \(f(cpu))\n  GPU \(f(gpu))"
        }
    }

    /// Text-like stripes, different per panel and per phase.
    public static func syntheticWindow(width: Int, height: Int, seed: Int) -> CVPixelBuffer? {
        guard let pb = PanelDrawing.makePixelBuffer(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let base = CVPixelBufferGetBaseAddress(pb)!, stride = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                var h = UInt32(truncatingIfNeeded: (x / 3) &* 73_856_093 ^ (y / 4) &* 19_349_663 ^ seed &* 83_492_791)
                h ^= h >> 13; h = h &* 1_274_126_177
                row[x] = 0xff000000 | ((y / 20) % 2 == 0 && h & 1 == 0 ? 0xe8e8e8 : 0x1c1e24)
            }
        }
        return pb
    }

    /// `panels` windows of 2560x1600 into 3840x1080.
    public static func run(panels count: Int = 6, frames: Int = 300, changing: Bool, curvature: Float = 0.5, paced: Bool = false) throws -> Result {
        let r = try DeskRenderer()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: DeskRenderer.pixelFormat, width: 3840, height: 1080, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .private
        guard let target = r.device.makeTexture(descriptor: d) else { throw DeskError.noMetal }
        let images = (0..<count).map { i in (0..<2).compactMap { syntheticWindow(width: 2560, height: 1600, seed: i * 2 + $0) } }
        let size = SIMD2<Float>(1280, 800)
        // Two tight rows at a reduced size, so that several panels fill the view at once.
        let placed = Arranger.arrange(Array(repeating: (PanelPlacement(scale: 0.6, curvature: curvature), size), count: count), style: .twoRows, gapDegrees: 1)
        let scene = DeskScene(panels: placed.map { ScenePanel(id: UUID(), geometry: PanelGeometry($0, contentSize: size), surface: PanelSurface()) },
                              environment: EnvironmentOptions(gradient: true, stars: true, grid: true))
        for (p, i) in zip(scene.panels, images) { p.surface.submit(i[0]) }
        var out = Result(name: "\(count) 个 2560x1600 面板，\(changing ? "每帧全部更新" : "内容不变")\(paced ? "，按 90 Hz 节奏" : "，连续渲染")", cpu: [], gpu: [])
        var next = CACurrentMediaTime()
        for f in 0..<frames + 10 {
            if paced { next += 1 / 90.0; let wait = next - CACurrentMediaTime(); if wait > 0 { usleep(UInt32(wait * 1e6)) } }
            if changing { for (p, i) in zip(scene.panels, images) { p.surface.submit(i[f % 2]) } }
            let start = CACurrentMediaTime()
            guard let c = r.queue.makeCommandBuffer() else { continue }
            let yaw = 0.3 * sin(Float(f) * 0.03)
            r.encode(scene, ViewState(orientation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)), highlights: [scene.panels[0].id: 1]), into: target, commands: c)
            c.commit()
            let cpu = CACurrentMediaTime() - start
            c.waitUntilCompleted()
            if f >= 10 { out.cpu.append(cpu * 1000); out.gpu.append((c.gpuEndTime - c.gpuStartTime) * 1000) }
        }
        return out
    }
}
