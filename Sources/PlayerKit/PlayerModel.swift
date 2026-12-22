import AppKit
import AVFoundation
import GlassesKit
import simd
import StereoKit

/// State of the player, without any window.
@MainActor public final class PlayerModel: ObservableObject {
    @Published public private(set) var info: MediaInfo?
    @Published public private(set) var error: String?
    @Published public private(set) var loading = false
    @Published public private(set) var playing = false
    @Published public private(set) var time: Double = 0
    @Published public private(set) var volume: Float
    @Published public private(set) var muted = false
    /// nil follows the detection.
    @Published public private(set) var layoutOverride: StereoLayout?
    @Published public var settings: ScreenSettings { didSet { dirty = true; if settings != oldValue { settingsChanged(oldValue) } } }
    @Published public private(set) var presentation = Presentation.preview
    @Published public private(set) var spaceWalkerRunning: Bool
    @Published public private(set) var glassesFound = false
    @Published public var wantsGlasses = true { didSet { presentationChanged?() } }
    @Published public var previewSideBySide = true { didSet { dirty = true } }
    @Published public private(set) var headConnected = false

    /// Set by the display controller.
    var presentationChanged: (() -> Void)?

    public let renderer: StereoRenderer
    public private(set) var playlist = Playlist()
    private let defaults: UserDefaults
    private var folderNotListed = false
    private var item: MediaItem?
    private var frame: StereoFrame?
    private var dirty = true
    private var generation = 0
    private var head: HeadSession?
    private var seekTarget: Double?
    private var seeking = false
    private var awake: NSObjectProtocol?

    public init(renderer: StereoRenderer, defaults: UserDefaults = .standard, spaceWalkerRunning: Bool = HeadSession.spaceWalkerIsRunning) {
        self.renderer = renderer
        self.defaults = defaults
        self.spaceWalkerRunning = spaceWalkerRunning
        volume = defaults.object(forKey: "volume") as? Float ?? 1
        var s = ScreenSettings()
        if let w = defaults.object(forKey: "width") as? Float { s.width = w.clamped(to: ScreenSettings.widthRange) }
        if let d = defaults.object(forKey: "distance") as? Float { s.distance = d.clamped(to: ScreenSettings.distanceRange) }
        settings = s
    }

    public var layout: StereoLayout {
        let l = layoutOverride ?? info?.detection.layout ?? .mono
        return l == .pair && info?.hasPair != true ? .mono : l
    }

    public var duration: Double { info.map { $0.duration.isFinite ? $0.duration : 0 } ?? 0 }
    public var outputMode: OutputMode {
        if case .glasses(let m) = presentation { return m }
        return previewSideBySide ? .sideBySide : .single
    }

    // MARK: Files

    /// One file, one folder, or several files.
    public func open(_ urls: [URL]) {
        guard let first = urls.first else { return }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isFolder)
        folderNotListed = false
        if isFolder.boolValue {
            playlist = Playlist(folderContents: contents(of: first), current: nil)
            if playlist.current == nil {
                close()
                error = "“\(first.lastPathComponent)”里没有照片或视频"
                return
            }
        } else {
            playlist = Playlist(files: urls)
            // Listed only when asked for the next file: it may make macOS ask for access to the folder.
            folderNotListed = urls.count == 1
        }
        load()
    }

    private func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private func close() {
        generation += 1
        item?.close()
        item = nil; info = nil; frame = nil; error = nil
        loading = false; time = 0; layoutOverride = nil; seekTarget = nil; seeking = false
        dirty = true
        setPlaying(false)
    }

    private func load() {
        guard let url = playlist.current else { return }
        close()
        loading = true
        let mine = generation
        Task {
            let result: Result<MediaItem, Error>
            do { result = .success(try await MediaLoader.open(url, renderer: renderer)) } catch { result = .failure(error) }
            guard mine == generation else { (try? result.get())?.close(); return }
            loading = false
            switch result {
            case .failure(let e): error = e.localizedDescription
            case .success(let new):
                item = new
                info = new.info
                settings.swapEyes = new.info.detection.swapped
                settings.depth = new.info.depth
                applyVolume()
                if new.player != nil { play() }
            }
        }
    }

    private func step(_ n: Int) {
        if folderNotListed, let current = playlist.current {
            folderNotListed = false
            playlist = Playlist(folderContents: contents(of: current.deletingLastPathComponent()), current: current)
        }
        if playlist.advance(n) != nil { load() }
    }

    // MARK: Playback

    private func play() {
        guard let player = item?.player else { return }
        if duration > 0, seekTarget == nil, player.currentTime().seconds >= duration - 0.05 { seek(to: 0) }
        player.play()
        setPlaying(true)
    }

    private func setPlaying(_ on: Bool) {
        playing = on
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "正在播放视频")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    public func seek(to t: Double) {
        guard item?.player != nil else { return }
        let target = min(max(t, 0), max(duration, 0))
        seekTarget = target
        time = target
        runSeek()
    }

    /// One seek at a time, always ending at the newest target.
    private func runSeek() {
        guard !seeking, let target = seekTarget, let player = item?.player else { return }
        seeking = true
        let mine = generation
        player.seek(to: CMTime(seconds: target, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                self.seeking = false
                if self.seekTarget == target { self.seekTarget = nil } else { self.runSeek() }
            }
        }
    }

    public func setVolume(_ v: Float) {
        volume = v.clamped(to: 0...1)
        muted = false
        defaults.set(volume, forKey: "volume")
        applyVolume()
    }

    private func applyVolume() {
        item?.player?.volume = volume
        item?.player?.isMuted = muted
    }

    /// Call a few times a second.
    public func refresh() {
        guard let player = item?.player else { return }
        if seekTarget == nil {
            let t = player.currentTime().seconds
            if t.isFinite, abs(t - time) > 0.01 { time = t }
        }
        let now = player.timeControlStatus != .paused
        if now != playing { setPlaying(now) }
        if player.currentItem?.status == .failed, let info {
            let detail = player.currentItem?.error?.localizedDescription ?? "未知错误"
            close()
            error = VideoItem.unplayableMessage(info.url, detail: detail)
        }
    }

    // MARK: Commands

    public func setLayout(_ l: StereoLayout?) {
        if l == .pair, info?.hasPair != true { return }
        layoutOverride = l
        dirty = true
    }

    public func perform(_ command: PlayerCommand) {
        switch command {
        case .playPause: if playing { item?.player?.pause(); setPlaying(false) } else { play() }
        case .seek(let d): seek(to: (seekTarget ?? item?.player?.currentTime().seconds ?? 0) + d)
        case .volume(let d): setVolume(volume + d)
        case .mute: muted.toggle(); applyVolume()
        case .next: step(1)
        case .previous: step(-1)
        case .size(let f): settings.width = (settings.width * f).clamped(to: ScreenSettings.widthRange)
        case .distance(let d): settings.distance = (settings.distance + d).clamped(to: ScreenSettings.distanceRange)
        case .depth(let d): settings.depth = (settings.depth + d).clamped(to: ScreenSettings.depthRange)
        case .resetScreen:
            var s = ScreenSettings()
            s.anchor = settings.anchor; s.swapEyes = settings.swapEyes; s.depth = info?.depth ?? 0
            settings = s
            head?.recenter()
        case .swapEyes: settings.swapEyes.toggle()
        case .toggleAnchor: settings.anchor = settings.anchor == .head ? .space : .head
        case .recenter: head?.recenter(); dirty = true
        case .layout(let l): setLayout(l)
        case .toggleGlasses: wantsGlasses.toggle()
        case .leaveGlasses: wantsGlasses = false
        }
    }

    private func settingsChanged(_ old: ScreenSettings) {
        if settings.width != old.width { defaults.set(settings.width, forKey: "width") }
        if settings.distance != old.distance { defaults.set(settings.distance, forKey: "distance") }
        guard settings.anchor != old.anchor, settings.anchor == .space else { return }
        if head == nil {
            let h = HeadSession()
            h.onState = { [weak self] s in MainActor.assumeIsolated { self?.headConnected = s.connected } }
            h.start()
            head = h
        }
        head?.recenter()
    }

    public func flipHeadDirection() {
        let sign = HeadSession.sharedDefaults.object(forKey: HeadSession.lateralSignKey) as? Double ?? 1
        if let head { head.setLateralSign(sign < 0 ? 1 : -1) }
    }

    public func shutdown() {
        close()
        head?.stop()
        head = nil
    }

    // MARK: Display

    func update(glasses: Bool, spaceWalker: Bool, presentation p: Presentation) {
        glassesFound = glasses
        spaceWalkerRunning = spaceWalker
        presentation = p
        dirty = true
    }

    func markDirty() { dirty = true }

    /// Draws when something changed. `hostTime` is when the picture will be seen.
    func draw(to layer: CAMetalLayer, hostTime: CFTimeInterval) {
        if let f = item?.newFrame(hostTime: hostTime) { frame = f; dirty = true }
        let tracking = settings.anchor == .space && head?.isTracking == true
        guard dirty || tracking, layer.drawableSize.width >= 2, let drawable = layer.nextDrawable(),
              let cb = renderer.queue.makeCommandBuffer() else { return }
        dirty = false
        // Without tracking the picture stays in front rather than wherever the head was last.
        let q = tracking ? head!.orientation : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        renderer.encode(frame, layout: layout, settings: settings, head: q, mode: outputMode, target: drawable.texture, commandBuffer: cb)
        cb.present(drawable)
        cb.commit()
    }

    /// The current picture off screen.
    public func snapshot(mode: OutputMode, hostTime: CFTimeInterval = CACurrentMediaTime()) throws -> CGImage? {
        if let f = item?.newFrame(hostTime: hostTime) { frame = f }
        guard let frame else { return nil }
        return try renderer.image(frame, layout: layout, settings: settings, mode: mode)
    }
}

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}
