import Foundation

public struct FocusInput: Sendable {
    public var time: Double
    public var angles: ScreenAngle
    /// Seconds since the last key press, and since the last pointer activity.
    public var keyAge: Double
    public var pointerAge: Double
    public var buttonDown: Bool
    public init(time: Double, angles: ScreenAngle, keyAge: Double = .infinity,
                pointerAge: Double = .infinity, buttonDown: Bool = false) {
        self.time = time; self.angles = angles
        self.keyAge = keyAge; self.pointerAge = pointerAge; self.buttonDown = buttonDown
    }
}

/// Reports a screen once, when the head has settled on a different one than before.
///
/// Only a head movement triggers a switch, so moving the pointer elsewhere by hand is never undone.
/// Typing on while already looking at the other screen (copying from it) cancels that switch;
/// other recent input only delays it.
public struct FocusDecider: Sendable {
    public var dwell: Double
    public var inputGrace: Double
    /// How many degrees nearer another screen must be before it counts.
    public var hysteresis: Double
    /// Further than this from every screen, e.g. looking at the desk, means no screen.
    public var maxDistance: Double

    public private(set) var settled: String?
    private var candidate: (id: String, since: Double)?
    private var lastTime: Double?

    public init(dwell: Double = 0.35, inputGrace: Double = 0.7, hysteresis: Double = 6, maxDistance: Double = 30) {
        self.dwell = dwell; self.inputGrace = inputGrace
        self.hysteresis = hysteresis; self.maxDistance = maxDistance
    }

    /// The next screen looked at becomes the baseline without a switch.
    public mutating func reset() { settled = nil; candidate = nil; lastTime = nil }

    public mutating func step(_ input: FocusInput, targets: [String: ScreenAngle]) -> String? {
        if let lastTime, input.time - lastTime > 0.5 { candidate = nil }
        lastTime = input.time
        if let s = settled, targets[s] == nil { settled = nil }

        guard let id = target(at: input.angles, in: targets), id != settled else {
            candidate = nil
            return nil
        }
        if candidate?.id != id { candidate = (id, input.time) }
        let looked = input.time - candidate!.since
        guard looked >= dwell else { return nil }

        let typedWhileLooking = input.keyAge < looked - dwell
        if settled == nil || typedWhileLooking {
            settled = id; candidate = nil
            return nil
        }
        guard !input.buttonDown, min(input.keyAge, input.pointerAge) >= inputGrace else { return nil }
        settled = id; candidate = nil
        return id
    }

    private func target(at a: ScreenAngle, in targets: [String: ScreenAngle]) -> String? {
        guard let best = targets.min(by: { ($0.value.distance(to: a), $0.key) < ($1.value.distance(to: a), $1.key) })
        else { return nil }
        let d = best.value.distance(to: a)
        guard d <= maxDistance else { return nil }
        if let current = candidate?.id ?? settled, let c = targets[current],
           c.distance(to: a) - d < hysteresis { return current }
        return best.key
    }
}

/// Last pointer position per screen, relative to it so that rearranging displays does no harm.
public struct PointerMemory: Sendable {
    private var offsets: [String: CGPoint] = [:]
    public init() {}

    public mutating func note(_ p: CGPoint, on id: String, bounds: CGRect) {
        offsets[id] = CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)
    }

    public func destination(on id: String, bounds: CGRect) -> CGPoint {
        if let o = offsets[id] {
            let p = CGPoint(x: bounds.minX + o.x, y: bounds.minY + o.y)
            if bounds.contains(p) { return p }
        }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

public struct WindowInfo: Equatable, Sendable {
    public var pid: Int32
    public var layer: Int
    public var alpha: Double
    public var frame: CGRect
    public init(pid: Int32, layer: Int, alpha: Double, frame: CGRect) {
        self.pid = pid; self.layer = layer; self.alpha = alpha; self.frame = frame
    }

    /// First normal window mostly on the display; `windows` is front to back.
    public static func frontmost(in windows: [WindowInfo], on display: CGRect, excluding pids: Set<Int32>) -> WindowInfo? {
        windows.first {
            guard $0.layer == 0, $0.alpha > 0.01, !pids.contains($0.pid),
                  $0.frame.width >= 80, $0.frame.height >= 60 else { return false }
            let part = $0.frame.intersection(display)
            return !part.isNull && part.width * part.height > 0.5 * $0.frame.width * $0.frame.height
        }
    }
}
