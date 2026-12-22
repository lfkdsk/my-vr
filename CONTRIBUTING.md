# 参与开发

## 本地检查

提交前请在 macOS 14 或更新版本运行：

```sh
swift test
swift build -c release --product pro2-control
```

涉及真实眼镜的改动，还请记录 VITURE Pro 2 固件版本、macOS 版本和连接方式。USB HID 相关改动应先保持读操作，确认协议后再添加写操作。

## 提交说明

提交标题用动词开头，说明改动的对象，例如：

```text
Add display mode status to control center
Fix player detection for half-width SBS video
```

不要把 `.build`、`build`、系统权限状态或个人媒体文件提交进仓库。

## Pull Request

Pull Request 请写清楚改动目的、测试命令和真实硬件验证结果。涉及权限、显示模式或固件协议的改动，请附上可复现步骤和已知限制。
