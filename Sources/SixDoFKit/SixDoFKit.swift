import simd

/// Where the head is, in metres, relative to the last recentre: +x right, +y up, -z towards the Mac.
/// Read from render threads, so implementations must be thread-safe and must not block.
public protocol HeadPositionSource: AnyObject {
    var position: SIMD3<Float> { get }
    var isTracking: Bool { get }
    func start()
    func stop()
    func recenter()
}
