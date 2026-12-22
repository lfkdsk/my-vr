import Foundation
import StereoKit
import simd

/// Where one panel floats. World axes as in `StereoCamera`: +x right, +y up, -z forward, metres.
public struct PanelPlacement: Codable, Equatable, Sendable {
    /// Degrees from straight ahead, positive to the right.
    public var azimuth: Float
    /// Metres above eye level at the last recentre.
    public var height: Float
    /// Horizontal metres from the viewer.
    public var distance: Float
    /// Display pixels per content point when looking straight at the panel. Independent of distance,
    /// so moving a panel nearer or further never changes how sharp or large its text is.
    public var scale: Float
    /// 0 is flat, 1 bends the panel around the viewer.
    public var curvature: Float

    public init(azimuth: Float = 0, height: Float = 0, distance: Float = 2, scale: Float = 1, curvature: Float = 0) {
        self.azimuth = azimuth; self.height = height; self.distance = distance
        self.scale = scale; self.curvature = curvature
    }

    /// Forces values from a file or a slider into the range the geometry can handle.
    public var sanitized: PanelPlacement {
        func c(_ v: Float, _ lo: Float, _ hi: Float, _ d: Float) -> Float { v.isFinite ? min(max(v, lo), hi) : d }
        return PanelPlacement(azimuth: c(azimuth, -180, 180, 0), height: c(height, -3, 3, 0),
                              distance: c(distance, 0.4, 10, 2), scale: c(scale, 0.2, 4, 1),
                              curvature: c(curvature, 0, 1, 0))
    }
}

/// One eye of the glasses: 1920x1080 in both 2D and 3D mode.
public enum EyePixels {
    public static let width: Float = 1920
    public static let height: Float = 1080
    /// Pixels covered by something 1 m wide seen face-on from 1 m, at the centre of the view.
    public static let perTangent: Float = height / 2 * StereoCamera().projection.columns.1.y

    /// `scale` at which one captured pixel lands on exactly one display pixel.
    public static func oneToOneScale(pixelsPerPoint: Float) -> Float { pixelsPerPoint }
}

public struct Ray: Sendable {
    public var origin: SIMD3<Float>
    public var direction: SIMD3<Float>
    public init(origin: SIMD3<Float> = .zero, direction: SIMD3<Float>) {
        self.origin = origin; self.direction = simd_normalize(direction)
    }
    /// What the head points at.
    public init(position: SIMD3<Float>, orientation: simd_quatf) {
        self.init(origin: position, direction: orientation.act(SIMD3(0, 0, -1)))
    }
}

/// The panel's surface in metres. The panel always faces the recentred viewer.
public struct PanelGeometry: Equatable, Sendable {
    public var center: SIMD3<Float>
    public var right: SIMD3<Float>
    public var up: SIMD3<Float>
    /// Towards the viewer.
    public var normal: SIMD3<Float>
    /// Width is measured along the surface when curved.
    public var size: SIMD2<Float>
    /// Radius of the cylinder the panel is bent on; 0 when flat.
    public var bendRadius: Float

    public init(_ raw: PanelPlacement, contentSize: SIMD2<Float>) {
        let p = raw.sanitized
        let az = p.azimuth * .pi / 180
        center = SIMD3(p.distance * sin(az), p.height, -p.distance * cos(az))
        let viewing = simd_length(center)
        normal = -center / viewing
        right = SIMD3(cos(az), 0, sin(az))
        up = simd_cross(normal, right)
        size = simd_max(contentSize, SIMD2(1, 1)) * p.scale / EyePixels.perTangent * viewing
        // Never bend further than a half circle.
        bendRadius = p.curvature < 0.01 ? 0 : max(viewing / p.curvature, size.x / .pi)
    }

    public var modelMatrix: simd_float4x4 {
        simd_float4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(normal, 0), SIMD4(center, 1)))
    }

    /// `x`, `y` in metres along the surface from its centre. Must match `panelVertex` in the shader.
    public func point(x: Float, y: Float) -> SIMD3<Float> {
        var lx = x, lz: Float = 0
        if bendRadius > 0 { lx = bendRadius * sin(x / bendRadius); lz = bendRadius * (1 - cos(x / bendRadius)) }
        return center + right * lx + up * y + normal * lz
    }

    /// Distance along the ray, or nil when it misses. `margin` widens the panel by that many metres.
    public func hit(_ ray: Ray, margin: Float = 0) -> Float? {
        let rel = ray.origin - center
        let o = SIMD3(simd_dot(rel, right), simd_dot(rel, up), simd_dot(rel, normal))
        let d = SIMD3(simd_dot(ray.direction, right), simd_dot(ray.direction, up), simd_dot(ray.direction, normal))
        let half = size / 2 + margin
        func inside(_ t: Float) -> Bool {
            guard t > 0 else { return false }
            let p = o + t * d
            let x = bendRadius > 0 ? bendRadius * atan2(p.x, bendRadius - p.z) : p.x
            return abs(x) <= half.x && abs(p.y) <= half.y
        }
        if bendRadius == 0 {
            guard d.z < -1e-6 else { return nil }
            let t = -o.z / d.z
            return inside(t) ? t : nil
        }
        let oz = o.z - bendRadius
        let a = d.x * d.x + d.z * d.z, b = o.x * d.x + oz * d.z, c = o.x * o.x + oz * oz - bendRadius * bendRadius
        let disc = b * b - a * c
        guard a > 1e-9, disc >= 0 else { return nil }
        let s = sqrt(disc)
        return [(-b - s) / a, (-b + s) / a].first(where: inside)
    }

    /// Half the horizontal angle the panel covers from the recentred viewpoint, in degrees.
    public var halfSpan: Float {
        let mid = simd_normalize(SIMD2(center.x, center.z))
        return [-size.y / 2, size.y / 2].map { y in
            let p = point(x: size.x / 2, y: y)
            let v = simd_normalize(SIMD2(p.x, p.z))
            return acos(min(max(simd_dot(mid, v), -1), 1)) * 180 / .pi
        }.max()!
    }
}

public enum ArrangeStyle: String, CaseIterable, Sendable {
    case row = "弧形一排"
    case twoRows = "上下两排"
    case mainAndSides = "主屏加两侧"
}

public enum Arranger {
    /// A free spot beside the existing panels: to the right, or to the left once the right side is full.
    public static func next(after existing: [(placement: PanelPlacement, size: SIMD2<Float>)], size: SIMD2<Float>, gapDegrees: Float = 2) -> PanelPlacement {
        var p = PanelPlacement()
        guard !existing.isEmpty else { return p }
        let own = PanelGeometry(p, contentSize: size).halfSpan
        let edges = existing.map { e in (az: e.placement.sanitized.azimuth, half: PanelGeometry(e.placement, contentSize: e.size).halfSpan) }
        let right = edges.map { $0.az + $0.half }.max()! + gapDegrees + own
        let left = edges.map { $0.az - $0.half }.min()! - gapDegrees - own
        p.azimuth = right <= 80 || right <= -left ? right : left
        return p.sanitized
    }

    /// New angles and heights; distance, scale and curvature are kept, except that a row shares one distance.
    public static func arrange(_ panels: [(placement: PanelPlacement, size: SIMD2<Float>)], style: ArrangeStyle, gapDegrees: Float = 2) -> [PanelPlacement] {
        guard !panels.isEmpty else { return [] }
        var out = panels.map { $0.placement.sanitized }
        func span(_ i: Int) -> Float { PanelGeometry(out[i], contentSize: panels[i].size).halfSpan }

        func row(_ indices: [Int]) {
            let spans = indices.map(span)
            var x = -(spans.reduce(0) { $0 + 2 * $1 } + gapDegrees * Float(indices.count - 1)) / 2
            for (i, s) in zip(indices, spans) { out[i].azimuth = x + s; x += 2 * s + gapDegrees }
        }

        let all = Array(panels.indices)
        switch style {
        case .row:
            for i in all { out[i].height = 0 }
            row(all)
        case .mainAndSides:
            for i in all { out[i].height = 0 }
            out[0].azimuth = 0
            var edge = [span(0), span(0)] // right, left
            for i in all.dropFirst() {
                let side = (i - 1) % 2, s = span(i)
                out[i].azimuth = (side == 0 ? 1 : -1) * (edge[side] + gapDegrees + s)
                edge[side] += gapDegrees + 2 * s
            }
        case .twoRows:
            let lower = Array(all.prefix((all.count + 1) / 2)), upper = Array(all.dropFirst(lower.count))
            guard !upper.isEmpty else { return arrange(panels, style: .row, gapDegrees: gapDegrees) }
            for (indices, sign) in [(lower, Float(-1)), (upper, Float(1))] {
                for i in indices {
                    // Half height as an angle from the centre of the view, so the rows meet at eye level.
                    let half = atan(panels[i].size.y * out[i].scale / EyePixels.perTangent / 2)
                    out[i].height = sign * out[i].distance * tan(min(half + gapDegrees * .pi / 360, 1))
                }
                row(indices)
            }
        }
        return out
    }
}
