import AVFoundation
import CoreMedia
import ImageIO
import simd
import VideoToolbox

public struct MediaError: LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct MediaInfo {
    public var url: URL
    public var isVideo: Bool
    /// Pixels as displayed.
    public var size: CGSize
    public var hasPair: Bool
    public var detection: LayoutDetection
    /// From the file, see `ScreenSettings.depth`.
    public var depth: Float = 0
    public var warning: String?
    public var duration: Double = 0
}

/// A file that is open. Use on the main thread.
@MainActor public protocol MediaItem: AnyObject {
    var info: MediaInfo { get }
    var player: AVPlayer? { get }
    /// The picture for a moment in host time, or nil when it has not changed since the last call.
    func newFrame(hostTime: CFTimeInterval) -> StereoFrame?
    func close()
}

public enum MediaLoader {
    @MainActor public static func open(_ url: URL, renderer: StereoRenderer) async throws -> MediaItem {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw MediaError("找不到文件,或没有权限读取:\(url.lastPathComponent)") }
        if Playlist.isImage(url) { return try await ImageItem.load(url, renderer: renderer) }
        return try await VideoItem.load(url, renderer: renderer)
    }
}

// MARK: - Images

@MainActor final class ImageItem: MediaItem {
    let info: MediaInfo
    let player: AVPlayer? = nil
    private var frame: StereoFrame?

    private init(info: MediaInfo, frame: StereoFrame) { self.info = info; self.frame = frame }

    func newFrame(hostTime: CFTimeInterval) -> StereoFrame? { defer { frame = nil }; return frame }
    func close() {}

    nonisolated static func load(_ url: URL, renderer: StereoRenderer) async throws -> ImageItem {
        let bad = MediaError("无法解码图片:\(url.lastPathComponent)")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { throw bad }
        let pair = stereoPair(source, url: url)
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        guard let left = decode(source, pair?.left ?? primary) else { throw bad }
        let right = pair.flatMap { decode(source, $0.right) }
        let size = CGSize(width: left.width, height: left.height)
        let detection = LayoutDetection.detect(metadata: right == nil ? .none : .pair, filename: url.lastPathComponent,
                                               frameAspect: Float(size.width / size.height)) { layout in
            guard let (luma, w, h) = smallLuma(left) else { return false }
            return HalfComparison.correlation(luma, width: w, height: h, layout: layout) > 0.6
        }
        let frame = StereoFrame(left: try renderer.texture(left), right: try right.map(renderer.texture),
                                displaySize: SIMD2(Float(left.width), Float(left.height)))
        let info = MediaInfo(url: url, isVideo: false, size: size, hasPair: right != nil, detection: detection,
                             depth: right == nil ? 0 : pair!.depth)
        return await ImageItem(info: info, frame: frame)
    }

    nonisolated private static func stereoPair(_ source: CGImageSource, url: URL) -> (left: Int, right: Int, depth: Float)? {
        let count = CGImageSourceGetCount(source)
        let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        for g in props?[kCGImagePropertyGroups] as? [[CFString: Any]] ?? [] {
            guard g[kCGImagePropertyGroupType] as? String == kCGImagePropertyGroupTypeStereoPair as String,
                  let l = g[kCGImagePropertyGroupImageIndexLeft] as? Int, let r = g[kCGImagePropertyGroupImageIndexRight] as? Int,
                  (0..<count).contains(l), (0..<count).contains(r) else { continue }
            let own = (CGImageSourceCopyPropertiesAtIndex(source, l, nil) as? [CFString: Any])?[kCGImagePropertyGroups]
            let inner = own as? [CFString: Any] ?? (own as? [[CFString: Any]])?.first
            let raw = (g[kCGImagePropertyGroupImageDisparityAdjustment] ?? inner?[kCGImagePropertyGroupImageDisparityAdjustment]) as? Double ?? 0
            return (l, r, clampDepth(raw / 10000))
        }
        // Camera MPO files hold left then right as two full pictures.
        if url.pathExtension.lowercased() == "mpo", count >= 2 { return (0, 1, 0) }
        return nil
    }

    /// Upright, and small enough for a texture.
    nonisolated private static func decode(_ source: CGImageSource, _ index: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 12288,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    nonisolated private static func smallLuma(_ image: CGImage) -> ([Float], Int, Int)? {
        let w = 64, h = 64
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (bytes.map { Float($0) / 255 }, w, h) : nil
    }
}

func clampDepth(_ d: Double) -> Float {
    min(max(Float(d), ScreenSettings.depthRange.lowerBound), ScreenSettings.depthRange.upperBound)
}

// MARK: - Video

@MainActor final class VideoItem: MediaItem {
    let info: MediaInfo
    let player: AVPlayer?
    private let renderer: StereoRenderer
    private let displayToBuffer: simd_float3x3
    private let itemOutput: AVPlayerItemVideoOutput?
    /// AVPlayerVideoOutput, which needs macOS 14.2.
    private let stereoOutput: AnyObject?
    private var lastStereoTime = CMTime.invalid

    private init(info: MediaInfo, asset: AVAsset, displayToBuffer: simd_float3x3, renderer: StereoRenderer) {
        self.info = info
        self.renderer = renderer
        self.displayToBuffer = displayToBuffer
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer()
        player.actionAtItemEnd = .pause
        let color: [String: any Sendable] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        if info.hasPair, #available(macOS 14.2, *) {
            let tags = [CMTag].stereoscopicForVideoOutput()
            let spec = AVVideoOutputSpecification(tagCollections: [tags])
            if #available(macOS 15.0, *) {
                spec.setOutputSettings([kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                                        kCVPixelBufferMetalCompatibilityKey as String: true,
                                        AVVideoColorPropertiesKey: color], for: tags)
            } else {
                spec.setOutputPixelBufferAttributes([kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                     kCVPixelBufferMetalCompatibilityKey as String: true], for: tags)
            }
            let output = AVPlayerVideoOutput(specification: spec)
            player.videoOutput = output
            stereoOutput = output
            itemOutput = nil
        } else {
            let output = AVPlayerItemVideoOutput(outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                AVVideoColorPropertiesKey: color,
            ])
            item.add(output)
            itemOutput = output
            stereoOutput = nil
        }
        player.replaceCurrentItem(with: item)
        self.player = player
    }

    func close() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }

    func newFrame(hostTime: CFTimeInterval) -> StereoFrame? {
        let host = CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000)
        let size = SIMD2(Float(info.size.width), Float(info.size.height))
        if let itemOutput {
            let time = itemOutput.itemTime(forHostTime: hostTime)
            guard itemOutput.hasNewPixelBuffer(forItemTime: time),
                  let buffer = itemOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
                  let t = renderer.texture(buffer) else { return nil }
            return StereoFrame(left: t.texture, displayToBuffer: displayToBuffer, displaySize: size, owners: [t.owner, buffer])
        }
        guard #available(macOS 14.2, *), let output = stereoOutput as? AVPlayerVideoOutput,
              let group = output.taggedBuffers(forHostTime: host), group.presentationTime != lastStereoTime else { return nil }
        var left: (texture: MTLTexture, owner: AnyObject)?, right = left
        var owners: [AnyObject] = []
        for b in group.taggedBufferGroup {
            guard case .pixelBuffer(let p) = b.buffer, let t = renderer.texture(p) else { continue }
            if b.tags.contains(where: { $0 == .stereoView(.leftEye) }) { left = t }
            else if b.tags.contains(where: { $0 == .stereoView(.rightEye) }) { right = t }
            owners += [t.owner, p]
        }
        guard let left, let right else { return nil }
        lastStereoTime = group.presentationTime
        return StereoFrame(left: left.texture, right: right.texture, displayToBuffer: displayToBuffer, displaySize: size, owners: owners)
    }

    static func load(_ url: URL, renderer: StereoRenderer) async throws -> VideoItem {
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw MediaError(unplayableMessage(url, detail: error.localizedDescription))
        }
        guard let track = tracks.first else {
            let audio = try? await asset.loadTracks(withMediaType: .audio)
            throw MediaError(audio?.isEmpty == false ? "\(url.lastPathComponent) 只有声音,没有画面" : unplayableMessage(url, detail: "没有找到视频轨道"))
        }
        let (formats, transform, natural, decodable) = try await track.load(.formatDescriptions, .preferredTransform, .naturalSize, .isDecodable)
        guard let format = formats.first, decodable, try await asset.load(.isPlayable) else {
            throw MediaError(unplayableMessage(url, detail: "系统无法解码视频编码 \(formats.first.map(codecName) ?? "未知")"))
        }
        guard try await !asset.load(.hasProtectedContent) else { throw MediaError("\(url.lastPathComponent) 有 DRM 版权保护,无法取得画面") }

        let shown = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: false)
        let geometry = ScreenGeometry.displayToBuffer(preferredTransform: transform, natural: shown.width > 0 ? shown : natural)
        var warnings: [String] = []
        var pair = try await track.load(.mediaCharacteristics).contains(.containsStereoMultiviewVideo)
        if pair {
            var supported = VTIsStereoMVHEVCDecodeSupported()
            if #unavailable(macOS 14.2) { supported = false }
            if !supported { pair = false; warnings.append("这台 Mac 或系统版本不能解码空间视频的第二只眼,只能按 2D 显示") }
        }
        var metadata = LayoutMetadata.none
        func ext(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(format, extensionKey: key) }
        if #available(macOS 15.0, *) {
            switch ext(kCMFormatDescriptionExtension_ViewPackingKind) as? String {
            case kCMFormatDescriptionViewPackingKind_SideBySide as NSString as String: metadata = .sideBySide
            case kCMFormatDescriptionViewPackingKind_OverUnder as NSString as String: metadata = .overUnder
            default: break
            }
            if let projection = ext(kCMFormatDescriptionExtension_ProjectionKind) as? String,
               projection != kCMFormatDescriptionProjectionKind_Rectilinear as String {
                warnings.append("这是 VR180/360 或沉浸式视频,目前按平面显示,画面会变形")
            }
        }
        if pair { metadata = .pair }
        let info = MediaInfo(url: url, isVideo: true, size: geometry.displaySize, hasPair: pair,
                             detection: .detect(metadata: metadata, filename: url.lastPathComponent,
                                                frameAspect: Float(geometry.displaySize.width / geometry.displaySize.height)),
                             depth: pair ? clampDepth((ext(kCMFormatDescriptionExtension_HorizontalDisparityAdjustment) as? Double ?? 0) / 10000) : 0,
                             warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n"),
                             duration: try await asset.load(.duration).seconds)
        return VideoItem(info: info, asset: asset, displayToBuffer: geometry.matrix, renderer: renderer)
    }

    nonisolated private static func codecName(_ f: CMFormatDescription) -> String {
        let c = CMFormatDescriptionGetMediaSubType(f)
        return String(bytes: [24, 16, 8, 0].map { UInt8(c >> $0 & 0xff) }, encoding: .ascii) ?? "\(c)"
    }

    nonisolated static func unplayableMessage(_ url: URL, detail: String) -> String {
        let e = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        if ["mkv", "webm", "avi", "wmv", "flv", "ogv", "rmvb"].contains(e) {
            var s = "无法播放 \(name):macOS 自带的 AVFoundation 打不开这个 \(e.uppercased()) 文件。本程序不带第三方解码器,请先转成 MP4/MOV。"
            if e == "mkv" { s += "\n如果里面是 H.264/HEVC,可以只换封装、不损画质:ffmpeg -i 输入.mkv -map 0:v:0 -map 0:a:0 -c:v copy -c:a aac 输出.mp4(HEVC 再加 -tag:v hvc1)" }
            return s
        }
        return "无法播放 \(name):\(detail)"
    }
}
