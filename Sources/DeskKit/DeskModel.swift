import AppKit
import Carbon.HIToolbox
import Combine
import GlassesKit
import ScreenCaptureKit
import SixDoFKit
import StereoKit
import simd

public struct DeskPanel: Identifiable, Equatable {
    public enum Status: Equatable { case live, waiting(String) }
    public let id: UUID
    public var source: PanelSource
    public var placement: PanelPlacement
    /// Points.
    public var size: CGSize
    public var status: Status

    public init(id: UUID = UUID(), source: PanelSource, placement: PanelPlacement, size: CGSize, status: Status = .live) {
        self.id = id; self.source = source; self.placement = placement; self.size = size; self.status = status
    }

    public var title: String {
        switch source {
        case .window(let k): return k.title.isEmpty ? k.appName : k.title
        case .metrics: return "系统状态"
        case .log(let path): return (path as NSString).lastPathComponent
        }
    }
    public var subtitle: String {
        if case .waiting(let why) = status { return why }
        switch source {
        case .window(let k): return k.appName
        case .metrics: return "处理器、内存、网络、时钟"
        case .log(let path): return (path as NSString).abbreviatingWithTildeInPath
        }
    }
    var contentSize: SIMD2<Float> { SIMD2(Float(size.width), Float(size.height)) }
}

/// Things that belong to a panel but are not state for the interface.
private final class PanelRuntime {
    let surface = PanelSurface()
    var window: WindowInfo?
    var capture: WindowCapture?
    var tail: FileTail?
    /// Stopped from the menu bar: do not silently start again.
    var userStopped = false
    var hadPicture = false
}

@MainActor public final class DeskModel: ObservableObject {
    /// Six is what the frame times were measured with.
    public static let maximumPanels = 8

    @Published public var panels: [DeskPanel] = [] { didSet { if panels != oldValue { publishScene(); dirty = true } } }
    @Published public var selection: UUID?
    @Published public var document: DeskDocument { didSet { if document != oldValue { documentChanged() } } }
    @Published public private(set) var gazed: UUID?
    @Published public private(set) var stats = FrameStats()
    @Published public private(set) var plan: OutputPlan?
    @Published public private(set) var head: HeadSession.State?
    @Published public private(set) var tracking = false
    @Published public private(set) var positionTracking = false
    @Published public private(set) var spaceWalkerRunning = false
    @Published public private(set) var screenAllowed = false
    @Published public private(set) var accessibilityAllowed = false
    @Published public private(set) var windows: [WindowInfo] = []
    @Published public var paused = false { didSet { updateOutput() } }
    @Published public var previewStereo = false { didSet { updateOutput() } }
    @Published public var notice: String?

    /// Remembered across launches; off until the user turns it on, because it turns the camera on.
    @Published public var usesHeadPosition: Bool {
        didSet {
            guard usesHeadPosition != oldValue else { return }
            defaults.set(usesHeadPosition, forKey: Self.usesHeadPositionKey)
            // Before `start()` the setting is only recorded.
            guard activity != nil else { return }
            if usesHeadPosition { positionSource?.start() } else { positionSource?.stop() }
            updatePositionStatus()
        }
    }
    /// Why head position is not working, or nil when it is off or fine.
    @Published public private(set) var positionProblem: PositionProblem?

    public enum PositionProblem: Equatable {
        case permissionDenied
        case other(String)
    }

    static let usesHeadPositionKey = "usesHeadPosition"
    public var hasPositionSource: Bool { positionSource != nil }

    private let store: LayoutStore
    private let defaults: UserDefaults
    private let session = HeadSession()
    private let positionSource: HeadPositionSource?
    private let output: OutputController
    private var runtime: [UUID: PanelRuntime] = [:]
    private var scWindows: [CGWindowID: SCWindow] = [:]
    private var hotKeys: HotKeys?
    private var timers: [Timer] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var activity: NSObjectProtocol?
    private var dirty = false
    private var ticks = 0
    private var listing = false
    private let drawing = DispatchQueue(label: "desk-drawing", qos: .utility)
    private var counters: SystemCounters?
    private var cpuHistory: [Double] = []

    /// Does not touch the glasses, the screen or any permission until `start()`.
    public init(makeHeadPosition: (HeadSession) -> HeadPositionSource? = { _ in nil }, store: LayoutStore = LayoutStore(),
                defaults: UserDefaults = .standard) throws {
        self.store = store
        self.defaults = defaults
        usesHeadPosition = defaults.bool(forKey: Self.usesHeadPositionKey)
        let headPosition = makeHeadPosition(session)
        positionSource = headPosition
        document = store.load()
        let session = session
        output = OutputController(renderer: try DeskRenderer(), head: HeadInput(
            orientation: { session.orientation },
            // When tracking drops out the last position holds, so the view does not jump.
            position: { headPosition?.position ?? .zero }))
        output.onGaze = { [weak self] in self?.gazed = $0 }
        output.onStats = { [weak self] in self?.stats = $0 }
    }

    // MARK: Life cycle

    public func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "眼镜画面")
        session.onState = { [weak self] s in self?.head = s }
        session.start()
        if usesHeadPosition { positionSource?.start() }

        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.updateOutput() }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observe(ws, n) { [weak self] in self?.updateOutput() }
        }

        let keys = HotKeys()
        keys.add(kVK_ANSI_F, "⌃⌥⌘F") { [weak self] in self?.focusGazed() }
        keys.add(kVK_ANSI_R, "⌃⌥⌘R") { [weak self] in self?.recenter() }
        keys.add(kVK_ANSI_D, "⌃⌥⌘D") { [weak self] in self?.paused.toggle() }
        for (i, k) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6].enumerated() {
            keys.add(k, "⌃⌥⌘\(i + 1)") { [weak self] in
                guard let self, i < panels.count else { return }
                focus(panels[i].id)
            }
        }
        if !keys.failed.isEmpty { notice = "这些快捷键已被其他程序占用：\(keys.failed.joined(separator: "、"))" }
        hotKeys = keys

        load(document.last)
        updateOutput()
        tick()
        timers = [timer(1) { $0.tick() }, timer(0.3) { $0.pollLogs() }]
    }

    public func stop() {
        timers.forEach { $0.invalidate() }; timers = []
        observers.forEach { $0.0.removeObserver($0.1) }; observers = []
        hotKeys?.removeAll(); hotKeys = nil
        output.close()
        runtime.values.forEach { $0.capture?.stop() }
        positionSource?.stop()
        session.stop()
        if dirty { save() }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func timer(_ interval: TimeInterval, _ body: @escaping @MainActor (DeskModel) -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated(body) }))
    }

    private func updateOutput() {
        // `start()` has not run yet.
        guard activity != nil else { return }
        spaceWalkerRunning = HeadSession.spaceWalkerIsRunning
        output.apply(.decide(glassesSideBySide: GlassesScreen.find().map(GlassesScreen.isSideBySide),
                             spaceWalkerRunning: spaceWalkerRunning, paused: paused, previewStereo: previewStereo))
        if plan != output.plan { plan = output.plan }
        if plan == nil || plan == .paused { stats = FrameStats() }
    }

    private func publishScene() {
        output.scene = DeskScene(panels: panels.compactMap { p in
            runtime[p.id].map { ScenePanel(id: p.id, geometry: PanelGeometry(p.placement, contentSize: p.contentSize), surface: $0.surface) }
        }, environment: document.environment)
    }

    private func documentChanged() {
        output.extraPrediction = document.extraPredictionMilliseconds / 1000
        publishScene()
        dirty = true
    }

    private func save() {
        dirty = false
        document.last = snapshot()
        do { try store.save(document) } catch { notice = "布局没有保存：\(error.localizedDescription)" }
        dirty = false
    }

    private func tick() {
        ticks += 1
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<DeskModel, T>, _ v: T) { if self[keyPath: path] != v { self[keyPath: path] = v } }
        set(\.screenAllowed, WindowList.isAllowed)
        set(\.accessibilityAllowed, WindowFocus.isAllowed)
        set(\.tracking, session.isTracking)
        updatePositionStatus()
        updateOutput()
        checkWindows()
        if screenAllowed, ticks % 3 == 1, NSApp?.isActive == true || panels.contains(where: { $0.isWaitingWindow && runtime[$0.id]?.capture == nil && runtime[$0.id]?.userStopped == false }) { refreshWindows() }
        drawMetrics()
        if dirty { save() }
    }

    // MARK: Head

    private func updatePositionStatus() {
        let tracking = usesHeadPosition && positionSource?.isTracking == true
        if positionTracking != tracking { positionTracking = tracking }
        var problem: PositionProblem?
        if usesHeadPosition, let camera = positionSource as? CameraHeadPosition {
            switch camera.status {
            case .permissionDenied: problem = .permissionDenied
            case .needsAppBundle: problem = .other("摄像头只能在打包后的 App 里使用，请用 scripts/make-app.sh 打包。")
            case .noCamera: problem = .other("没有找到可用的摄像头。")
            case .failed(let why): problem = .other("摄像头出错：\(why)")
            case .stopped, .waitingForPermission, .searching, .tracking: break
            }
        }
        if positionProblem != problem { positionProblem = problem }
    }

    public func openCameraSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }

    public func recenter() {
        session.recenter()
        positionSource?.recenter()
        output.recentered()
    }

    public func flipLeftRight() {
        let saved = HeadSession.sharedDefaults.object(forKey: HeadSession.lateralSignKey) as? Double ?? 1
        session.setLateralSign(saved < 0 ? 1 : -1)
        output.recentered()
    }

    // MARK: Panels

    public func addWindow(_ w: WindowInfo) {
        guard let id = add(.window(WindowKey(w)), size: w.frame.size, status: .waiting("正在连接窗口…")) else { return }
        showPlaceholder(id, "正在连接「\(w.label)」…")
        connect(id, to: w)
    }

    public func addMetrics() {
        guard !panels.contains(where: { $0.source == .metrics }) else { return }
        if add(.metrics, size: PanelDrawing.metricsSize) != nil { drawMetrics() }
    }

    public func addLog(_ url: URL) {
        guard let id = add(.log(path: url.path), size: PanelDrawing.logSize) else { return }
        startLog(id, url)
    }

    public func remove(_ id: UUID) {
        runtime.removeValue(forKey: id)?.capture?.stop()
        panels.removeAll { $0.id == id }
        if selection == id { selection = panels.first?.id }
    }

    private func add(_ source: PanelSource, size: CGSize, status: DeskPanel.Status = .live) -> UUID? {
        guard panels.count < Self.maximumPanels else { notice = "最多 \(Self.maximumPanels) 个面板。"; return nil }
        let s = SIMD2(Float(size.width), Float(size.height))
        let p = DeskPanel(source: source, placement: Arranger.next(after: panels.map { ($0.placement, $0.contentSize) }, size: s), size: size, status: status)
        runtime[p.id] = PanelRuntime()
        panels.append(p)
        selection = p.id
        return p.id
    }

    public func arrange(_ style: ArrangeStyle) {
        let new = Arranger.arrange(panels.map { ($0.placement, $0.contentSize) }, style: style)
        var copy = panels
        for i in copy.indices { copy[i].placement = new[i] }
        panels = copy
    }

    /// One captured pixel on one display pixel, for the selected panel.
    public func oneToOneScale(_ id: UUID) -> Float {
        guard let p = panels.first(where: { $0.id == id }), let w = runtime[id]?.surface.pixelWidth, w > 0, p.size.width > 0 else { return 1 }
        return EyePixels.oneToOneScale(pixelsPerPoint: Float(w) / Float(p.size.width))
    }

    private func showPlaceholder(_ id: UUID, _ text: String) {
        guard let r = runtime[id], let p = panels.first(where: { $0.id == id }) else { return }
        if let image = PanelDrawing.placeholder(text, size: p.size) { r.surface.submit(image) }
    }

    // MARK: Windows

    public func requestScreenPermission() { _ = CGRequestScreenCaptureAccess() }
    public func requestAccessibilityPermission() { WindowFocus.requestPermission() }

    public func refreshWindows() {
        guard WindowList.isAllowed, !listing else { return }
        listing = true
        Task {
            defer { listing = false }
            do {
                let found = try await WindowList.load()
                scWindows = Dictionary(found.map { ($0.info.id, $0.window) }, uniquingKeysWith: { a, _ in a })
                let infos = found.map(\.info)
                if windows != infos { windows = infos }
                reconnectWaiting()
            } catch { notice = "无法列出窗口：\(error.localizedDescription)" }
        }
    }

    private func reconnectWaiting() {
        let waiting = panels.filter(\.isWaitingWindow).filter { runtime[$0.id].map { $0.capture == nil && !$0.userStopped } ?? false }
        guard !waiting.isEmpty else { return }
        let used = Set(runtime.values.compactMap { $0.capture == nil ? nil : $0.window?.id })
        let keys = waiting.compactMap { p -> WindowKey? in if case .window(let k) = p.source { return k }; return nil }
        for (p, w) in zip(waiting, WindowMatcher.assign(keys, to: windows.filter { !used.contains($0.id) })) {
            if let w { connect(p.id, to: w) }
        }
    }

    private func connect(_ id: UUID, to w: WindowInfo) {
        guard let r = runtime[id], let sc = scWindows[w.id] else { return }
        let capture = WindowCapture(surface: r.surface)
        r.window = w
        r.capture = capture
        capture.onStop = { [weak self, weak capture] error in
            let byUser = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.Code.userStopped.rawValue
            DispatchQueue.main.async {
                guard let self, let capture else { return }
                if byUser { self.runtime[id]?.userStopped = true }
                self.disconnected(id, capture, byUser ? "你已停止捕获" : "捕获已停止：\(error.localizedDescription)")
            }
        }
        capture.onDelivering = { [weak self, weak capture] delivering in
            DispatchQueue.main.async {
                guard let self, let capture, let r = self.runtime[id], r.capture === capture else { return }
                let why = "窗口在别的桌面或已最小化，把它放到当前桌面就会显示"
                self.update(id) { $0.status = delivering ? .live : .waiting(why) }
                // Once there has been a picture, the last one stays.
                if delivering { r.hadPicture = true } else if !r.hadPicture { self.showPlaceholder(id, why) }
            }
        }
        r.hadPicture = false
        update(id) { $0.size = w.frame.size }
        Task {
            do { try await capture.start(sc) } catch { disconnected(id, capture, "无法捕获：\(error.localizedDescription)") }
        }
    }

    public func reconnect(_ id: UUID) {
        runtime[id]?.userStopped = false
        refreshWindows()
    }

    private func disconnected(_ id: UUID, _ capture: WindowCapture, _ why: String) {
        guard let r = runtime[id], r.capture === capture else { return }
        capture.stop()
        r.capture = nil
        update(id) { $0.status = .waiting(why) }
        showPlaceholder(id, why)
    }

    /// Follows resizes, renames and closed windows.
    private func checkWindows() {
        for p in panels {
            guard let r = runtime[p.id], let capture = r.capture, let w = r.window else { continue }
            guard let now = WindowList.current(w.id) else { disconnected(p.id, capture, "窗口已关闭，等它重新出现"); continue }
            r.window?.frame = now.frame
            if let t = now.title { r.window?.title = t }
            if now.frame.size != p.size { capture.resize(now.frame.size); update(p.id) { $0.size = now.frame.size } }
            if let title = now.title, !title.isEmpty, case .window(var k) = p.source, k.title != title {
                k.title = title
                update(p.id) { $0.source = .window(k) }
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout DeskPanel) -> Void) {
        guard let i = panels.firstIndex(where: { $0.id == id }) else { return }
        var p = panels[i]
        change(&p)
        if p != panels[i] { panels[i] = p }
    }

    public func focusGazed() {
        guard let gazed else { notice = "视线没有落在任何面板上。"; return }
        focus(gazed)
    }

    public func focus(_ id: UUID) {
        guard let p = panels.first(where: { $0.id == id }), case .window = p.source else { return }
        selection = id
        guard let w = runtime[id]?.window, runtime[id]?.capture != nil else { notice = "「\(p.title)」现在没有对应的窗口。"; return }
        switch WindowFocus.focus(w) {
        case .done: notice = nil
        case .appOnly: notice = "只激活了 \(w.appName)，没能找到具体窗口。"
        case .notAllowed: notice = "聚焦窗口需要「辅助功能」权限。"
        case .gone: notice = "\(w.appName) 已退出。"
        }
    }

    // MARK: Native panels

    private func startLog(_ id: UUID, _ url: URL) {
        guard let r = runtime[id] else { return }
        let tail = FileTail(url: url), surface = r.surface
        r.tail = tail
        drawing.async { _ = tail.poll(); Self.draw(tail, on: surface) }
    }

    private nonisolated static func draw(_ tail: FileTail, on surface: PanelSurface) {
        if let image = PanelDrawing.log(tail.buffer.visible, title: tail.url.lastPathComponent, exists: tail.exists) { surface.submit(image) }
    }

    private func pollLogs() {
        for r in runtime.values {
            guard let tail = r.tail else { continue }
            let surface = r.surface
            drawing.async { if tail.poll() { Self.draw(tail, on: surface) } }
        }
    }

    private func drawMetrics() {
        guard let id = panels.first(where: { $0.source == .metrics })?.id, let surface = runtime[id]?.surface else { counters = nil; return }
        let now = SystemCounters.read()
        let m = SystemMetrics(from: counters ?? now, to: now)
        if counters != nil { cpuHistory = (cpuHistory + [m.cpu]).suffix(60) }
        counters = now
        let history = cpuHistory
        drawing.async { if let image = PanelDrawing.metrics(m, cpuHistory: history) { surface.submit(image) } }
    }

    // MARK: Layouts

    private func snapshot() -> [SavedPanel] { panels.map { SavedPanel(source: $0.source, placement: $0.placement) } }

    public func saveLayout(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        document.save(NamedLayout(name: n, panels: snapshot()))
    }

    public func deleteLayout(_ name: String) { document.layouts.removeAll { $0.name == name } }

    public func applyLayout(_ name: String) {
        guard let l = document.layouts.first(where: { $0.name == name }) else { return }
        load(l.panels)
    }

    private func load(_ saved: [SavedPanel]) {
        runtime.values.forEach { $0.capture?.stop() }
        runtime = [:]
        var new: [DeskPanel] = []
        for s in saved.prefix(Self.maximumPanels) {
            var p = DeskPanel(source: s.source, placement: s.placement.sanitized, size: PanelDrawing.metricsSize)
            switch s.source {
            case .window: p.size = CGSize(width: 1000, height: 640); p.status = .waiting("等待窗口出现")
            case .metrics: break
            case .log: p.size = PanelDrawing.logSize
            }
            runtime[p.id] = PanelRuntime()
            new.append(p)
        }
        panels = new
        selection = new.first?.id
        for p in new {
            switch p.source {
            case .window: showPlaceholder(p.id, "等待窗口「\(p.title)」")
            case .log(let path): startLog(p.id, URL(fileURLWithPath: path))
            case .metrics: break
            }
        }
        drawMetrics()
        refreshWindows()
    }
}

extension DeskPanel {
    var isWaitingWindow: Bool {
        if case .window = source, case .waiting = status { return true }
        return false
    }
}
