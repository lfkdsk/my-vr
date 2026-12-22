import AVFoundation
import SixDoFKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: TrackerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                CameraPreview(session: model.camera.session)
                    .overlay {
                        if !model.isRunning {
                            Image(systemName: "video.slash").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                ParallaxBox { model.camera.position }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .frame(height: 220)

            HStack {
                Button(model.isRunning ? "关闭摄像头" : "开启摄像头") { model.toggleCamera() }
                    .buttonStyle(.borderedProminent)
                Button("回正") { model.recenter() }
                    .keyboardShortcut("r", modifiers: [])
                    .disabled(!model.isRunning)
                    .help("看着 Mac 坐正后按,当前位置变成零点")
                Text(model.status.text)
                    .foregroundStyle(model.status == .tracking ? .green : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }

            readings
            Divider()
            calibration
            Text(model.message ?? "画面只在这台 Mac 上分析,用完即丢,不保存也不上传。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 720)
    }

    private var readings: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let p = model.camera.position * 100, d = model.diagnostics
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow {
                    reading("左右(右为正)", String(format: "%+.1f cm", p.x))
                    reading("上下(上为正)", String(format: "%+.1f cm", p.y))
                    reading("前后(靠近为负)", String(format: "%+.1f cm", p.z))
                    reading("离摄像头", d.distance.map { String(format: "%.0f cm", $0 * 100) } ?? "--")
                }
                GridRow {
                    reading("置信度", String(format: "%.0f%%", d.confidence * 100))
                    reading("帧率", String(format: "%.0f fps", d.framesPerSecond))
                    reading("画面延迟", String(format: "%.0f ms", d.latency * 1000))
                    reading("转头补偿", !model.isRunning ? "--" : d.usesGlassesOrientation ? "眼镜传感器" : "仅靠画面,较差")
                }
            }
        }
    }

    private func reading(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .frame(width: 150, alignment: .leading)
    }

    private var calibration: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("鼻梁到摄像头")
                TextField("", value: $model.distanceCM, format: .number.precision(.fractionLength(0 ... 1)))
                    .frame(width: 60)
                Text("厘米")
                Button("校准距离") { model.calibrate() }.disabled(model.status != .tracking)
                Spacer()
                Text(String(format: "视角 %.0f°", model.calibration.horizontalFOV)).foregroundStyle(.secondary)
                Button("恢复默认") { model.resetCalibration() }
            }
            slider("摄像头仰角", \.tilt, 0 ... 35, "屏幕向后仰多少度。前倾时画面会上下漂就调它") { String(format: "%.0f°", $0) }
            slider("脸部大小", \.faceScale, 0.85 ... 1.15, "左右移动的幅度偏小就调大") { String(format: "%.0f%%", $0 * 100) }
        }
    }

    private func slider(_ name: String, _ key: WritableKeyPath<CameraCalibration, Double>, _ range: ClosedRange<Double>,
                        _ hint: String, _ format: (Double) -> String) -> some View {
        HStack {
            Text(name).frame(width: 76, alignment: .leading)
            Slider(value: Binding(get: { model.calibration[keyPath: key] }, set: { model.set(key, $0) }), in: range)
                .frame(width: 180)
            Text(format(model.calibration[keyPath: key])).monospacedDigit().frame(width: 44, alignment: .trailing)
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Mirrored like a selfie view. Display only: tracking uses the unmirrored picture.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        let v = NSView()
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// A room seen through the panel as if it were a window, drawn for an eye that moves with the head.
struct ParallaxBox: View {
    let position: () -> SIMD3<Float>

    var body: some View {
        TimelineView(.animation) { _ in
            let p = position()
            Canvas { context, size in Self.draw(context, size, head: p) }
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.1))
    }

    /// Metres: the window is 0.3 wide, the eye rests 0.6 in front of it.
    static func draw(_ context: GraphicsContext, _ size: CGSize, head: SIMD3<Float>) {
        let eye = SIMD3<Float>(0, 0, 0.6) + head
        let scale = size.width / 0.3
        let half = SIMD2<Float>(0.15, Float(size.height / scale) / 2)
        func at(_ x: Float, _ y: Float, _ z: Float) -> CGPoint {
            let k = eye.z / (eye.z - z)
            return CGPoint(x: size.width / 2 + CGFloat(eye.x + (x - eye.x) * k) * scale,
                           y: size.height / 2 - CGFloat(eye.y + (y - eye.y) * k) * scale)
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ c: Color) {
            context.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(c), lineWidth: 1)
        }
        let deep: Float = -0.4
        for i in 0 ... 4 {
            let z = deep * Float(i) / 4
            let r = [at(-half.x, -half.y, z), at(half.x, -half.y, z), at(half.x, half.y, z), at(-half.x, half.y, z)]
            context.stroke(Path { $0.addLines(r); $0.closeSubpath() }, with: .color(.cyan.opacity(0.6 - Double(i) * 0.1)), lineWidth: 1)
        }
        for i in 0 ... 6 {
            let x = -half.x + 2 * half.x * Float(i) / 6
            for y in [-half.y, half.y] { line(at(x, y, 0), at(x, y, deep), .cyan.opacity(0.25)) }
        }
        for i in 1 ... 3 {
            let y = -half.y + 2 * half.y * Float(i) / 4
            for x in [-half.x, half.x] { line(at(x, y, 0), at(x, y, deep), .cyan.opacity(0.25)) }
        }
        // Far to near. The last one stands in front of the window.
        let targets: [(Float, Float, Float, Color)] = [(-0.06, 0.03, -0.35, .purple), (0.07, -0.02, -0.18, .orange), (0, 0, 0.08, .green)]
        for (x, y, z, color) in targets {
            let c = at(x, y, z), r = CGFloat(0.018 * eye.z / (eye.z - z)) * scale
            for (k, fill) in [(1.0, color), (0.65, .white), (0.3, color)] as [(CGFloat, Color)] {
                context.fill(Path(ellipseIn: CGRect(x: c.x - r * k, y: c.y - r * k, width: 2 * r * k, height: 2 * r * k)), with: .color(fill))
            }
        }
    }
}
