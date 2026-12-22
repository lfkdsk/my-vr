import Foundation
import simd

public enum GazePicker {
    /// The nearest panel the ray meets. The panel in `sticky` gets a small margin so the highlight does not flicker at edges.
    public static func pick(_ ray: Ray, panels: [(id: UUID, geometry: PanelGeometry)], sticky: UUID? = nil, margin: Float = 0.03) -> UUID? {
        var best: (id: UUID, t: Float)?
        for p in panels {
            guard let t = p.geometry.hit(ray, margin: p.id == sticky ? margin : 0) else { continue }
            if best == nil || t < best!.t { best = (p.id, t) }
        }
        return best?.id
    }
}

/// Changes the gazed panel only after the gaze has rested on the new one for a moment.
public struct GazeDwell: Sendable {
    public var dwell: Double
    public private(set) var current: UUID?
    private var candidate: UUID?
    private var since = 0.0

    public init(dwell: Double = 0.12) { self.dwell = dwell }

    public mutating func update(_ picked: UUID?, at time: Double) -> UUID? {
        if picked == current { candidate = current; since = time; return current }
        if picked != candidate { candidate = picked; since = time }
        if time - since >= dwell { current = picked }
        return current
    }
}
