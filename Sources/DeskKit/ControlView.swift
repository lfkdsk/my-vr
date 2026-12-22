import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The window on the Mac's own display.
public struct ControlView: View {
    @ObservedObject var model: DeskModel
    @State private var layoutName = ""

    public init(model: DeskModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            status.padding(.horizontal, 16).padding(.vertical, 12)
            banners
            Divider()
            HStack(spacing: 0) {
                panelList.frame(width: 300)
                Divider()
                ScrollView { details.padding(18).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .frame(minWidth: 780, minHeight: 560)
    }

    // MARK: Status

    private var status: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(outputText).font(.headline)
                Text(headText).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.stats.fps > 0 {
                Text(String(format: "%.0f 帧/秒 · CPU %.1f ms · GPU %.1f ms", model.stats.fps, model.stats.cpu, model.stats.gpu))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if case .preview = model.plan { Toggle("左右眼并排", isOn: $model.previewStereo) }
            switch model.plan {
            case .glasses, .paused: Button(model.paused ? "恢复显示" : "暂停显示") { model.paused.toggle() }.help("⌃⌥⌘D，只影响眼镜画面")
            default: EmptyView()
            }
            Button("回正") { model.recenter() }.help("⌃⌥⌘R")
        }
    }

    private var outputText: String {
        switch model.plan {
        case .glasses(true): return "眼镜：3D"
        case .glasses(false): return "眼镜：2D（长按 L1 切换到 3D）"
        case .preview: return "预览窗口"
        case .paused: return "已暂停"
        case nil: return "没有输出"
        }
    }

    private var headText: String {
        var parts = [model.head?.connected == true ? (model.tracking ? "头部追踪正常" : "眼镜已连接，等待追踪数据") : "未连接眼镜"]
        if model.head?.worn == false { parts.append("未佩戴") }
        if model.usesHeadPosition, model.hasPositionSource { parts.append(model.positionTracking ? "位置追踪正常" : "位置追踪未就绪") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var banners: some View {
        VStack(spacing: 6) {
            if model.spaceWalkerRunning {
                Banner(text: "SpaceWalker 正在运行，它也会占满眼镜画面。请先退出它，退出后这里会自动显示到眼镜上。")
            }
            if !model.screenAllowed {
                Banner(text: "捕获窗口需要「屏幕与系统录音录制」权限。授权后请重新打开本程序。", action: ("请求权限", model.requestScreenPermission))
            }
            if !model.accessibilityAllowed {
                Banner(text: "「聚焦此面板」需要「辅助功能」权限，不用可以忽略。", action: ("请求权限", model.requestAccessibilityPermission))
            }
            if let n = model.notice { Banner(text: n, action: ("知道了", { model.notice = nil })) }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, model.spaceWalkerRunning || !model.screenAllowed || !model.accessibilityAllowed || model.notice != nil ? 12 : 0)
    }

    // MARK: List

    private var panelList: some View {
        VStack(spacing: 0) {
            List(selection: $model.selection) {
                ForEach(Array(model.panels.enumerated()), id: \.element.id) { i, p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(i + 1). \(p.title)").lineLimit(1)
                            Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if model.gazed == p.id { Image(systemName: "eye").foregroundStyle(Color.accentColor).accessibilityLabel("正在注视") }
                    }
                    .padding(.vertical, 2)
                    .contextMenu { Button("移除") { model.remove(p.id) } }
                }
            }
            .overlay { if model.panels.isEmpty { Text("还没有面板，从下方添加").foregroundStyle(.secondary) } }
            Divider()
            HStack {
                Menu("添加窗口") {
                    if model.windows.isEmpty { Text(model.screenAllowed ? "没有找到窗口" : "需要屏幕录制权限") }
                    ForEach(model.windows.filter(\.isOnScreen)) { w in Button(String(w.label.prefix(70))) { model.addWindow(w) } }
                    let hidden = model.windows.filter { !$0.isOnScreen }
                    if !hidden.isEmpty {
                        Menu("在别的桌面或已最小化（暂时没有画面）") {
                            ForEach(hidden) { w in Button(String(w.label.prefix(70))) { model.addWindow(w) } }
                        }
                    }
                    Divider()
                    Button("刷新列表") { model.refreshWindows() }.disabled(!model.screenAllowed)
                }
                Menu("其他") {
                    Button("系统状态") { model.addMetrics() }
                    Button("日志文件…") { chooseLog() }
                }.frame(width: 76)
                Button("移除") { if let s = model.selection { model.remove(s) } }.disabled(model.selection == nil)
            }
            .padding(10)
        }
    }

    private func chooseLog() {
        let p = NSOpenPanel()
        p.message = "选择要跟踪的文本文件"
        p.allowedContentTypes = [.text, .log, .data]
        p.showsHiddenFiles = true
        if p.runModal() == .OK, let url = p.url { model.addLog(url) }
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let i = model.panels.firstIndex(where: { $0.id == model.selection }) { adjust(i) }
            section("排列") {
                HStack { ForEach(ArrangeStyle.allCases, id: \.self) { s in Button(s.rawValue) { model.arrange(s) } } }
                    .disabled(model.panels.isEmpty)
            }
            section("布局") {
                ForEach(model.document.layouts) { l in
                    HStack {
                        Text(l.name)
                        Text("\(l.panels.count) 个面板").foregroundStyle(.secondary)
                        Spacer()
                        Button("使用") { model.applyLayout(l.name) }
                        Button("删除") { model.deleteLayout(l.name) }
                    }
                }
                HStack {
                    TextField("布局名称", text: $layoutName).frame(maxWidth: 220)
                    Button("保存当前布局") { model.saveLayout(layoutName); layoutName = "" }
                        .disabled(layoutName.trimmingCharacters(in: .whitespaces).isEmpty || model.panels.isEmpty)
                }
            }
            section("环境") {
                HStack(spacing: 16) {
                    Toggle("深色渐变", isOn: $model.document.environment.gradient)
                    Toggle("星空", isOn: $model.document.environment.stars)
                    Toggle("地面网格", isOn: $model.document.environment.grid)
                }
                Text("黑色在眼镜上是透明的，全部关闭时只看到面板。").font(.caption).foregroundStyle(.secondary)
            }
            section("头部追踪") {
                SliderRow(name: "额外预测", value: Binding(get: { Float(model.document.extraPredictionMilliseconds) }, set: { model.document.extraPredictionMilliseconds = Double($0) }),
                          range: 0...30, text: { String(format: "%.0f 毫秒", $0) })
                Text("转头时画面拖在后面就调大，抢跑或抖动就调小。").font(.caption).foregroundStyle(.secondary)
                Button("左右反了，换过来") { model.flipLeftRight() }
                if model.hasPositionSource {
                    Toggle("摄像头 6DoF", isOn: $model.usesHeadPosition).toggleStyle(.switch).padding(.top, 6)
                    Text("用 Mac 摄像头感知前后、左右移动。画面只在本机分析，不保存也不上传。打开后看着正前方点「回正」。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    switch model.positionProblem {
                    case .permissionDenied: Banner(text: "没有摄像头权限。", action: ("打开系统设置", model.openCameraSettings))
                    case .other(let why): Banner(text: why)
                    case nil: EmptyView()
                    }
                }
            }
            Text("快捷键：⌃⌥⌘F 聚焦正在看的面板，⌃⌥⌘1–6 聚焦第几个面板，⌃⌥⌘R 回正，⌃⌥⌘D 暂停或恢复眼镜画面。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func adjust(_ i: Int) -> some View {
        let id = model.panels[i].id
        func value(_ path: WritableKeyPath<PanelPlacement, Float>) -> Binding<Float> {
            // Looked up by id: the row may be gone by the time a slider reports.
            Binding(get: { model.panels.first { $0.id == id }?.placement[keyPath: path] ?? 0 },
                    set: { v in if let j = model.panels.firstIndex(where: { $0.id == id }) { model.panels[j].placement[keyPath: path] = v } })
        }
        return section(model.panels[i].title) {
            SliderRow(name: "角度", value: value(\.azimuth), range: -120...120, text: { abs($0) < 0.5 ? "正前方" : String(format: "%@ %.0f°", $0 < 0 ? "左" : "右", abs($0)) })
            SliderRow(name: "高度", value: value(\.height), range: -1.5...1.5, text: { String(format: "%+.2f 米", $0) })
            SliderRow(name: "距离", value: value(\.distance), range: 0.6...5, text: { String(format: "%.1f 米", $0) })
            SliderRow(name: "大小", value: value(\.scale), range: 0.3...3, text: { String(format: "%.0f%%", $0 * 100) })
            SliderRow(name: "弯曲", value: value(\.curvature), range: 0...1, text: { String(format: "%.0f%%", $0 * 100) })
            HStack {
                Button("标准大小") { value(\.scale).wrappedValue = 1 }.help("窗口的 1 点对应眼镜的 1 像素；Retina 窗口会缩小采样，文字最稳")
                Button("逐像素 1:1") { value(\.scale).wrappedValue = model.oneToOneScale(id) }.help("捕获的 1 像素对应眼镜的 1 像素；Retina 窗口会很大")
                if model.panels.first(where: { $0.id == id })?.isWaitingWindow == true { Button("重新连接") { model.reconnect(id) } }
                if let p = model.panels.first(where: { $0.id == id }), case .window = p.source {
                    Button("聚焦此窗口") { model.focus(id) }.help("⌃⌥⌘F 聚焦正在看的面板")
                }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.headline).lineLimit(1)
            content()
        }
    }
}

private struct SliderRow: View {
    var name: String
    @Binding var value: Float
    var range: ClosedRange<Float>
    var text: (Float) -> String
    var body: some View {
        HStack {
            Text(name).frame(width: 60, alignment: .leading)
            Slider(value: $value, in: range).accessibilityLabel(name)
            Text(text(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
        }
    }
}

private struct Banner: View {
    var text: String
    var action: (String, () -> Void)?
    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let action { Button(action.0, action: action.1) }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}
