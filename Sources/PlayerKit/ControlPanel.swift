import AppKit
import StereoKit
import SwiftUI
import UniformTypeIdentifiers

/// The control window on the Mac's display.
public struct ControlPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var showKeys = false

    public init(model: PlayerModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            status
            file
            transport
            Divider()
            picture
            Divider()
            screen
            DisclosureGroup("键盘快捷键", isExpanded: $showKeys) {
                Text(PlayerCommand.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(width: 440)
        .dropDestination(for: URL.self) { urls, _ in model.open(urls); return !urls.isEmpty }
    }

    @ViewBuilder private var status: some View {
        if model.spaceWalkerRunning {
            note("SpaceWalker 正在占用眼镜。请先退出它,画面才会显示到眼镜上;现在只在预览窗口播放。", "exclamationmark.triangle.fill", .orange)
        } else {
            switch model.presentation {
            case .glasses(.sideBySide): note("眼镜:3D 模式", "eyeglasses", .green)
            case .glasses(.single):
                note(model.layout.isStereo ? "眼镜:2D 模式,只显示一只眼的画面。长按眼镜 L1 键切到 3D。" : "眼镜:2D 模式", "eyeglasses", model.layout.isStereo ? .orange : .green)
            case .preview:
                note(model.glassesFound ? "预览窗口(眼镜已连接)" : "没有找到眼镜显示器,使用预览窗口", "macwindow", .secondary)
            }
        }
        HStack {
            Toggle("在眼镜上全屏", isOn: $model.wantsGlasses).disabled(model.spaceWalkerRunning)
            Spacer()
            if model.presentation == .preview { Toggle("预览左右两眼", isOn: $model.previewSideBySide) }
        }
    }

    private func note(_ text: String, _ icon: String, _ color: Color) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).foregroundStyle(color) }
    }

    @ViewBuilder private var file: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.playlist.current?.lastPathComponent ?? "把照片、视频或文件夹拖到这里").font(.headline).lineLimit(2).truncationMode(.middle)
                if model.loading { Text("正在打开…").foregroundStyle(.secondary) }
                if let i = model.info {
                    Text("\(Int(i.size.width))×\(Int(i.size.height)) · 识别为\(i.detection.layout.title),依据:\(i.detection.reason)")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let w = i.warning { note(w, "exclamationmark.triangle", .orange).font(.caption) }
                }
            }
            Spacer()
            Button("打开…") { Self.openFiles(model) }
        }
        if let e = model.error {
            note(e, "xmark.octagon.fill", .red).textSelection(.enabled)
        }
    }

    private var transport: some View {
        VStack(spacing: 6) {
            if model.info?.isVideo == true {
                HStack {
                    Text(Self.clock(model.time)).monospacedDigit()
                    Slider(value: Binding(get: { min(model.time, max(model.duration, 0.01)) }, set: { model.seek(to: $0) }), in: 0...max(model.duration, 0.01))
                        .accessibilityLabel("播放进度")
                    Text(Self.clock(model.duration)).monospacedDigit()
                }.font(.caption)
            }
            HStack(spacing: 14) {
                button("上一个文件", "backward.end.fill") { model.perform(.previous) }
                button(model.playing ? "暂停" : "播放", model.playing ? "pause.fill" : "play.fill") { model.perform(.playPause) }
                    .disabled(model.info?.isVideo != true)
                button("下一个文件", "forward.end.fill") { model.perform(.next) }
                Spacer()
                button(model.muted ? "取消静音" : "静音", model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") { model.perform(.mute) }
                Slider(value: Binding(get: { model.volume }, set: { model.setVolume($0) }), in: 0...1).frame(width: 110).accessibilityLabel("音量")
            }
        }
    }

    private func button(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 18, height: 16) }.help(title).accessibilityLabel(title)
    }

    private var picture: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("3D 格式", selection: Binding(get: { model.layoutOverride }, set: { model.setLayout($0) })) {
                    Text("自动").tag(StereoLayout?.none)
                    ForEach(StereoLayout.allCases.filter { $0 != .pair || model.info?.hasPair == true }, id: \.self) { Text($0.title).tag(StereoLayout?.some($0)) }
                }
                Toggle("左右眼互换", isOn: $model.settings.swapEyes)
            }
            slider("深度", $model.settings.depth, ScreenSettings.depthRange, String(format: "%+.1f%%", model.settings.depth * 100))
                .help("往右画面退到屏幕里,往左更出屏。看着重影或累眼时调它。")
                .disabled(!model.layout.isStereo)
        }
    }

    private var screen: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("屏幕大小", $model.settings.width, ScreenSettings.widthRange, String(format: "%.1f 米", model.settings.width))
            slider("距离", $model.settings.distance, ScreenSettings.distanceRange, String(format: "%.1f 米", model.settings.distance))
            HStack {
                Picker("屏幕", selection: $model.settings.anchor) { ForEach(Anchor.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().accessibilityLabel("屏幕位置")
                Button("回正") { model.perform(.recenter) }.disabled(model.settings.anchor == .head)
                Button("复位") { model.perform(.resetScreen) }
            }
            if model.settings.anchor == .space {
                HStack {
                    Text(model.headConnected ? "转头方向不对时点右边" : "还没有收到眼镜的头部数据").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("反转头部方向") { model.flipHeadDirection() }.controlSize(.small)
                }
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, _ text: String) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(title)
            Text(text).monospacedDigit().frame(width: 58, alignment: .trailing)
        }
    }

    static func clock(_ s: Double) -> String {
        let t = s.isFinite ? max(Int(s), 0) : 0
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func openFiles(_ model: PlayerModel) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.message = "选择照片、视频或文件夹"
        if p.runModal() == .OK { model.open(p.urls) }
    }
}
