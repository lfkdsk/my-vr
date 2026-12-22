import CoreGraphics
import simd
import StereoKit

public enum Anchor: String, CaseIterable, Sendable {
    case head, space
    public var title: String { self == .head ? "跟随头部" : "固定在空间" }
}

public enum OutputMode: Equatable, Sendable { case sideBySide, single }

public struct ScreenSettings: Equatable, Sendable {
    public static let widthRange: ClosedRange<Float> = 0.5...12
    public static let distanceRange: ClosedRange<Float> = 0.8...12
    public static let depthRange: ClosedRange<Float> = -0.1...0.1

    public var anchor = Anchor.head
    /// Metres. Width of the 16:9 frame the picture is fitted into.
    public var width: Float
    /// Metres.
    public var distance: Float = 3
    /// Shift between the eyes as a fraction of picture width. Positive moves the scene further away.
    public var depth: Float = 0
    public var swapEyes = false

    public init() { width = (Self.fillWidth(distance: 3) * 0.9 * 10).rounded() / 10 }

    /// Width that just fills the glasses' view.
    public static func fillWidth(distance: Float, camera: StereoCamera = StereoCamera()) -> Float {
        2 * distance / camera.projection.columns.0.x
    }
}

public enum ScreenGeometry {
    /// Largest size of the given aspect inside a 16:9 frame of `width`.
    public static func size(aspect: Float, width: Float) -> SIMD2<Float> {
        let frame: Float = 16 / 9
        return aspect >= frame ? SIMD2(width, width / aspect) : SIMD2(width / frame * aspect, width / frame)
    }

    /// Unit quad (-1...1) to clip space.
    public static func transform(eye: StereoCamera.Eye, mode: OutputMode, settings: ScreenSettings, aspect: Float,
                                 head: simd_quatf) -> simd_float4x4 {
        var camera = StereoCamera()
        if mode == .single { camera.eyeSeparation = 0 }
        let s = size(aspect: aspect, width: settings.width) / 2
        let model = simd_float4x4(columns: (SIMD4(s.x, 0, 0, 0), SIMD4(0, s.y, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, -settings.distance, 1)))
        let orientation = settings.anchor == .head ? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) : head
        return camera.projection * camera.view(eye, orientation: orientation) * model
    }

    /// Added to the horizontal texture coordinate of an eye.
    public static func shift(eye: StereoCamera.Eye, depth: Float) -> Float { (eye == .left ? 0.5 : -0.5) * depth }

    /// Largest centred rectangle for the output inside a window; the glasses' own screen is filled exactly.
    public static func fit(mode: OutputMode, in size: CGSize) -> CGRect {
        let aspect: CGFloat = mode == .sideBySide ? 32 / 9 : 16 / 9
        guard size.width > 0, size.height > 0 else { return .zero }
        let w = min(size.width, (size.height * aspect).rounded()), h = min(size.height, (size.width / aspect).rounded())
        return CGRect(x: ((size.width - w) / 2).rounded(), y: ((size.height - h) / 2).rounded(), width: w, height: h)
    }

    /// Texture coordinates of the frame as displayed to those of the stored buffer (both 0...1, y down).
    public static func displayToBuffer(preferredTransform t: CGAffineTransform, natural: CGSize) -> (matrix: simd_float3x3, displaySize: CGSize) {
        let box = CGRect(origin: .zero, size: natural).applying(t)
        let m = CGAffineTransform(scaleX: box.width, y: box.height)
            .concatenating(CGAffineTransform(translationX: box.minX, y: box.minY))
            .concatenating(t.inverted())
            .concatenating(CGAffineTransform(scaleX: 1 / natural.width, y: 1 / natural.height))
        return (simd_float3x3(SIMD3(Float(m.a), Float(m.b), 0), SIMD3(Float(m.c), Float(m.d), 0), SIMD3(Float(m.tx), Float(m.ty), 1)), box.size)
    }
}

/// Where the picture goes.
public enum Presentation: Equatable, Sendable {
    case glasses(OutputMode)
    case preview

    public static func decide(glassesSideBySide: Bool?, spaceWalkerRunning: Bool, wanted: Bool) -> Presentation {
        guard wanted, !spaceWalkerRunning, let sbs = glassesSideBySide else { return .preview }
        return .glasses(sbs ? .sideBySide : .single)
    }
}
