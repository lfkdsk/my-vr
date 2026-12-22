import simd
import XCTest
@testable import SixDoFKit

/// Repeatable Gaussian noise.
struct Noise {
    private var state: UInt64
    init(seed: UInt64 = 7) { state = seed }
    private mutating func unit() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Double(state >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func next() -> Double { (-2 * log(unit())).squareRoot() * cos(2 * .pi * unit()) }
}

final class PositionFilterTests: XCTestCase {
    let home = SIMD3(0.02, -0.1, 0.65)
    /// Pictures at 30 fps that reach the filter 60 ms after they were taken; an assumption, not a measurement.
    let period = 1.0 / 30, delay = 0.06

    /// Feeds pictures of `path`, reads at 90 Hz, and returns the reads.
    func run(_ filter: inout PositionFilter, from start: Double = 0, to end: Double, noise: SIMD3<Double> = .zero,
             seen: (Double) -> Bool = { _ in true }, path: (Double) -> SIMD3<Double>) -> [(t: Double, p: SIMD3<Double>)] {
        var n = Noise(), reads: [(Double, SIMD3<Double>)] = []
        var shot = (start / period).rounded(.up)
        for i in Int((start * 90).rounded()) ..< Int((end * 90).rounded()) {
            let now = Double(i) / 90
            while shot * period + delay <= now {
                let t = shot * period
                shot += 1
                let e = SIMD3(n.next(), n.next(), n.next()) * noise
                if seen(t) { filter.add(home + path(t) + e, captured: t, now: now) }
            }
            reads.append((now, SIMD3<Double>(filter.position(at: now))))
        }
        return reads
    }

    func sd(_ v: [Double]) -> Double {
        let m = v.reduce(0, +) / Double(v.count)
        return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
    }

    /// The delay that best explains the output, by trying each one.
    func latency(_ r: [(t: Double, p: SIMD3<Double>)], axis: Int, path: (Double) -> SIMD3<Double>) -> Double {
        stride(from: -0.05, through: 0.3, by: 0.002).min { a, b in
            func cost(_ d: Double) -> Double { r.reduce(0) { let e = $1.p[axis] - path($1.t - d)[axis]; return $0 + e * e } }
            return cost(a) < cost(b)
        }!
    }

    func testNoiseIsReducedAtRest() {
        var f = PositionFilter()
        // Per-picture noise like that seen on rendered heads with glasses: 2 mm sideways, 25 mm in depth.
        let r = run(&f, to: 21, noise: SIMD3(0.002, 0.002, 0.025)) { _ in .zero }.filter { $0.t > 1 }
        let x = sd(r.map(\.p.x)) * 1000, z = sd(r.map(\.p.z)) * 1000
        print("rest noise: x \(x) mm from 2, z \(z) mm from 25")
        XCTAssertLessThan(x, 1.1)
        XCTAssertLessThan(z, 11)
    }

    func testLatencyWhileMoving() {
        // 20 cm peak to peak every 2.5 s: a calm lean.
        let path: (Double) -> SIMD3<Double> = { t in
            let s = t < 1 ? 0 : 0.1 * sin((t - 1) * 2 * .pi / 2.5)
            return SIMD3(s, 0, s)
        }
        var f = PositionFilter()
        let r = run(&f, to: 21, noise: SIMD3(0.002, 0.002, 0.025), path: path).filter { $0.t > 3 }
        let x = latency(r, axis: 0, path: path), z = latency(r, axis: 2, path: path)
        print("moving latency incl. 60 ms pipeline: x \(x * 1000) ms, z \(z * 1000) ms")
        XCTAssertLessThan(x, 0.08)
        XCTAssertLessThan(z, 0.21)
    }

    func testReadsBetweenPicturesAreSmoothAndOvershootIsSmall() {
        let path: (Double) -> SIMD3<Double> = { t in
            let u = min(max((t - 1.5) / 0.6, 0), 1)
            return SIMD3(0.15 * u * u * (3 - 2 * u), 0, 0)
        }
        var f = PositionFilter()
        let r = run(&f, to: 4, path: path)
        let step = zip(r, r.dropFirst()).map { abs($1.p.x - $0.p.x) }.max()!
        let peak = r.map(\.p.x).max()!
        print("15 cm lean in 0.6 s: biggest 90 Hz step \(step * 1000) mm, overshoot \((peak - 0.15) * 1000) mm")
        // The head's own top speed is 0.375 m/s, 4.2 mm per read.
        XCTAssertLessThan(step, 0.008)
        XCTAssertLessThan(peak, 0.17)
        XCTAssertEqual(r.last!.p.x, 0.15, accuracy: 0.002)
    }

    func testLossHoldsThenEasesToZeroThenEasesBack() {
        let path: (Double) -> SIMD3<Double> = { t in SIMD3(t < 1 ? 0 : min((t - 1) * 0.2, 0.1), 0, 0) }
        var f = PositionFilter()
        let r = run(&f, to: 9, seen: { !(3 ... 6).contains($0) }, path: path)
        func at(_ t: Double) -> Double { r.min { abs($0.t - t) < abs($1.t - t) }!.p.x }
        XCTAssertEqual(at(3.2), 0.1, accuracy: 0.003)
        XCTAssertLessThan(at(4.2), 0.08)
        XCTAssertEqual(at(5.5), 0, accuracy: 1e-6)
        XCTAssertEqual(at(8.9), 0.1, accuracy: 0.002)
        let step = zip(r, r.dropFirst()).map { abs($1.p.x - $0.p.x) }.max()!
        XCTAssertLessThan(step, 0.006, "no jump at any point")
    }

    func testLossWhileMovingDoesNotRunAway() {
        var f = PositionFilter()
        let r = run(&f, to: 6, seen: { $0 < 1.5 }) { t in SIMD3(max(0, t - 1) * 0.4, 0, 0) }
        XCTAssertLessThan(r.map(\.p.x).max()!, 0.2 + 0.4 * 0.12 + 0.01)
        XCTAssertEqual(r.last!.p.x, 0, accuracy: 1e-6)
    }

    func testTrackingFlag() {
        var f = PositionFilter()
        XCTAssertFalse(f.isTracking(at: 0))
        _ = run(&f, to: 1) { _ in .zero }
        XCTAssertTrue(f.isTracking(at: 1))
        XCTAssertFalse(f.isTracking(at: 1.5))
    }

    func testRecentre() {
        var f = PositionFilter()
        _ = run(&f, to: 3) { t in SIMD3(t < 1 ? 0 : 0.1, 0, 0) }
        XCTAssertEqual(f.position(at: 3).x, 0.1, accuracy: 0.002)
        f.recenter(at: 3)
        XCTAssertEqual(simd_length(f.position(at: 3)), 0, accuracy: 1e-6)
        XCTAssertTrue(f.isTracking(at: 3))
        // While lost, the next sighting becomes zero.
        f.recenter(at: 9)
        XCTAssertFalse(f.isTracking(at: 9))
        let r = run(&f, from: 10, to: 12) { _ in SIMD3(0.2, 0.1, 0.1) }
        XCTAssertLessThan(r.map { simd_length($0.p) }.max()!, 1e-6)
        XCTAssertTrue(f.isTracking(at: 12))
    }

    func testClampAndJumpRejection() {
        var f = PositionFilter()
        let far = run(&f, to: 12) { t in SIMD3(0, 0, -max(0, t - 1) * 0.08) }
        XCTAssertEqual(far.last!.p.z, -0.45, accuracy: 1e-6)

        var g = PositionFilter()
        let r = run(&g, to: 3) { t in (2 ... 2.07).contains(t) ? SIMD3(0.4, 0, 0.5) : .zero }
        XCTAssertLessThan(r.map { simd_length($0.p) }.max()!, 1e-6, "a few pictures of someone else are ignored")
    }

    func testDepthIsHeldWhileTurnedAway() {
        func shift(turn: Double) -> Double {
            var f = PositionFilter()
            for i in 0 ..< 60 { f.add(home, captured: Double(i) / 30, now: Double(i) / 30) }
            for i in 60 ..< 90 { f.add(home + SIMD3(0, 0, 0.08), turn: turn, captured: Double(i) / 30, now: Double(i) / 30) }
            return Double(f.position(at: 3).z)
        }
        XCTAssertGreaterThan(shift(turn: 0), 0.065)
        XCTAssertLessThan(shift(turn: 0.7), 0.04)
    }

    func testOutOfOrderAndBadSamplesAreIgnored() {
        var f = PositionFilter()
        _ = run(&f, to: 2) { _ in .zero }
        f.add(home + 0.1, captured: 0.5, now: 2)
        f.add(SIMD3(.nan, 0, 0), captured: 2.1, now: 2.1)
        XCTAssertEqual(simd_length(f.position(at: 2.1)), 0, accuracy: 1e-6)
    }

    func testOrientationHistoryPicksTheRightMoment() throws {
        var h = OrientationHistory()
        XCTAssertNil(h.orientation(at: 0))
        for i in 0 ... 100 { h.add(simd_quatd(angle: Double(i) / 100, axis: [0, 1, 0]), at: Double(i) / 100) }
        XCTAssertEqual(try XCTUnwrap(h.orientation(at: 0.755)).angle, 0.755, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(h.orientation(at: 1.02)).angle, 1, accuracy: 1e-6)
        XCTAssertNil(h.orientation(at: 1.2))
        XCTAssertNil(h.orientation(at: 0.2), "older than the history")
    }
}
