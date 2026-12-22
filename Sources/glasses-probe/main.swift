// Listens by default. `--wear` sends one read-only query per second. `--stream` turns the pose
// stream on and off again, and refuses while SpaceWalker is running.
import AppKit
import GlassesKit

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let seconds = args.dropFirst().compactMap(Double.init).first ?? 5
let spaceWalker = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.viture.spacewalker").isEmpty
print("SpaceWalker running: \(spaceWalker)")
if args.contains("--stream"), spaceWalker {
    print("Refusing --stream: it would change the stream SpaceWalker is using.")
    exit(2)
}

var poses = 0, raws = 0, messages: [UInt16: (Int, [UInt8])] = [:]
var lastPose: PoseSample?, lastRaw: RawSample?
let glasses = Glasses { event in
    switch event {
    case .connected(let name): print("connected: \(name)")
    case .disconnected: print("disconnected")
    case .pose(let p): poses += 1; lastPose = p
    case .raw(let r): raws += 1; lastRaw = r
    case .message(let f): messages[f.id] = ((messages[f.id]?.0 ?? 0) + 1, f.payload)
    }
}
print("open: \(String(format: "0x%08x", UInt32(bitPattern: glasses.start())))")
Thread.sleep(forTimeInterval: 0.5)
if args.contains("--stream") { glasses.queue.sync { _ = glasses.setStream(.pose) } }
let end = Date().addingTimeInterval(seconds)
while Date() < end {
    if args.contains("--wear") {
        let r = glasses.queue.sync { glasses.query(MessageID.wearStatus) }
        if r != kIOReturnSuccess { print("query failed: \(String(format: "0x%08x", UInt32(bitPattern: r)))") }
    }
    Thread.sleep(forTimeInterval: 1)
    glasses.queue.sync {
        print("pose \(poses) raw \(raws)", lastPose.map { "q=\($0.orientation.vector)" } ?? "",
              lastRaw.map { "gyro=\($0.gyro) accel=\($0.accel)" } ?? "")
        poses = 0; raws = 0
    }
}
glasses.queue.sync {
    if args.contains("--stream") { _ = glasses.setStream(.off) }
    for (id, (n, p)) in messages.sorted(by: { $0.key < $1.key }) {
        // Serial-number replies are identifying, so payloads are only shown for known harmless ids.
        let shown = id == MessageID.wearStatus + MessageID.replyOffset ? "\(p)" : "\(p.count) bytes"
        print(String(format: "msg 0x%04x ×%d ", id, n) + shown)
    }
}
glasses.stop()
