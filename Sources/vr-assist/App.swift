import AppKit
import AssistKit

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Key { static let settings = "settings", calibration = "calibration", posture = "posture" }

    /// The packaged app has this name as its bundle id, and then the suite initialiser returns nil:
    /// `.standard` is the same storage there.
    private let defaults = UserDefaults(suiteName: "my-vr.assist") ?? .standard
    private let session = HeadSession()
    private let audio = AudioSystem()
    private let hud = HUD()
    private let prompt = Prompt()
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey!
    private var hotKeyWorks = false
    private var signals: [DispatchSourceSignal] = []
    private var timer: Timer?

    private var settings = AssistSettings()
    private var calibration: Calibration?
    private var sign: Double = 1
    private var displays: [Display] = []
    private var state: (connected: Bool, worn: Bool?) = (false, nil)
    private var angles = HeadAngles()

    private var zero = ZeroGuard()
    private var focus = FocusDecider()
    private var pointers = PointerMemory()
    private var gestures = GestureDetector()
    private var wear = WearAutomation()
    private var posture = PostureTracker(totals: PostureTotals(day: ""))
    private var savedTotals = PostureTotals(day: "")

    /// A guided step is on screen: no automatic actions meanwhile.
    private var isGuiding = false
    private var menuIsOpen = false
    private var iconName = ""
    private var axis: AxisCheck?

    /// Keeps running while the Mac sleeps, so that sleep counts as a break in the data.
    private var now: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    private var today: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    /// Settled on the head, so that handling the glasses is not taken for looking around.
    private var isWorn: Bool { state.worn == true && wear.debouncer.stable == true }

    // MARK: Life cycle

    func applicationDidFinishLaunching(_ n: Notification) {
        settings = load(AssistSettings.self, Key.settings) ?? AssistSettings()
        sign = (HeadSession.sharedDefaults.object(forKey: HeadSession.lateralSignKey) as? Double ?? 1) < 0 ? -1 : 1
        calibration = load(Calibration.self, Key.calibration)?.converted(toSign: sign)
        savedTotals = load(PostureTotals.self, Key.posture) ?? PostureTotals(day: today)
        posture = PostureTracker(totals: savedTotals)
        applySettings()
        refreshDisplays()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        hotKey = HotKey { [weak self] in self?.recentre() }
        hotKeyWorks = hotKey.register()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshDisplays()
        }
        for s in [SIGINT, SIGTERM] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        session.onState = { [weak self] in self?.state = ($0.connected, $0.worn); self?.updateIcon() }
        session.onAngles = { [weak self] in self?.handle($0) }
        session.start()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        print("vr-assist 已在菜单栏运行（眼镜图标）。按 Ctrl-C 或从菜单退出。")
    }

    func applicationWillTerminate(_ n: Notification) {
        perform(wear.release(env: audio))
        saveTotals()
        session.stop()
    }

    private func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: key) }
    }

    private func change(_ edit: (inout AssistSettings) -> Void) {
        let old = settings
        edit(&settings)
        save(settings, Key.settings)
        applySettings()
        if settings.focusEnabled != old.focusEnabled { focus.reset() }
        if settings.gesturesEnabled != old.gesturesEnabled { gestures.reset() }
        updateIcon()
    }

    private func applySettings() {
        focus.dwell = settings.dwell
        focus.inputGrace = settings.inputGrace
    }

    private func refreshDisplays() {
        displays = Display.usable()
        focus.reset()
    }

    private func saveTotals() {
        guard posture.totals != savedTotals else { return }
        savedTotals = posture.totals
        save(savedTotals, Key.posture)
    }

    // MARK: Data

    private func handle(_ a: HeadAngles) {
        angles = a
        let t = now
        let wasValid = zero.isValid
        zero.sample(at: t)
        if wasValid, !zero.isValid { focus.reset() }

        if axis != nil { stepAxis(t); return }
        guard isWorn, !isGuiding else { focus.reset(); gestures.reset(); return }

        if settings.gesturesEnabled, settings.nodAction != .none || settings.shakeAction != .none,
           let g = gestures.step(time: t, angles: a) {
            perform(g == .nodTwice ? settings.nodAction : settings.shakeAction)
        }
        if settings.focusEnabled { stepFocus(t) }
    }

    private func stepFocus(_ t: Double) {
        let here = Pointer.location
        let under = displays.first { $0.bounds.contains(here) }
        if let under { pointers.note(here, on: under.key, bounds: under.bounds) }
        guard zero.isValid, !menuIsOpen, let calibration else { return }
        let input = FocusInput(
            time: t, angles: ScreenAngle(angles),
            keyAge: Pointer.age(.keyDown),
            pointerAge: Pointer.age(.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel, .flagsChanged),
            buttonDown: Pointer.buttonDown)
        let present = Set(displays.map(\.key))
        guard let key = focus.step(input, targets: calibration.angles.filter { present.contains($0.key) }),
              let target = displays.first(where: { $0.key == key }) else { return }
        if under?.key != key { Pointer.move(to: pointers.destination(on: key, bounds: target.bounds)) }
        WindowFocus.focusFrontmost(on: target.bounds)
    }

    private func tick() {
        let t = now
        let commands = wear.step(time: t, worn: state.worn, actions: settings.wearEnabled ? settings.wear : WearActions(), env: audio)
        perform(commands)

        if settings.postureEnabled, axis == nil {
            // Pitch means nothing until the wearer has said where straight ahead is.
            let counted = isWorn && session.isTracking && zero.isValid
            let alert = posture.step(time: t, day: today, worn: counted, angles: ScreenAngle(angles), config: settings.posture)
            if let alert {
                show(alert == .headDown ? "低头有一会儿了，抬头看看远处" : "很久没动了，活动一下脖子", seconds: 6)
                saveTotals()
            } else if posture.totals.worn - savedTotals.worn > 60 || posture.totals.day != savedTotals.day {
                saveTotals()
            }
        }
        updateIcon()
    }

    // MARK: Actions

    private func perform(_ action: GestureAction) {
        switch action {
        case .none: break
        case .playPause, .nextTrack:
            guard WindowFocus.isTrusted else { show("媒体键需要辅助功能权限"); return }
            Media.pressKey(action == .playPause ? NX_KEYTYPE_PLAY : NX_KEYTYPE_NEXT)
        case .missionControl: Desktop.missionControl()
        case .recentre:
            // The gesture is recognised just before the head is back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.recentre() }
        }
    }

    private func perform(_ commands: [WearCommand]) {
        for c in commands {
            switch c {
            case .pause: Media.send(.pause)
            case .play: Media.send(.play)
            case .mute(let d): audio.setMuted(true, d)
            case .unmute(let d): audio.setMuted(false, d)
            case .lock: Desktop.lock()
            }
        }
    }

    private func recentre() {
        guard !isGuiding else { return }
        guard session.isTracking else { show("没有收到眼镜的头部数据"); return }
        setZero()
        let name = calibration.flatMap { c in displays.first { $0.key == c.anchor }?.name }
        show(name.map { "已回正到「\($0)」" } ?? "已回正")
    }

    private func setZero() {
        session.recenter()
        zero.recentred()
        focus.reset()
        gestures.reset()
        posture.recentred()
    }

    private func show(_ text: String, seconds: Double = 2.5) {
        let p = Pointer.location
        let screen = displays.first { $0.bounds.contains(p) } ?? displays.first
        hud.show(text, on: screen?.screen, seconds: seconds)
    }

    // MARK: Screen calibration

    private func calibrateAll() {
        guard begin() else { return }
        calibrate(displays, into: nil)
    }

    /// The first screen confirmed becomes the anchor.
    private func calibrate(_ queue: [Display], into result: Calibration?) {
        guard let d = queue.first else {
            end()
            if let result { store(result) }
            return
        }
        let rest = Array(queue.dropFirst())
        prompt.show("请看着这里", """
        「\(d.name)」，还剩 \(queue.count) 个屏幕。头正对这块屏幕，按回车记录。
        \(result == nil ? "第一块记录的屏幕是主屏，以后回正时都要看着它。" : "不想用头切换到的屏幕可以跳过。")
        """, on: d.screen, buttons: [
            ("记录", { [weak self] in
                guard let self else { return }
                guard session.isTracking else { return fail("没有收到眼镜的头部数据，校准已取消") }
                if var c = result {
                    guard zero.isValid else { return fail("头部数据中断过，请重新校准") }
                    c.set(ScreenAngle(session.angles), for: d.key)
                    calibrate(rest, into: c)
                } else {
                    setZero()
                    calibrate(rest, into: Calibration(anchor: d.key, sign: sign))
                }
            }),
            ("跳过", { [weak self] in self?.calibrate(rest, into: result) }),
            ("取消", { [weak self] in
                self?.fail(result == nil ? "校准已取消" : "校准已取消，请看着主屏重新回正")
                if result != nil { self?.zero.invalidate() }
            }),
        ])
    }

    private func recalibrate(_ d: Display) {
        guard let old = calibration, d.key != old.anchor else { return }
        guard zero.isValid else { show("请先看着主屏回正"); return }
        guard begin() else { return }
        prompt.show("请看着这里", "头正对「\(d.name)」，按回车记录。", on: d.screen, buttons: [
            ("记录", { [weak self] in
                guard let self else { return }
                guard session.isTracking, zero.isValid else { return fail("头部数据中断，未记录") }
                var c = old
                c.set(ScreenAngle(session.angles), for: d.key)
                end()
                store(c)
            }),
            ("取消", { [weak self] in self?.end() }),
        ])
    }

    private func store(_ c: Calibration) {
        calibration = c
        save(c, Key.calibration)
        focus.reset()
        if let (a, b) = c.ambiguousPair() {
            func name(_ k: String) -> String { displays.first { $0.key == k }?.name ?? "屏幕" }
            show("已保存，但「\(name(a))」和「\(name(b))」方向太接近，可能分不清", seconds: 5)
        } else {
            show("已保存 \(c.angles.count) 个屏幕")
        }
    }

    private func begin() -> Bool {
        guard !isGuiding else { return false }
        guard session.isTracking else { show("没有收到眼镜的头部数据"); return false }
        guard !displays.isEmpty else { return false }
        isGuiding = true
        return true
    }
    private func end() { prompt.close(); isGuiding = false }
    private func fail(_ message: String) { end(); show(message, seconds: 4) }

    // MARK: Axis

    private var homeScreen: NSScreen? {
        (displays.first { $0.key == calibration?.anchor } ?? displays.first)?.screen
    }

    private func calibrateAxis() {
        guard begin() else { return }
        prompt.show("抬头校准", "先看着正前方，按回车，然后抬头看天花板并保持，直到听见提示音。", on: homeScreen, buttons: [
            ("开始", { [weak self] in
                guard let self else { return }
                setZero()
                axis = AxisCheck()
                prompt.show("请抬头", "抬头并保持，直到听见提示音。", on: homeScreen, buttons: [])
                // Also ends the step if the data stops.
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    if self?.axis != nil { self?.finishAxis(.timedOut) }
                }
            }),
            ("取消", { [weak self] in self?.end() }),
        ])
    }

    private func stepAxis(_ t: Double) {
        if let r = axis?.step(time: t, angles: angles) { finishAxis(r) }
    }

    private func finishAxis(_ r: AxisCheck.Result) {
        axis = nil
        guard r != .timedOut else {
            zero.invalidate()
            return fail("没有检测到明显的抬头，方向设置没有改动，请重新回正")
        }
        if r == .inverted {
            sign = -sign
            session.setLateralSign(Float(sign))
            if let c = calibration?.converted(toSign: sign) { calibration = c; save(c, Key.calibration) }
        }
        NSSound(named: "Glass")?.play()
        prompt.show(r == .inverted ? "方向已改正" : "方向本来就正确", "请看回主屏正中，按回车回正。", on: homeScreen, buttons: [
            ("回正", { [weak self] in self?.end(); self?.recentre() }),
        ])
        zero.invalidate()
    }

    // MARK: Menu

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let overdue = settings.postureEnabled && posture.isOverdue
        let name = overdue ? "exclamationmark.triangle" : state.connected ? "eyeglasses" : "eyeglasses.slash"
        guard iconName != name else { return }
        iconName = name
        button.toolTip = overdue ? "该活动脖子了" : "vr-assist"
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: overdue ? "该活动脖子了" : "vr-assist")
            ?? NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "vr-assist")
        button.appearsDisabled = !state.connected
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false; focus.reset() }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        m.info(statusLine)
        if session.isTracking {
            m.info(String(format: "左右 %+.0f°  上下 %+.0f°  侧倾 %+.0f°", angles.yaw, angles.pitch, angles.roll))
        }
        m.item("回正（看着主屏）", hotKeyWorks ? "⌃⌥⌘R" : "快捷键被占用") { [weak self] in self?.recentre() }
        m.addItem(.separator())

        m.item("头部对焦", on: settings.focusEnabled) { [weak self] in self?.change { $0.focusEnabled.toggle() } }
        if settings.focusEnabled {
            if calibration == nil { m.info("  还没有校准屏幕") }
            else if !zero.isValid { m.info("  等待回正：看着主屏按一次回正") }
            if !WindowFocus.isTrusted { m.info("  没有辅助功能权限：只移动指针，不切换窗口") }
        }
        m.submenu("屏幕校准") { s in
            s.item("校准所有屏幕…") { [weak self] in self?.calibrateAll() }
            s.addItem(.separator())
            for d in displays {
                let title = "\(d.name)  \(Int(d.bounds.width))×\(Int(d.bounds.height))"
                if let a = calibration?.angles[d.key] {
                    if d.key == calibration?.anchor { s.info("\(title)  主屏") }
                    else { s.item(String(format: "%@  左右 %+.0f° 上下 %+.0f°，重新记录…", title, a.yaw, a.pitch)) { [weak self] in self?.recalibrate(d) } }
                } else if calibration != nil {
                    s.item("\(title)  未校准，记录…") { [weak self] in self?.recalibrate(d) }
                } else {
                    s.info("\(title)  未校准")
                }
            }
        }
        m.submenu("对焦设置") { s in
            s.choices("停留时间", [0.2, 0.35, 0.5, 0.8], settings.dwell, { "\(Int($0 * 1000)) 毫秒" }) { [weak self] v in self?.change { $0.dwell = v } }
            s.choices("键鼠操作后等待", [0.3, 0.7, 1.5, 3], settings.inputGrace, { "\($0) 秒" }) { [weak self] v in self?.change { $0.inputGrace = v } }
        }
        m.addItem(.separator())

        m.item("头部手势", on: settings.gesturesEnabled) { [weak self] in self?.change { $0.gesturesEnabled.toggle() } }
        m.submenu("手势动作") { s in
            s.choices("点头两次", GestureAction.allCases, settings.nodAction, \.title) { [weak self] v in self?.change { $0.nodAction = v } }
            s.choices("摇头两次", GestureAction.allCases, settings.shakeAction, \.title) { [weak self] v in self?.change { $0.shakeAction = v } }
        }
        m.addItem(.separator())

        m.item("摘下眼镜时自动处理", on: settings.wearEnabled) { [weak self] in self?.change { $0.wearEnabled.toggle() } }
        m.submenu("摘下时") { s in
            s.item("暂停媒体（戴上后继续）", on: settings.wear.pauseMedia) { [weak self] in self?.change { $0.wear.pauseMedia.toggle() } }
            s.item("静音（戴上后恢复）", on: settings.wear.mute) { [weak self] in self?.change { $0.wear.mute.toggle() } }
            if let d = audio.outputDevice(), audio.isMuted(d) == nil { s.info("  当前输出设备不支持静音") }
            s.item("锁定屏幕", on: settings.wear.lockScreen, enabled: Desktop.canLock) { [weak self] in self?.change { $0.wear.lockScreen.toggle() } }
        }
        m.addItem(.separator())

        m.item("姿势提醒", on: settings.postureEnabled) { [weak self] in self?.change { $0.postureEnabled.toggle() } }
        if settings.postureEnabled {
            if !zero.isValid { m.info("  等待回正后开始统计") }
            let p = posture.totals.day == today ? posture.totals : PostureTotals(day: today)
            func minutes(_ s: Double) -> String { "\(Int(s / 60)) 分钟" }
            m.info("  今天佩戴 \(minutes(p.worn))，低头 \(minutes(p.down))")
            m.info("  最长静止 \(minutes(p.longestStill))，提醒 \(p.alerts) 次")
        }
        m.submenu("姿势设置") { s in
            s.choices("低头角度", [15, 20, 25, 30], settings.posture.downAngle, { "低于正前方 \(Int($0))°" }) { [weak self] v in self?.change { $0.posture.downAngle = v } }
            s.choices("低头多久提醒", [5, 10, 20, 30], settings.posture.downMinutes, { "\(Int($0)) 分钟" }) { [weak self] v in self?.change { $0.posture.downMinutes = v } }
            s.choices("静止多久提醒", [20, 30, 45, 60], settings.posture.stillMinutes, { "\(Int($0)) 分钟" }) { [weak self] v in self?.change { $0.posture.stillMinutes = v } }
            s.choices("两次提醒间隔", [5, 15, 30], settings.posture.cooldownMinutes, { "\(Int($0)) 分钟" }) { [weak self] v in self?.change { $0.posture.cooldownMinutes = v } }
        }
        m.addItem(.separator())

        m.item("抬头校准…") { [weak self] in self?.calibrateAxis() }
        if !WindowFocus.isTrusted { m.item("授予辅助功能权限…") { WindowFocus.askForPermission() } }
        m.item("退出 vr-assist") { NSApp.terminate(nil) }
    }

    private var statusLine: String {
        guard state.connected else { return "眼镜未连接" }
        let worn = state.worn.map { $0 ? "已佩戴" : "未佩戴" } ?? "佩戴状态未知"
        return "眼镜已连接，\(worn)" + (session.isTracking ? "" : "，没有头部数据")
    }
}

extension GestureAction {
    var title: String {
        switch self {
        case .none: "无"
        case .playPause: "播放/暂停"
        case .nextTrack: "下一首"
        case .missionControl: "调度中心"
        case .recentre: "回正"
        }
    }
}

private final class ActionItem: NSMenuItem {
    private var run: () -> Void = {}
    convenience init(_ title: String, run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
    }
    @objc private func fire() { run() }
}

private extension NSMenu {
    func info(_ text: String) {
        let i = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        i.isEnabled = false
        addItem(i)
    }

    func item(_ title: String, _ note: String? = nil, on: Bool = false, enabled: Bool = true, run: @escaping () -> Void) {
        let i = ActionItem(note.map { "\(title)    \($0)" } ?? title, run: run)
        i.state = on ? .on : .off
        i.isEnabled = enabled
        addItem(i)
    }

    func submenu(_ title: String, _ fill: (NSMenu) -> Void) {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu()
        m.autoenablesItems = false
        fill(m)
        i.submenu = m
        addItem(i)
    }

    func choices<T: Equatable>(_ title: String, _ values: [T], _ current: T, _ name: @escaping (T) -> String, set: @escaping (T) -> Void) {
        submenu("\(title)：\(name(current))") { m in
            for v in values { m.item(name(v), on: v == current) { set(v) } }
        }
    }
}
