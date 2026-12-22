import GlassesKit
import SixDoFKit
import SwiftUI

@MainActor
final class TrackerModel: ObservableObject {
    let head = HeadSession()
    let camera: CameraHeadPosition

    @Published private(set) var status = CameraHeadPosition.Status.stopped
    @Published private(set) var diagnostics = CameraHeadPosition.Diagnostics()
    @Published private(set) var calibration: CameraCalibration
    @Published var distanceCM = 60.0
    @Published private(set) var message: String?
    private var timer: Timer?
    private var headStarted = false

    init() {
        let head = head
        let camera = CameraHeadPosition(head: head)
        self.camera = camera
        calibration = camera.calibration
    }

    var isRunning: Bool {
        switch status {
        case .waitingForPermission, .searching, .tracking: true
        default: false
        }
    }

    func toggleCamera() {
        message = nil
        if isRunning {
            camera.stop()
        } else {
            if !headStarted { head.start(); headStarted = true }
            camera.start()
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        }
        refresh()
    }

    func recenter() {
        head.recenter()
        camera.recenter()
        message = "已回正"
    }

    func calibrate() {
        message = camera.calibrate(distance: distanceCM / 100)
            ? "距离已校准" : "没有校准:请坐稳、面向摄像头,确认距离填对后再试"
        calibration = camera.calibration
    }

    func set(_ key: WritableKeyPath<CameraCalibration, Double>, _ value: Double) {
        var c = calibration
        c[keyPath: key] = value
        camera.calibration = c
        calibration = c
    }

    func resetCalibration() {
        camera.calibration = CameraCalibration()
        calibration = camera.calibration
        message = "已恢复默认校准"
    }

    func shutDown() {
        timer?.invalidate()
        camera.stop()
        if headStarted { head.stop() }
    }

    private func refresh() {
        status = camera.status
        diagnostics = camera.diagnostics
    }
}

extension CameraHeadPosition.Status {
    var text: String {
        switch self {
        case .stopped: "摄像头未开启"
        case .needsAppBundle: "请用 scripts/make-app.sh 打包成 App 再运行,否则系统不允许使用摄像头"
        case .waitingForPermission: "正在等待摄像头授权"
        case .permissionDenied: "没有摄像头权限,请到 系统设置 > 隐私与安全性 > 摄像头 里打开"
        case .noCamera: "没有找到 Mac 摄像头"
        case .failed(let why): "摄像头出错:\(why)"
        case .searching: "正在找脸,请面向摄像头"
        case .tracking: "正在追踪"
        }
    }
}
