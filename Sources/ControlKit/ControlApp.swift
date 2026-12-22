import AppKit
import SwiftUI

@MainActor
public final class ControlApp: NSObject, NSApplicationDelegate {
    private let model = ControlModel()
    private var item: NSStatusItem!
    private let popover = NSPopover()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "visionpro", accessibilityDescription: "VITURE Pro 2")
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "VITURE Pro 2 控制中心"
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))

        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 340, height: 430)
        popover.contentViewController = NSHostingController(rootView: ControlView(model: model))
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(sender) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}

private struct ControlView: View {
    @ObservedObject var model: ControlModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "visionpro")
                    .font(.title2)
                    .foregroundStyle(model.connected ? .blue : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("VITURE Pro 2").font(.headline)
                    HStack(spacing: 5) {
                        Circle().fill(model.connected ? .green : .secondary).frame(width: 7, height: 7)
                        Text(model.connected ? "已连接" : "未检测到设备")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { model.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("刷新设备状态")
            }
            .padding(.bottom, 2)
            Divider()
            if !model.accessibilityAllowed {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("复位需要辅助功能权限").font(.subheadline.weight(.medium))
                        Text("在系统设置中允许“Pro2 控制中心”控制键盘事件，然后重新点击复位。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("打开辅助功能设置") { model.requestAccessibilityPermission() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                Divider()
            }
            Group {
                row("cpu", "固件", model.firmware)
                row("number", "序列号", model.serial)
                row("sun.max", "亮度", model.brightness.map(String.init) ?? "—")
                row("speaker.wave.2", "音量", model.volume.map(String.init) ?? "—")
                row("gyroscope", "姿态数据", model.lastPose == nil ? "等待中" : "正常")
            }
            Divider()
            HStack {
                Label("显示模式", systemImage: "rectangle.3.group")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button { model.setDisplayMode(.twoD) } label: {
                    Label("2D", systemImage: "rectangle")
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.connected)
                Button { model.setDisplayMode(.threeD) } label: {
                    Label("3D", systemImage: "square.3.layers.3d")
                }
                    .buttonStyle(.bordered)
                    .disabled(!model.connected)
            }
            HStack {
                Button { model.recenterSpaceWalker() } label: {
                    Label("复位 SpaceWalker", systemImage: "scope")
                }
                    .disabled(!model.connected)
                Spacer()
                Text("⌃⌥⌘R").foregroundStyle(.secondary).font(.caption)
            }
            if let error = model.error { Text(error).foregroundStyle(.red).font(.caption) }
            Text("第一版只发送查询和显示模式命令，不修改固件。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 340)
    }

    private func row(_ icon: String, _ label: String, _ value: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospaced()
        }
    }
}
