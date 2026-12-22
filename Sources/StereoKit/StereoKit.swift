import AppKit
import simd

/// Pro 2 optics: 50° diagonal, 16:9 per eye.
public struct StereoCamera: Sendable {
    public enum Eye: Int, CaseIterable, Sendable { case left = 0, right = 1 }

    public var diagonalFOV: Float = 50 * .pi / 180
    public var aspect: Float = 16 / 9
    /// Metres between the eyes. 0 gives the same picture to both.
    public var eyeSeparation: Float = 0.063
    public var near: Float = 0.05
    public var far: Float = 200
    public init() {}

    /// World to eye. Right-handed: +x right, +y up, -z forward, in metres.
    public func view(_ eye: Eye, position: SIMD3<Float> = .zero, orientation: simd_quatf) -> simd_float4x4 {
        let dx = (eye == .left ? -0.5 : 0.5) * eyeSeparation
        var m = simd_float4x4(orientation)
        m.columns.3 = SIMD4(position + orientation.act(SIMD3(dx, 0, 0)), 1)
        return m.inverse
    }

    /// Parallel axes, so objects at infinity have no disparity. Metal clip space, z in 0...1.
    public var projection: simd_float4x4 {
        let halfDiagonal = tan(diagonalFOV / 2)
        let halfHeight = halfDiagonal / sqrt(1 + aspect * aspect)
        let sy = 1 / halfHeight, sx = sy / aspect, zs = far / (near - far)
        return simd_float4x4(columns: (SIMD4(sx, 0, 0, 0), SIMD4(0, sy, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, near * zs, 0)))
    }

    /// Pixels of a side-by-side target that belong to `eye`; the whole target when it is not side by side.
    public static func viewport(_ eye: Eye, width: Double, height: Double, sideBySide: Bool) -> (x: Double, y: Double, width: Double, height: Double) {
        guard sideBySide else { return (0, 0, width, height) }
        return (eye == .left ? 0 : width / 2, 0, width / 2, height)
    }
}

public enum GlassesScreen {
    @MainActor public static func find() -> NSScreen? {
        NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("VITURE") }
    }

    /// True when the glasses are in 3D (32:9), false in 2D (16:9).
    @MainActor public static func isSideBySide(_ screen: NSScreen) -> Bool {
        screen.frame.width / screen.frame.height > 3
    }
}
