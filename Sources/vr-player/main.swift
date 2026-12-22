import Foundation
import PlayerKit
import StereoKit

let usage = """
用法:vr-player [--window] [文件或文件夹…]
  --window                 不占用眼镜屏幕,只开预览窗口
  --info 文件              只打印识别结果,不开窗口
  --render 输出.png 文件   把眼镜里会看到的画面存成图片,不开窗口
      --2d                 只渲染一只眼
      --time 秒            视频的时间点
      --layout 格式        \(StereoLayout.allCases.map(\.rawValue).joined(separator: " | "))
"""

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

var files: [URL] = [], windowed = false, info = false, output: URL?, mode = OutputMode.sideBySide, seconds = 0.0, layout: StereoLayout?
var args = Array(CommandLine.arguments.dropFirst())
func value(_ option: String) -> String {
    guard !args.isEmpty else { fail("\(option) 后面缺少参数\n\(usage)") }
    return args.removeFirst()
}
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-h", "--help": print(usage); exit(0)
    case "--window": windowed = true
    case "--info": info = true
    case "--render": output = URL(fileURLWithPath: value(a))
    case "--2d": mode = .single
    case "--time":
        guard let t = Double(value(a)), t >= 0 else { fail("--time 需要秒数") }
        seconds = t
    case "--layout":
        guard let l = StereoLayout(rawValue: value(a)) else { fail("不认识的格式\n\(usage)") }
        layout = l
    case _ where a.hasPrefix("--"): fail("不认识的选项 \(a)\n\(usage)")
    default: files.append(URL(fileURLWithPath: a))
    }
}

if info || output != nil {
    guard let file = files.first else { fail(usage) }
    Task { @MainActor in
        do {
            if info { print(try await Headless.describe(file)) }
            if let output { try Headless.writePNG(try await Headless.render(file, layout: layout, mode: mode, seconds: seconds), to: output) }
            exit(0)
        } catch { fail(error.localizedDescription) }
    }
    RunLoop.main.run()
} else {
    // Not inside a task: the app's run loop could then never run other tasks.
    do { try MainActor.assumeIsolated { try PlayerApp.run(files: files, windowed: windowed) } } catch { fail(error.localizedDescription) }
}
