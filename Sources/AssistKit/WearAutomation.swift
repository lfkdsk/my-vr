import Foundation

public struct WearActions: Codable, Equatable, Sendable {
    public var pauseMedia = false
    public var mute = false
    public var lockScreen = false
    public init(pauseMedia: Bool = false, mute: Bool = false, lockScreen: Bool = false) {
        self.pauseMedia = pauseMedia; self.mute = mute; self.lockScreen = lockScreen
    }
}

/// Turns a flickering status into settled changes. The first known value is the baseline.
public struct WearDebouncer: Sendable {
    public enum Change: Sendable { case takenOff, putOn }
    public private(set) var stable: Bool?
    private var pending: (value: Bool, since: Double)?
    private let delay: Double
    public init(delay: Double = 2) { self.delay = delay }

    /// nil means unknown: it cancels a pending change and is never a change itself.
    public mutating func step(time: Double, worn: Bool?) -> Change? {
        guard let worn, worn != stable else { pending = nil; return nil }
        if pending?.value != worn { pending = (worn, time) }
        guard time - pending!.since >= delay else { return nil }
        pending = nil
        let first = stable == nil
        stable = worn
        return first ? nil : worn ? .putOn : .takenOff
    }
}

public protocol WearEnvironment {
    /// Processes now sending sound out.
    func playingProcesses() -> Set<Int32>
    /// Persistent identifier of the current output device.
    func outputDevice() -> String?
    /// nil when the device is gone or cannot be muted.
    func isMuted(_ device: String) -> Bool?
}

/// `pause` and `play` stand for the discrete commands, never for the toggle key.
public enum WearCommand: Equatable, Sendable { case pause, play, mute(String), unmute(String), lock }

/// Remembers what it caused, so that putting the glasses on undoes that and nothing else.
public struct WearAutomation: Sendable {
    public private(set) var debouncer: WearDebouncer
    /// How long a player may take to fall silent after `pause`.
    private let confirmWindow: Double
    private var rawWorn: Bool?
    private var playingAtRemoval: Set<Int32> = []
    private var awaiting: (processes: Set<Int32>, until: Double)?
    private var pausedByUs = false
    public private(set) var mutedDevice: String?

    public init(delay: Double = 2, confirmWindow: Double = 15) {
        debouncer = WearDebouncer(delay: delay)
        self.confirmWindow = confirmWindow
    }

    public mutating func step(time: Double, worn: Bool?, actions: WearActions, env: WearEnvironment) -> [WearCommand] {
        // Remember what was audible when the glasses came off: a notification sound will not last until the change settles.
        if worn == false, rawWorn != false, debouncer.stable == true { playingAtRemoval = env.playingProcesses() }
        rawWorn = worn

        if let a = awaiting {
            if !a.processes.isSubset(of: env.playingProcesses()) { pausedByUs = true; awaiting = nil }
            else if time > a.until { awaiting = nil }
        }

        switch debouncer.step(time: time, worn: worn) {
        case nil: return []
        case .takenOff:
            var out: [WearCommand] = []
            pausedByUs = false
            if actions.pauseMedia {
                let playing = playingAtRemoval.intersection(env.playingProcesses())
                if !playing.isEmpty { out.append(.pause); awaiting = (playing, time + confirmWindow) }
            }
            if actions.mute, let d = env.outputDevice(), env.isMuted(d) == false { out.append(.mute(d)); mutedDevice = d }
            if actions.lockScreen { out.append(.lock) }
            return out
        case .putOn:
            var out = release(env: env)
            if pausedByUs, env.playingProcesses().isEmpty { out.append(.play) }
            pausedByUs = false
            awaiting = nil
            return out
        }
    }

    /// Undoes the mute, also for quitting or switching the feature off.
    public mutating func release(env: WearEnvironment) -> [WearCommand] {
        defer { mutedDevice = nil }
        guard let d = mutedDevice, env.isMuted(d) == true else { return [] }
        return [.unmute(d)]
    }
}
