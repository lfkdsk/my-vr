// Decision logic for vr-assist. Nothing here reads a clock or touches the system: callers pass both in.
@_exported import GlassesKit
import Foundation

/// Where a screen sits, in head degrees relative to the anchor screen.
public struct ScreenAngle: Codable, Equatable, Sendable {
    public var yaw: Double
    public var pitch: Double
    public init(yaw: Double, pitch: Double) { self.yaw = yaw; self.pitch = pitch }
    public init(_ a: HeadAngles) { self.init(yaw: Double(a.yaw), pitch: Double(a.pitch)) }

    public func distance(to o: ScreenAngle) -> Double {
        hypot(Self.wrap(yaw - o.yaw), pitch - o.pitch)
    }
    static func wrap(_ d: Double) -> Double { d - 360 * (d / 360).rounded() }
}

public enum GestureAction: String, Codable, CaseIterable, Sendable {
    case none, playPause, nextTrack, missionControl, recentre
}

public struct AssistSettings: Codable, Equatable, Sendable {
    public var focusEnabled = false
    public var dwell = 0.35
    public var inputGrace = 0.7

    public var gesturesEnabled = false
    public var nodAction = GestureAction.none
    public var shakeAction = GestureAction.none

    public var wearEnabled = false
    public var wear = WearActions()

    public var postureEnabled = false
    public var posture = PostureConfig()

    public init() {}
}

/// Screen directions measured by the wearer. The anchor is always (0, 0): recentring means looking at it.
public struct Calibration: Codable, Equatable, Sendable {
    public private(set) var anchor: String
    public private(set) var angles: [String: ScreenAngle]
    /// `lateralSign` in force when the angles were measured.
    private var sign: Double

    public init(anchor: String, sign: Double) {
        self.anchor = anchor
        self.sign = sign
        angles = [anchor: ScreenAngle(yaw: 0, pitch: 0)]
    }

    public mutating func set(_ angle: ScreenAngle, for id: String) {
        guard id != anchor else { return }
        angles[id] = angle
    }

    /// Changing the lateral sign turns the head frame half way round: pitch flips, yaw does not.
    public func converted(toSign new: Double) -> Calibration {
        guard new * sign < 0 else { return self }
        var c = self
        c.sign = new
        c.angles = angles.mapValues { ScreenAngle(yaw: $0.yaw, pitch: -$0.pitch) }
        return c
    }

    /// The closest pair, if it is too close to tell apart reliably.
    public func ambiguousPair(within limit: Double = 10) -> (String, String)? {
        let all = angles.sorted { $0.key < $1.key }
        for i in all.indices {
            for j in all.indices where j > i && all[i].value.distance(to: all[j].value) < limit {
                return (all[i].key, all[j].key)
            }
        }
        return nil
    }
}

/// Head angles only match a calibration after a recentre in this run, and not after a break in the data:
/// rotation during the break was not measured.
public struct ZeroGuard: Sendable {
    public private(set) var isValid = false
    private let maxGap: Double
    private var last: Double?
    public init(maxGap: Double = 2) { self.maxGap = maxGap }

    public mutating func sample(at time: Double) {
        if let last, time - last > maxGap { isValid = false }
        last = time
    }
    public mutating func recentred() { isValid = true }
    public mutating func invalidate() { isValid = false }
}

/// Display UUIDs, made unique by position in case identical virtual displays share one.
public func stableDisplayKeys(_ displays: [(uuid: String, x: Double, y: Double)]) -> [String] {
    displays.indices.map { i in
        let d = displays[i]
        let before = displays.indices.filter { j in
            j != i && displays[j].uuid == d.uuid && (displays[j].x, displays[j].y, j) < (d.x, d.y, i)
        }.count
        return before == 0 ? d.uuid : "\(d.uuid)#\(before + 1)"
    }
}

/// Decides from "please look up" which way the sensor is mounted.
public struct AxisCheck: Sendable {
    public enum Result: Equatable, Sendable { case correct, inverted, timedOut }
    private let threshold: Double, hold: Double, timeout: Double
    private var start: Double?
    private var since: Double?
    private var direction = 0.0

    public init(threshold: Double = 15, hold: Double = 0.4, timeout: Double = 8) {
        self.threshold = threshold; self.hold = hold; self.timeout = timeout
    }

    /// `angles` must be relative to looking straight ahead.
    public mutating func step(time: Double, angles: HeadAngles) -> Result? {
        let began = start ?? time
        start = began
        let p = Double(angles.pitch), y = abs(ScreenAngle.wrap(Double(angles.yaw)))
        if abs(p) >= threshold, abs(p) > y {
            if since == nil || direction * p < 0 { since = time; direction = p }
            if time - since! >= hold { return p > 0 ? .correct : .inverted }
        } else {
            since = nil
        }
        return time - began > timeout ? .timedOut : nil
    }
}
