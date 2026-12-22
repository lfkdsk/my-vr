import CoreVideo
import ImageIO
import Metal
import MetalKit
import simd
import StereoKit

/// One decoded picture on the GPU.
public struct StereoFrame {
    var left: MTLTexture
    /// Only for `.pair`.
    var right: MTLTexture?
    var displayToBuffer = matrix_identity_float3x3
    /// Pixels as displayed, after rotation.
    var displaySize: SIMD2<Float>
    /// Keeps video memory from being reused while the GPU reads it.
    var owners: [AnyObject] = []
}

public final class StereoRenderer {
    static let format = MTLPixelFormat.bgra8Unorm
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var cache: CVMetalTextureCache?

    private struct Uniforms {
        var transform: simd_float4x4
        var displayToBuffer: simd_float3x3
        var rect: SIMD4<Float>
        var eyePixels: SIMD2<Float>
        var shift: Float
        var margin: Float
    }

    // SwiftPM on the command line does not compile .metal files.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float4x4 transform; float3x3 displayToBuffer; float4 rect; float2 eyePixels; float shift; float margin; };
    struct V { float4 position [[position]]; float2 uv; };
    vertex V screenVertex(uint i [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 c = float2(i & 1, i >> 1);
        V o;
        o.position = u.transform * float4(c.x * 2 - 1, 1 - c.y * 2, 0, 1);
        o.uv = c;
        return o;
    }
    fragment float4 screenFragment(V in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                                   texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
        // Shifting uncovers a strip in one eye only; hide it in both, or it flickers between the eyes.
        float2 d = min(in.uv - float2(u.margin, 0), 1 - in.uv - float2(u.margin, 0));
        float2 cover = saturate(d / max(fwidth(in.uv), 1e-6) + 0.5);
        float2 e = in.uv + float2(u.shift, 0);
        float2 b = (u.displayToBuffer * float3(u.rect.xy + e * u.rect.zw, 1)).xy;
        float lod = t.calculate_clamped_lod(s, b);
        // Never filter across the seam between the eyes.
        float2 m = min(0.5 * exp2(ceil(lod)) / u.eyePixels, 0.5);
        e = clamp(e, m, 1 - m);
        b = (u.displayToBuffer * float3(u.rect.xy + e * u.rect.zw, 1)).xy;
        return float4(t.sample(s, b, level(lod)).rgb * cover.x * cover.y, 1);
    }
    """

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw MediaError("这台 Mac 没有可用的 Metal 显卡") }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "screenVertex")
        d.fragmentFunction = library.makeFunction(name: "screenFragment")
        d.colorAttachments[0].pixelFormat = Self.format
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear; s.magFilter = .linear; s.mipFilter = .linear
        s.sAddressMode = .clampToEdge; s.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: s)!
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    func texture(_ image: CGImage) throws -> MTLTexture {
        let w = image.width, h = image.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: true)
        d.usage = [.shaderRead]
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let t = device.makeTexture(descriptor: d) else { throw MediaError("图片太大,内存不足") }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ctx.data!, bytesPerRow: w * 4)
        if t.mipmapLevelCount > 1, let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: t)
            blit.endEncoding()
            cb.commit()
        }
        return t
    }

    func texture(_ buffer: CVPixelBuffer) -> (texture: MTLTexture, owner: AnyObject)? {
        guard let cache else { return nil }
        var out: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, Self.format, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &out)
        guard let out, let t = CVMetalTextureGetTexture(out) else { return nil }
        return (t, out)
    }

    /// Draws into `target`, black where there is no picture.
    func encode(_ frame: StereoFrame?, layout: StereoLayout, settings: ScreenSettings, head: simd_quatf,
                mode: OutputMode, target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { enc.endEncoding() }
        let area = ScreenGeometry.fit(mode: mode, in: CGSize(width: target.width, height: target.height))
        guard let frame, area.width >= 2, area.height >= 1 else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentSamplerState(sampler, index: 0)
        for eye in mode == .sideBySide ? StereoCamera.Eye.allCases : [.left] {
            let v = StereoCamera.viewport(eye, width: area.width, height: area.height, sideBySide: mode == .sideBySide)
            let x = area.minX + v.x, y = area.minY + v.y
            enc.setViewport(MTLViewport(originX: x, originY: y, width: v.width, height: v.height, znear: 0, zfar: 1))
            enc.setScissorRect(MTLScissorRect(x: Int(x.rounded(.up)), y: Int(y), width: Int(v.width), height: Int(v.height)))
            let source: StereoCamera.Eye = settings.swapEyes ? (eye == .left ? .right : .left) : eye
            let rect = layout.sourceRect(source)
            let depth = layout.isStereo && mode == .sideBySide ? settings.depth : 0
            let aspect = layout.eyeAspect(frameAspect: frame.displaySize.x / frame.displaySize.y)
            var u = Uniforms(transform: ScreenGeometry.transform(eye: eye, mode: mode, settings: settings, aspect: aspect, head: head),
                             displayToBuffer: frame.displayToBuffer, rect: rect,
                             eyePixels: frame.displaySize * SIMD2(rect.z, rect.w),
                             shift: ScreenGeometry.shift(eye: eye, depth: depth), margin: abs(depth) / 2)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentTexture(layout == .pair && source == .right ? frame.right ?? frame.left : frame.left, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let owners = frame.owners
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(owners) {} }
    }

    /// Renders off screen, e.g. for tests and `--render`.
    public func image(_ frame: StereoFrame?, layout: StereoLayout, settings: ScreenSettings, mode: OutputMode,
                      head: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: CGSize? = nil) throws -> CGImage {
        let size = size ?? CGSize(width: mode == .sideBySide ? 3840 : 1920, height: 1080)
        let w = Int(size.width), h = Int(size.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { throw MediaError("无法创建渲染目标") }
        encode(frame, layout: layout, settings: settings, head: head, mode: mode, target: target, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        target.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}
