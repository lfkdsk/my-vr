import XCTest
@testable import AssistKit

final class FocusTests: XCTestCase {
    let screens = ["L": ScreenAngle(yaw: 40, pitch: 0), "C": ScreenAngle(yaw: 0, pitch: 0), "R": ScreenAngle(yaw: -40, pitch: 0)]
    var d = FocusDecider()
    var t = 0.0

    override func setUp() { d = FocusDecider(); t = 0 }

    /// Runs at 60 Hz and returns every switch with the time it happened.
    func look(_ yaw: Double, pitch: Double = 0, for seconds: Double, key: ((Double) -> Double)? = nil,
              pointer: ((Double) -> Double)? = nil, button: Bool = false) -> [(id: String, after: Double)] {
        let start = t
        var out: [(String, Double)] = []
        while t - start < seconds {
            t += 1 / 60.0
            let i = FocusInput(time: t, angles: ScreenAngle(yaw: yaw, pitch: pitch), keyAge: key?(t - start) ?? 99,
                               pointerAge: pointer?(t - start) ?? 99, buttonDown: button)
            if let id = d.step(i, targets: screens) { out.append((id, t - start)) }
        }
        return out
    }

    func testFirstScreenIsBaselineThenSwitchesOnceAfterDwell() {
        XCTAssertTrue(look(0, for: 2).isEmpty)
        let s = look(38, for: 3)
        XCTAssertEqual(s.map(\.id), ["L"])
        XCTAssertEqual(s[0].after, 0.37, accuracy: 0.03)
        XCTAssertEqual(look(1, for: 1).map(\.id), ["C"])
    }

    func testPassingOverAScreenDoesNothing() {
        _ = look(40, for: 1)
        XCTAssertTrue(look(0, for: 0.25).isEmpty)
        XCTAssertEqual(look(-40, for: 1).map(\.id), ["R"])
    }

    func testHysteresisAtTheBorder() {
        _ = look(0, for: 1)
        XCTAssertTrue(look(21, for: 2).isEmpty, "only 2 degrees nearer to L")
        XCTAssertEqual(look(24, for: 1).map(\.id), ["L"])
        XCTAssertTrue(look(19, for: 2).isEmpty, "and it sticks on the way back")
        for _ in 0..<20 { XCTAssertTrue(look(18, for: 0.1).isEmpty); XCTAssertTrue(look(22, for: 0.1).isEmpty) }
    }

    func testLookingAwayFromAllScreens() {
        _ = look(0, for: 1)
        XCTAssertTrue(look(40, pitch: -45, for: 2).isEmpty)
        XCTAssertTrue(look(0, for: 1).isEmpty, "back on the same screen")
    }

    func testRecentInputOnlyDelays() {
        _ = look(0, for: 1)
        // Last key 0.1 s before the head arrived.
        let k = look(40, for: 2, key: { $0 + 0.1 })
        XCTAssertEqual(k.map(\.id), ["L"])
        XCTAssertEqual(k[0].after, 0.6, accuracy: 0.03)
        // Mouse moved until 1 s after arrival.
        let m = look(0, for: 3, pointer: { max(0, $0 - 1) })
        XCTAssertEqual(m.map(\.id), ["C"])
        XCTAssertEqual(m[0].after, 1.7, accuracy: 0.03)
    }

    func testTypingWhileReadingAnotherScreenKeepsFocus() {
        _ = look(0, for: 1)
        XCTAssertTrue(look(40, for: 5, key: { $0 < 3 ? $0.truncatingRemainder(dividingBy: 0.2) : $0 - 3 }).isEmpty)
        XCTAssertEqual(look(0, for: 1).map(\.id), ["C"])
        XCTAssertEqual(look(40, for: 1).map(\.id), ["L"])
    }

    func testNoSwitchWhileButtonDown() {
        _ = look(0, for: 1)
        XCTAssertTrue(look(40, for: 3, button: true).isEmpty)
        XCTAssertEqual(look(40, for: 0.1).map(\.id), ["L"])
    }

    func testDataGapRestartsDwell() {
        _ = look(0, for: 1)
        XCTAssertTrue(look(40, for: 0.2).isEmpty)
        t += 5
        XCTAssertTrue(look(40, for: 0.3).isEmpty)
        XCTAssertEqual(look(40, for: 0.2).map(\.id), ["L"])
    }

    func testResetAndRemovedScreenMakeNewBaseline() {
        _ = look(0, for: 1)
        d.reset()
        XCTAssertTrue(look(40, for: 1).isEmpty)
        let two = screens.filter { $0.key != "L" }
        for i in 0..<60 {
            XCTAssertNil(d.step(FocusInput(time: t + Double(i) / 60, angles: ScreenAngle(yaw: 5, pitch: 0)), targets: two))
        }
        XCTAssertEqual(d.settled, "C")
    }

    func testDistanceWraps() {
        XCTAssertEqual(ScreenAngle(yaw: 175, pitch: 0).distance(to: ScreenAngle(yaw: -175, pitch: 0)), 10, accuracy: 1e-9)
    }

    func testPointerMemory() {
        var m = PointerMemory()
        let b = CGRect(x: 100, y: -50, width: 800, height: 600)
        XCTAssertEqual(m.destination(on: "a", bounds: b), CGPoint(x: 500, y: 250))
        m.note(CGPoint(x: 110, y: 0), on: "a", bounds: b)
        XCTAssertEqual(m.destination(on: "a", bounds: b.offsetBy(dx: 1000, dy: 0)), CGPoint(x: 1110, y: 0))
        m.note(CGPoint(x: 890, y: 0), on: "a", bounds: b)
        let small = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertEqual(m.destination(on: "a", bounds: small), CGPoint(x: 200, y: 150))
    }

    func testFrontmostWindow() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func w(_ pid: Int32, _ r: CGRect, layer: Int = 0, alpha: Double = 1) -> WindowInfo { WindowInfo(pid: pid, layer: layer, alpha: alpha, frame: r) }
        let good = CGRect(x: 100, y: 100, width: 500, height: 400)
        let list = [w(1, good, layer: 25), w(2, good, alpha: 0), w(3, good), w(4, CGRect(x: 0, y: 0, width: 20, height: 20)),
                    w(5, CGRect(x: 900, y: 0, width: 600, height: 400)), w(6, good), w(7, good)]
        XCTAssertEqual(WindowInfo.frontmost(in: list, on: display, excluding: [3])?.pid, 6)
        XCTAssertNil(WindowInfo.frontmost(in: list, on: display.offsetBy(dx: 5000, dy: 0), excluding: []))
    }
}

final class CalibrationTests: XCTestCase {
    func testAnchorStaysZeroAndSignFlipsPitchOnly() throws {
        var c = Calibration(anchor: "a", sign: 1)
        c.set(ScreenAngle(yaw: 9, pitch: 9), for: "a")
        c.set(ScreenAngle(yaw: 40, pitch: 10), for: "b")
        XCTAssertEqual(c.angles["a"], ScreenAngle(yaw: 0, pitch: 0))
        XCTAssertEqual(c.converted(toSign: 1), c)
        let f = c.converted(toSign: -1)
        XCTAssertEqual(f.angles["b"], ScreenAngle(yaw: 40, pitch: -10))
        XCTAssertEqual(f.converted(toSign: 1), c)
        XCTAssertEqual(try JSONDecoder().decode(Calibration.self, from: JSONEncoder().encode(f)), f)
    }

    /// The claim behind `converted`, checked against the real tracker.
    func testSignFlipAgreesWithHeadTracker() {
        func angles(sign: Float) -> HeadAngles {
            var h = HeadTracker(lateralSign: sign)
            h.update(gyro: .zero, accel: SIMD3(0, 1, 0), dt: 0)
            for _ in 0..<60 { h.update(gyro: SIMD3(0, 0.5, 0), accel: SIMD3(0, 1, 0), dt: 1 / 60) }
            for _ in 0..<60 { h.update(gyro: SIMD3(0.4, 0, 0), accel: .init(0, 2, 0), dt: 1 / 60) }
            return h.angles
        }
        let a = angles(sign: 1), b = angles(sign: -1)
        XCTAssertGreaterThan(abs(a.pitch), 15)
        XCTAssertEqual(a.pitch, -b.pitch, accuracy: 0.1)
        XCTAssertEqual(a.yaw, b.yaw, accuracy: 0.1)
    }

    func testAmbiguousPair() {
        var c = Calibration(anchor: "a", sign: 1)
        c.set(ScreenAngle(yaw: 40, pitch: 0), for: "b")
        XCTAssertNil(c.ambiguousPair())
        c.set(ScreenAngle(yaw: 45, pitch: 0), for: "c")
        XCTAssertEqual(c.ambiguousPair().map { [$0.0, $0.1] }, ["b", "c"])
    }

    func testZeroGuard() {
        var z = ZeroGuard()
        z.sample(at: 0)
        XCTAssertFalse(z.isValid)
        z.recentred(); z.sample(at: 1); XCTAssertTrue(z.isValid)
        z.sample(at: 4); XCTAssertFalse(z.isValid)
    }

    func testDisplayKeys() {
        XCTAssertEqual(stableDisplayKeys([("u", 500, 0), ("v", 0, 0), ("u", -500, 0), ("u", 500, 100)]), ["u#2", "v", "u", "u#3"])
    }

    func testAxisCheck() {
        func run(_ pitch: @escaping (Double) -> Float, yaw: Float = 0) -> AxisCheck.Result? {
            var c = AxisCheck()
            for i in 0..<600 {
                let t = Double(i) / 60
                if let r = c.step(time: t, angles: HeadAngles(yaw: yaw, pitch: pitch(t))) { return r }
            }
            return nil
        }
        XCTAssertEqual(run { Float(min($0 * 20, 30)) }, .correct)
        XCTAssertEqual(run { -Float(min($0 * 20, 30)) }, .inverted)
        XCTAssertEqual(run { _ in 5 }, .timedOut)
        XCTAssertEqual(run({ _ in 20 }, yaw: 60), .timedOut, "turned sideways instead")
        XCTAssertEqual(run { $0 < 0.2 ? -20 : 25 }, .correct, "a brief dip first")
    }
}

final class GestureTests: XCTestCase {
    /// Deterministic noise of about ±0.3 degrees.
    func noise(_ i: Int) -> Double { 0.3 * sin(Double(i) * 12.9898) }

    func run(_ seconds: Double, _ f: (Double) -> (yaw: Double, pitch: Double)) -> [HeadGesture] {
        var d = GestureDetector()
        return (0..<Int(seconds * 60)).compactMap { i in
            let t = Double(i) / 60, a = f(t)
            return d.step(time: t, angles: HeadAngles(yaw: Float(ScreenAngle.wrap(a.yaw + noise(i))), pitch: Float(a.pitch + noise(i + 7))))
        }
    }

    /// `n` dips of `size` degrees, each lasting `period`, starting at 3 s.
    func dips(_ t: Double, _ n: Int, _ size: Double, _ period: Double) -> Double {
        let p = (t - 3) / period
        return p < 0 || p > Double(n) ? 0 : -size * (1 - cos(2 * .pi * p)) / 2
    }
    func shakes(_ t: Double, _ n: Int, _ size: Double, _ period: Double) -> Double {
        let p = (t - 3) / period
        return p < 0 || p > Double(n) ? 0 : size * sin(2 * .pi * p)
    }

    func testNodTwice() {
        for period in [0.35, 0.5, 0.8] {
            for size in [10.0, 18, 30] {
                XCTAssertEqual(run(8) { (0.15 * self.dips($0, 2, size, period), -5 + self.dips($0, 2, size, period)) }, [.nodTwice], "\(period) \(size)")
            }
        }
        XCTAssertEqual(run(8) { (0, -self.dips($0, 2, 15, 0.5)) }, [.nodTwice], "up first")
    }

    func testShakeTwiceAlsoAcrossTheWrap() {
        for base in [0.0, 179] {
            XCTAssertEqual(run(8) { (base + self.shakes($0, 2, 14, 0.6), 0) }, [.shakeTwice])
        }
    }

    func testSingleNodAndSingleShake() {
        XCTAssertEqual(run(8) { (0, self.dips($0, 1, 20, 0.5)) }, [])
        XCTAssertEqual(run(8) { (self.shakes($0, 1, 20, 0.5), 0) }, [])
    }

    func testSmallOrSlowMovement() {
        XCTAssertEqual(run(20) { (2 * sin($0 * 11), 2.5 * sin($0 * 12)) }, [], "walking or chewing")
        XCTAssertEqual(run(40) { (40 * sin($0 * 1.5), 15 * sin($0 * 1.1)) }, [], "slow looking around")
        XCTAssertEqual(run(12) { (0, self.dips($0, 3, 20, 2)) }, [], "slow nods")
        XCTAssertEqual(run(60) { ($0 * 3, $0 * -0.2) }, [], "drift")
    }

    /// Quick turns between two screens, resting on each.
    func testGlancingBackAndForth() {
        for hold in [0.4, 0.8, 1.5] {
            XCTAssertEqual(run(20) { t in
                let cycle = 2 * (hold + 0.25), p = t.truncatingRemainder(dividingBy: cycle)
                func ramp(_ x: Double) -> Double { let c = min(max(x / 0.25, 0), 1); return c * c * (3 - 2 * c) }
                return (40 * (ramp(p) - ramp(p - hold - 0.25)), 0)
            }, [], "\(hold)")
        }
    }

    func testDiagonalAndHugeMovement() {
        XCTAssertEqual(run(8) { (self.dips($0, 2, 20, 0.5), self.dips($0, 2, 20, 0.5)) }, [])
        XCTAssertEqual(run(8) { (self.shakes($0, 2, 60, 0.8), 0) }, [])
    }

    func testNodAfterRestingElsewhere() {
        XCTAssertEqual(run(8) { (0, ($0 > 1.5 ? -3 : 0) + self.dips($0, 2, 15, 0.5)) }, [.nodTwice])
    }

    func testCooldownAndGap() {
        XCTAssertEqual(run(8) { (0, self.dips($0, 4, 15, 0.4)) }, [.nodTwice], "four nods are one gesture")
        var d = GestureDetector(), out = 0
        for i in 0..<600 {
            let t = Double(i) / 60
            // Data missing in the middle of the nods.
            if t > 3.3, t < 3.8 { continue }
            if d.step(time: t, angles: HeadAngles(pitch: Float(dips(t, 2, 15, 0.5)))) != nil { out += 1 }
        }
        XCTAssertEqual(out, 0)
    }
}

final class WearTests: XCTestCase {
    final class Env: WearEnvironment {
        var playing: Set<Int32> = []
        var device: String? = "glasses"
        var muted: [String: Bool] = ["glasses": false, "mac": false]
        func playingProcesses() -> Set<Int32> { playing }
        func outputDevice() -> String? { device }
        func isMuted(_ d: String) -> Bool? { muted[d] }
    }

    var env = Env()
    var w = WearAutomation()
    var t = 0.0
    let all = WearActions(pauseMedia: true, mute: true, lockScreen: true)

    override func setUp() { env = Env(); w = WearAutomation(); t = 0 }

    func run(_ worn: Bool?, _ seconds: Double, _ actions: WearActions) -> [WearCommand] {
        var out: [WearCommand] = []
        for _ in 0..<Int(seconds * 4) {
            t += 0.25
            let c = w.step(time: t, worn: worn, actions: actions, env: env)
            for case .mute(let d) in c { env.muted[d] = true }
            for case .unmute(let d) in c { env.muted[d] = false }
            out += c
        }
        return out
    }

    func testDebounce() {
        var d = WearDebouncer()
        XCTAssertNil(d.step(time: 0, worn: false)); XCTAssertNil(d.step(time: 3, worn: false))
        XCTAssertEqual(d.stable, false, "baseline, no event")
        XCTAssertNil(d.step(time: 4, worn: true)); XCTAssertNil(d.step(time: 5.5, worn: false))
        XCTAssertNil(d.step(time: 6, worn: true)); XCTAssertNil(d.step(time: 7.9, worn: true))
        XCTAssertEqual(d.step(time: 8, worn: true), .putOn)
        XCTAssertNil(d.step(time: 9, worn: false)); XCTAssertNil(d.step(time: 10, worn: nil))
        XCTAssertNil(d.step(time: 11.5, worn: false), "unknown restarts the wait")
        XCTAssertEqual(d.step(time: 13.5, worn: false), .takenOff)
    }

    func testPauseConfirmedThenResumed() {
        env.playing = [7]
        XCTAssertEqual(run(true, 3, all), [])
        XCTAssertEqual(run(false, 3, all), [.pause, .mute("glasses"), .lock])
        env.playing = []
        XCTAssertEqual(run(false, 60, all), [])
        XCTAssertEqual(run(true, 3, all), [.unmute("glasses"), .play])
        XCTAssertEqual(run(true, 60, all), [])
    }

    func testNothingPlayingNeverStartsPlayback() {
        _ = run(true, 3, all)
        XCTAssertEqual(run(false, 5, WearActions(pauseMedia: true)), [])
        XCTAssertEqual(run(true, 5, WearActions(pauseMedia: true)), [])
    }

    func testShortSoundAtRemovalIsNotMedia() {
        _ = run(true, 3, all)
        env.playing = [9]
        XCTAssertEqual(run(false, 1, WearActions(pauseMedia: true)), [])
        env.playing = []
        XCTAssertEqual(run(false, 3, WearActions(pauseMedia: true)), [])
    }

    func testPauseThatHadNoEffectIsNotResumed() {
        env.playing = [7]
        _ = run(true, 3, all)
        XCTAssertEqual(run(false, 30, WearActions(pauseMedia: true)), [.pause])
        env.playing = []
        XCTAssertEqual(run(false, 5, WearActions(pauseMedia: true)), [], "stopped long after, not by us")
        XCTAssertEqual(run(true, 5, WearActions(pauseMedia: true)), [])
    }

    func testDoesNotPlayOverOtherSound() {
        env.playing = [7]
        _ = run(true, 3, all); _ = run(false, 3, WearActions(pauseMedia: true))
        env.playing = []; _ = run(false, 1, WearActions(pauseMedia: true))
        env.playing = [8]
        XCTAssertEqual(run(true, 3, WearActions(pauseMedia: true)), [])
    }

    func testMuteOnlyUndoesOwnMute() {
        let m = WearActions(mute: true)
        env.muted["glasses"] = true
        _ = run(true, 3, m)
        XCTAssertEqual(run(false, 3, m), [], "already muted")
        XCTAssertEqual(run(true, 3, m), [])
        env.muted["glasses"] = false
        XCTAssertEqual(run(false, 3, m), [.mute("glasses")])
        env.muted["glasses"] = false
        XCTAssertEqual(run(true, 3, m), [], "the user unmuted it")
        XCTAssertEqual(run(false, 3, m), [.mute("glasses")])
        env.device = "mac"
        XCTAssertEqual(run(true, 3, WearActions()), [.unmute("glasses")], "even if switched off meanwhile")
        env.device = "hdmi"
        XCTAssertEqual(run(false, 3, m), [], "device without mute")
    }

    func testAllOffDoesNothing() {
        env.playing = [7]
        XCTAssertEqual(run(true, 3, WearActions()) + run(false, 3, WearActions()) + run(true, 3, WearActions()), [])
    }

    func testReleaseOnQuit() {
        _ = run(true, 3, all); _ = run(false, 3, WearActions(mute: true))
        XCTAssertEqual(w.release(env: env), [.unmute("glasses")])
        XCTAssertEqual(w.release(env: env), [])
    }
}

final class PostureTests: XCTestCase {
    var p = PostureTracker(totals: PostureTotals(day: "d1"))
    var config = PostureConfig()
    var t = 0.0

    override func setUp() {
        p = PostureTracker(totals: PostureTotals(day: "d1")); t = 0
        config = PostureConfig(); config.downMinutes = 2; config.stillMinutes = 10; config.cooldownMinutes = 5
    }

    func run(_ seconds: Double, pitch: Double, yaw: (Double) -> Double = { _ in 0 }, worn: Bool = true, day: String = "d1") -> [PostureAlert] {
        (0..<Int(seconds * 10)).compactMap { _ in
            t += 0.1
            return p.step(time: t, day: day, worn: worn, angles: ScreenAngle(yaw: yaw(t), pitch: pitch), config: config)
        }
    }
    func sway(_ t: Double) -> Double { 40 * sin(t / 5) }

    func testTotals() {
        _ = run(60, pitch: -25); _ = run(60, pitch: -10); _ = run(60, pitch: -25, worn: false)
        XCTAssertEqual(p.totals.worn, 120, accuracy: 0.3)
        XCTAssertEqual(p.totals.down, 60, accuracy: 0.3)
    }

    func testGapsAreNotCounted() {
        _ = run(10, pitch: -25); t += 3600; _ = run(10, pitch: -25)
        XCTAssertEqual(p.totals.down, 20, accuracy: 0.3)
    }

    func testHeadDownAlertWithBriefLookUpAndCooldown() {
        XCTAssertEqual(run(100, pitch: -30, yaw: sway), [])
        XCTAssertEqual(run(3, pitch: 0, yaw: sway), [])
        XCTAssertEqual(run(25, pitch: -30, yaw: sway), [.headDown])
        XCTAssertTrue(p.isOverdue)
        XCTAssertEqual(run(240, pitch: -30, yaw: sway), [], "cooldown")
        XCTAssertEqual(run(60, pitch: -30, yaw: sway), [.headDown])
        _ = run(6, pitch: 0, yaw: sway)
        XCTAssertFalse(p.isOverdue)
        XCTAssertEqual(run(110, pitch: -30, yaw: sway), [], "a real break starts over")
        XCTAssertEqual(p.totals.alerts, 2)
    }

    func testStillness() {
        XCTAssertEqual(run(590, pitch: 0, yaw: { $0 * 0.02 }), [], "drift is not movement")
        XCTAssertEqual(run(20, pitch: 0, yaw: { $0 * 0.02 }), [.still])
        XCTAssertEqual(p.totals.longestStill, 610, accuracy: 1)
        _ = run(10, pitch: 0, yaw: { _ in 50 })
        XCTAssertFalse(p.isOverdue)
        XCTAssertEqual(run(700, pitch: 0, yaw: sway), [], "moving about")
    }

    func testTakingOffAndRecentring() {
        _ = run(300, pitch: 0); _ = run(10, pitch: 0, worn: false)
        XCTAssertEqual(run(590, pitch: 0), [], "taking them off ends the spell")
        p.recentred()
        XCTAssertEqual(run(20, pitch: 0, yaw: { _ in 90 }), [.still], "a recentre does not")
    }

    func testNewDay() {
        _ = run(60, pitch: -25); _ = run(5, pitch: -25, day: "d2")
        XCTAssertEqual(p.totals.day, "d2")
        XCTAssertEqual(p.totals.worn, 5, accuracy: 0.2)
    }
}
