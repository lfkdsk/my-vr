import Foundation

public struct PostureConfig: Codable, Equatable, Sendable {
    /// Degrees below the recentred direction.
    public var downAngle = 20.0
    public var downMinutes = 10.0
    public var stillMinutes = 45.0
    public var cooldownMinutes = 15.0
    public init() {}
}

public struct PostureTotals: Codable, Equatable, Sendable {
    public var day: String
    public var worn = 0.0
    public var down = 0.0
    public var longestStill = 0.0
    public var alerts = 0
    public init(day: String) { self.day = day }
}

public enum PostureAlert: Sendable, Equatable { case headDown, still }

/// Accounts seconds of wear. Time without data, or not worn, counts for nothing.
public struct PostureTracker: Sendable {
    /// A look up or a movement shorter than this does not interrupt a spell.
    private static let relief = 5.0
    private static let stillRadius = 12.0
    private static let maxStep = 1.0

    public private(set) var totals: PostureTotals
    /// Whether the head is down or still for longer than allowed right now.
    public private(set) var isOverdue = false
    private var last: Double?
    private var downFor = 0.0, upFor = 0.0
    private var stillFor = 0.0, movedFor = 0.0, awayFor = 0.0
    private var reference: ScreenAngle?
    private var lastAlert = -Double.infinity

    public init(totals: PostureTotals) { self.totals = totals }

    /// Angles jump at a recentre; that is not movement.
    public mutating func recentred() { reference = nil }

    public mutating func step(time: Double, day: String, worn: Bool, angles: ScreenAngle, config: PostureConfig) -> PostureAlert? {
        if day != totals.day { totals = PostureTotals(day: day) }
        let dt = last.map { time - $0 } ?? 0
        last = time
        guard worn else {
            awayFor += max(dt, 0)
            if awayFor > Self.relief { clearSpells() }
            return nil
        }
        guard dt > 0 else { return nil }
        guard dt <= Self.maxStep else {
            if dt > Self.relief { clearSpells() }
            return nil
        }
        awayFor = 0
        totals.worn += dt

        if angles.pitch < -config.downAngle {
            totals.down += dt; downFor += dt; upFor = 0
        } else {
            upFor += dt
            if upFor > Self.relief { downFor = 0 }
        }

        let ref = reference ?? angles
        if angles.distance(to: ref) <= Self.stillRadius {
            stillFor += dt; movedFor = 0
            // Follow yaw drift slowly.
            let k = min(1, dt / 120)
            reference = ScreenAngle(yaw: ref.yaw + ScreenAngle.wrap(angles.yaw - ref.yaw) * k,
                                    pitch: ref.pitch + (angles.pitch - ref.pitch) * k)
            totals.longestStill = max(totals.longestStill, stillFor)
        } else {
            reference = ref
            movedFor += dt
            if movedFor > Self.relief { stillFor = 0; movedFor = 0; reference = angles }
        }

        let down = downFor >= config.downMinutes * 60, still = stillFor >= config.stillMinutes * 60
        isOverdue = down || still
        guard isOverdue, time - lastAlert >= config.cooldownMinutes * 60 else { return nil }
        lastAlert = time
        totals.alerts += 1
        return down ? .headDown : .still
    }

    private mutating func clearSpells() {
        downFor = 0; upFor = 0; stillFor = 0; movedFor = 0; reference = nil; isOverdue = false
    }
}
