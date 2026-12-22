# my-vr

面向 macOS 的 VITURE Pro 2 开源工具箱，使用 Swift 和 Swift Package Manager 编写。项目围绕 USB-C 眼镜、SpaceWalker 和 Mac 多屏工作流，提供控制中心、3D 桌面、3D 媒体播放、头部追踪和辅助功能。

## 当前组件

| 命令 | 用途 |
| --- | --- |
| `pro2-control` | 菜单栏控制中心，显示眼镜状态，切换 2D/3D，并调用 SpaceWalker 回正 |
| `vr-desk` | 把 Mac 窗口捕获到 VITURE Pro 2 的空间面板 |
| `vr-player` | 播放普通视频、SBS、OU、MPO、iPhone 空间照片和空间视频 |
| `vr-sixdof` | 用 Mac 摄像头估算头部位移，补足 3DoF 的平移部分 |
| `vr-assist` | 头部对焦、手势、摘下暂停和姿势提醒 |
| `glasses-probe` | 读取眼镜 USB HID 状态，用于协议调试 |

## 环境要求

- macOS 14 或更新版本
- Swift 5.9 或更新版本
- VITURE Pro 2 通过 USB-C 接入 Mac
- `vr-desk` 需要屏幕录制权限
- 回正快捷键和窗口聚焦需要辅助功能权限
- `vr-sixdof` 需要摄像头权限

项目不会修改眼镜固件，也不会自动替换 VITURE 或雷鸟的官方软件。USB HID 协议代码来自公开的逆向记录，遇到不同硬件批次或固件版本时应先用 `glasses-probe` 读取状态，再进行实验。

## 构建

```sh
swift build
swift test
swift build -c release --product pro2-control
```

打包菜单栏控制中心：

```sh
scripts/make-app.sh pro2-control \
  --name "Pro2 控制中心" \
  --id my-vr.pro2-control
open "build/Pro2 控制中心.app"
```

其他组件的运行方式和权限说明见 [docs](docs/)。

## 文档

- [3D 桌面](docs/desk.md)
- [3D 照片和视频播放器](docs/player.md)
- [头部位移和 6DoF](docs/sixdof.md)
- [辅助功能](docs/assist.md)
- [VITURE 协议代码许可](docs/LICENSE-viture-v2.txt)

## 开发约定

每次修改后先运行：

```sh
swift test
swift build -c debug --product pro2-control
```

GitHub Actions 在 Intel macOS Runner 上运行除 `DeskKitTests.RenderTests` 和 `PlayerKitTests.MediaTests` 之外的测试并构建控制中心。这两组测试依赖可用的图形和媒体后端，建议在 Apple Silicon Mac 上运行完整的 `swift test`。

涉及 macOS 权限、USB HID 或显示模式的改动，应在真实眼镜上验证，并在提交说明中写清测试环境。仓库里的构建产物和本机权限状态不提交到 Git。

## 计划

- 把已验证的眼镜协议整理成独立文档和测试夹具
- 为控制中心增加设备连接日志和导出诊断信息
- 为 2D/3D 切换、回正和权限检查补齐自动化测试
- 增加 GitHub Release 的 macOS 应用包

## 免责声明

这是社区工具，使用前请备份重要资料。项目不提供官方硬件支持，也不保证每个固件版本都兼容。涉及显示模式和 USB 控制的功能会优先保持只读，未经验证的写入命令不会加入默认流程。
