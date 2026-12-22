import CoreVideo
import Foundation
import Metal
import StereoKit
import simd

/// Holds the newest picture of one panel. `submit` may be called from any thread.
///
/// The IOSurface is read directly by the GPU, never by the CPU. Because an IOSurface cannot have mipmaps,
/// each *new* picture costs one GPU blit plus mip generation; an unchanged panel costs nothing.
public final class PanelSurface: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var width = 0
    // Render thread only.
    fileprivate(set) var texture: MTLTexture?
    public private(set) var uploads = 0

    public init() {}

    /// Must be 32BGRA and backed by an IOSurface. Kept until the GPU has copied it.
    public func submit(_ image: CVPixelBuffer) { lock.withLock { pending = image; width = CVPixelBufferGetWidth(image) } }

    /// Width of the newest picture.
    public var pixelWidth: Int { lock.withLock { width } }

    fileprivate func takePending() -> CVPixelBuffer? {
        lock.withLock { defer { pending = nil }; return pending }
    }

    fileprivate func upload(_ image: CVPixelBuffer, device: MTLDevice, blit: MTLBlitCommandEncoder) {
        guard let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let source = device.makeTexture(descriptor: d, iosurface: surface, plane: 0) else { return }
        if texture?.width != w || texture?.height != h {
            let m = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: true)
            m.usage = .shaderRead
            m.storageMode = .private
            texture = device.makeTexture(descriptor: m)
        }
        guard let texture else { return }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, to: texture, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        uploads += 1
    }
}

public struct ScenePanel: Sendable {
    public var id: UUID
    public var geometry: PanelGeometry
    public var surface: PanelSurface
    public init(id: UUID, geometry: PanelGeometry, surface: PanelSurface) {
        self.id = id; self.geometry = geometry; self.surface = surface
    }
}

public struct DeskScene: Sendable {
    public var panels: [ScenePanel] = []
    public var environment = EnvironmentOptions()
    public init(panels: [ScenePanel] = [], environment: EnvironmentOptions = EnvironmentOptions()) {
        self.panels = panels; self.environment = environment
    }
}

public struct ViewState: Sendable {
    public var position: SIMD3<Float> = .zero
    public var orientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    public var sideBySide = true
    /// 0...1 per panel.
    public var highlights: [UUID: Float] = [:]
    public init(position: SIMD3<Float> = .zero, orientation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                sideBySide: Bool = true, highlights: [UUID: Float] = [:]) {
        self.position = position; self.orientation = orientation; self.sideBySide = sideBySide; self.highlights = highlights
    }
}

/// Layouts of these two must match Shaders.swift.
private struct PanelUniforms {
    var mvp: simd_float4x4
    var size: SIMD2<Float>
    var bendRadius: Float
    var highlight: Float
    var corner: Float
    var ring: Float
    var segments: UInt32
    var opacity: Float
}

private struct EnvUniforms {
    var headToWorld: simd_float4x4
    var eye: SIMD4<Float>
    var tangent: SIMD2<Float>
    var gradient: Float
    var stars: Float
    var grid: Float
    var floorY: Float
}

public enum DeskError: LocalizedError {
    case noMetal
    public var errorDescription: String? { "这台 Mac 没有可用的 Metal 图形设备。" }
}

public final class DeskRenderer {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public var camera = StereoCamera()
    private let panelPipeline: MTLRenderPipelineState
    private let envPipeline: MTLRenderPipelineState

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw DeskError.noMetal }
        self.device = device; self.queue = queue
        let library = try device.makeLibrary(source: Shaders.source, options: nil)
        func pipeline(_ v: String, _ f: String, blend: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: v)
            d.fragmentFunction = library.makeFunction(name: f)
            let c = d.colorAttachments[0]!
            c.pixelFormat = Self.pixelFormat
            c.isBlendingEnabled = blend // premultiplied
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: d)
        }
        panelPipeline = try pipeline("panelVertex", "panelFragment", blend: true)
        envPipeline = try pipeline("envVertex", "envFragment", blend: false)
    }

    /// Records one frame. The caller commits.
    public func encode(_ scene: DeskScene, _ view: ViewState, into target: MTLTexture, commands: MTLCommandBuffer) {
        let fresh = scene.panels.compactMap { p in p.surface.takePending().map { (p.surface, $0) } }
        if !fresh.isEmpty, let blit = commands.makeBlitCommandEncoder() {
            for (surface, image) in fresh { surface.upload(image, device: device, blit: blit) }
            blit.endEncoding()
            // ScreenCaptureKit may reuse the surface as soon as it is released.
            commands.addCompletedHandler { _ in withExtendedLifetime(fresh) {} }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        // Far to near, so nearer panels cover further ones without a depth buffer.
        let ordered = scene.panels
            .map { (panel: $0, distance: simd_length($0.geometry.center - view.position)) }
            .sorted { $0.distance > $1.distance }
        var camera = camera
        if !view.sideBySide { camera.eyeSeparation = 0 }
        let projection = camera.projection
        let env = scene.environment

        for eye in view.sideBySide ? StereoCamera.Eye.allCases : [.left] {
            let v = StereoCamera.viewport(eye, width: Double(target.width), height: Double(target.height), sideBySide: view.sideBySide)
            enc.setViewport(MTLViewport(originX: v.x, originY: v.y, width: v.width, height: v.height, znear: 0, zfar: 1))
            let worldToEye = camera.view(eye, position: view.position, orientation: view.orientation)

            if env.gradient || env.stars || env.grid {
                var u = EnvUniforms(headToWorld: simd_float4x4(view.orientation), eye: worldToEye.inverse.columns.3,
                                    tangent: SIMD2(1 / projection.columns.0.x, 1 / projection.columns.1.y),
                                    gradient: env.gradient ? 1 : 0, stars: env.stars ? 1 : 0, grid: env.grid ? 1 : 0, floorY: -1.2)
                enc.setRenderPipelineState(envPipeline)
                enc.setFragmentBytes(&u, length: MemoryLayout<EnvUniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }

            enc.setRenderPipelineState(panelPipeline)
            for (panel, distance) in ordered {
                guard let texture = panel.surface.texture else { continue }
                let g = panel.geometry
                let pixel = distance / EyePixels.perTangent
                let segments = g.bendRadius > 0 ? 64 : 1
                var u = PanelUniforms(mvp: projection * worldToEye * g.modelMatrix, size: g.size, bendRadius: g.bendRadius,
                                      highlight: view.highlights[panel.id] ?? 0, corner: 8 * pixel, ring: 3 * pixel,
                                      segments: UInt32(segments), opacity: 1)
                enc.setVertexBytes(&u, length: MemoryLayout<PanelUniforms>.stride, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<PanelUniforms>.stride, index: 0)
                enc.setFragmentTexture(texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (segments + 1))
            }
        }
        enc.endEncoding()
    }
}
