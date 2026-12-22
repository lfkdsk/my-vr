import Foundation
import StereoKit

/// How the two eyes are stored in a picture.
public enum StereoLayout: String, CaseIterable, Sendable {
    case mono, sbsFull, sbsHalf, ouFull, ouHalf
    /// Two separate pictures: a spatial photo or an MV-HEVC video.
    case pair

    public var title: String {
        switch self {
        case .mono: "2D"
        case .sbsFull: "左右(全宽)"
        case .sbsHalf: "左右(半宽)"
        case .ouFull: "上下(全高)"
        case .ouHalf: "上下(半高)"
        case .pair: "空间照片/视频"
        }
    }

    public var isStereo: Bool { self != .mono }

    /// Origin and size of one eye in the displayed frame, 0...1 with y down. Top is the left eye.
    public func sourceRect(_ eye: StereoCamera.Eye) -> SIMD4<Float> {
        switch self {
        case .mono, .pair: SIMD4(0, 0, 1, 1)
        case .sbsFull, .sbsHalf: SIMD4(eye == .left ? 0 : 0.5, 0, 0.5, 1)
        case .ouFull, .ouHalf: SIMD4(0, eye == .left ? 0 : 0.5, 1, 0.5)
        }
    }

    /// Aspect one eye should be shown at, given the aspect of the whole frame.
    public func eyeAspect(frameAspect a: Float) -> Float {
        switch self {
        case .mono, .pair, .sbsHalf, .ouHalf: a
        case .sbsFull: a / 2
        case .ouFull: a * 2
        }
    }
}

/// What the container itself says.
public enum LayoutMetadata: Equatable, Sendable { case none, pair, sideBySide, overUnder }

public struct LayoutDetection: Equatable, Sendable {
    public var layout: StereoLayout
    /// The first half is the right eye.
    public var swapped = false
    public var reason: String

    public init(_ layout: StereoLayout, swapped: Bool = false, reason: String) {
        self.layout = layout; self.swapped = swapped; self.reason = reason
    }

    /// Metadata, then file name, then frame shape.
    /// - halvesMatch: whether both halves of an unmarked frame look alike; nil if not checked.
    public static func detect(metadata: LayoutMetadata, filename: String, frameAspect a: Float,
                              halvesMatch: ((StereoLayout) -> Bool)? = nil) -> LayoutDetection {
        let name = NameMarker(filename)
        switch metadata {
        case .pair: return .init(.pair, reason: "文件元数据")
        case .sideBySide: return .init(a > 2.6 ? .sbsFull : .sbsHalf, swapped: name.swapped, reason: "文件元数据")
        case .overUnder: return .init(a < 1.2 ? .ouFull : .ouHalf, swapped: name.swapped, reason: "文件元数据")
        case .none: break
        }
        if let packing = name.packing {
            let layout: StereoLayout
            switch (packing, name.half) {
            case (.sideBySide, let half?): layout = half ? .sbsHalf : .sbsFull
            case (.overUnder, let half?): layout = half ? .ouHalf : .ouFull
            // One eye narrower than 1.3:1 is almost certainly squeezed; films are at most 2.4:1 in 2D.
            case (.sideBySide, nil): layout = a > 2.6 ? .sbsFull : .sbsHalf
            default: layout = a < 1.2 ? .ouFull : .ouHalf
            }
            return .init(layout, swapped: name.swapped, reason: "文件名标记")
        }
        let shape: StereoLayout? = (3.4...3.7).contains(a) || (4.6...4.9).contains(a) ? .sbsFull
            : (0.87...0.91).contains(a) ? .ouFull : nil
        if let shape, halvesMatch?(shape) ?? true { return .init(shape, reason: "画面比例(可能误判)") }
        return .init(.mono, reason: "没有 3D 标记")
    }
}

/// 3D markers in a file name, e.g. "Film.3D.HSBS.mkv" or "Film Half-OU".
struct NameMarker: Equatable {
    var packing: LayoutMetadata?
    var half: Bool?
    var swapped = false

    init(_ filename: String) {
        let url = URL(fileURLWithPath: filename)
        let raw = url.deletingPathExtension().lastPathComponent
            .split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let lower = raw.map { $0.lowercased() }
        // Words that also mean something else count only in capitals or next to a 3D word.
        let says3D = lower.contains { ["3d", "vr", "stereo", "half", "full"].contains($0) }
        if url.pathExtension.lowercased() == "jps" { packing = .sideBySide; swapped = true }
        for (i, t) in lower.enumerated() {
            let previous = i > 0 ? lower[i - 1] : ""
            func set(_ p: LayoutMetadata, half h: Bool? = nil) {
                packing = p
                half = h ?? (["h", "half"].contains(previous) ? true : ["f", "full"].contains(previous) ? false : nil)
            }
            let strict = raw[i] == raw[i].uppercased() || says3D
            switch t {
            case "sbs", "3dsbs": set(.sideBySide)
            case "hsbs", "halfsbs": set(.sideBySide, half: true)
            case "fsbs", "fullsbs": set(.sideBySide, half: false)
            case "ou", "tab": if strict { set(.overUnder) }
            case "hou", "htab", "halfou": if strict { set(.overUnder, half: true) }
            case "fou", "ftab", "fullou": if strict { set(.overUnder, half: false) }
            case "lr" where says3D: if packing == nil { set(.sideBySide) }
            case "tb" where says3D: if packing == nil { set(.overUnder) }
            case "rl" where says3D || packing == .sideBySide:
                if packing == nil { set(.sideBySide) }
                swapped = true
            default: break
            }
        }
    }
}

enum HalfComparison {
    /// Correlation of the two halves of a small grey picture; 1 when identical.
    static func correlation(_ luma: [Float], width: Int, height: Int, layout: StereoLayout) -> Float {
        let over = layout == .ouFull || layout == .ouHalf
        let w = over ? width : width / 2, h = over ? height / 2 : height
        var a = [Float](), b = [Float]()
        for y in 0..<h { for x in 0..<w {
            a.append(luma[y * width + x])
            b.append(over ? luma[(y + h) * width + x] : luma[y * width + x + w])
        } }
        let n = Float(a.count), ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for (x, y) in zip(a, b) { ab += (x - ma) * (y - mb); aa += (x - ma) * (x - ma); bb += (y - mb) * (y - mb) }
        if aa < 1e-4 * n && bb < 1e-4 * n { return abs(ma - mb) < 0.02 ? 1 : 0 }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
    }
}
