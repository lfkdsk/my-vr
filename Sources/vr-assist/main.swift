import AppKit
import AssistKit

setvbuf(stdout, nil, _IOLBF, 0)

/// Reads everything and changes nothing.
func selfTest() {
    let audio = AudioSystem()
    let sign = HeadSession.sharedDefaults.object(forKey: HeadSession.lateralSignKey) as? Double
    print("SpaceWalker 运行中: \(HeadSession.spaceWalkerIsRunning)")
    print("辅助功能权限: \(WindowFocus.isTrusted)")
    print("lateralSign: \(sign.map { "\($0)" } ?? "未设置，默认 +1")")
    for d in Display.usable() { print("屏幕: \(d.name) \(d.key) \(d.bounds)") }
    let device = audio.outputDevice()
    print("输出设备: \(device ?? "无")，静音: \(device.flatMap(audio.isMuted).map { "\($0)" } ?? "不支持")")
    print("正在出声的进程: \(audio.playingProcesses().sorted())")
    print("可锁屏: \(Desktop.canLock)")

    let session = HeadSession()
    var count = 0, last = HeadAngles()
    session.onState = { print("眼镜: 已连接=\($0.connected) 佩戴=\($0.worn.map { "\($0)" } ?? "未知")") }
    session.onAngles = { a in
        count += 1; last = a
        if count % 60 == 1 { print(String(format: "左右 %+.1f 上下 %+.1f 侧倾 %+.1f", a.yaw, a.pitch, a.roll)) }
    }
    session.start()
    RunLoop.main.run(until: Date() + 4)
    session.stop()
    print(count == 0 ? "没有收到头部数据" : "4 秒内收到 \(count) 次角度，最后 \(last)")
}

if CommandLine.arguments.contains("--selftest") {
    selfTest()
} else {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
