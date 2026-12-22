import Foundation

public enum PlayerCommand: Equatable, Sendable {
    case playPause, seek(Double), volume(Float), mute, next, previous
    case size(Float), distance(Float), depth(Float), resetScreen
    case swapEyes, toggleAnchor, recenter, layout(StereoLayout?), toggleGlasses, leaveGlasses

    /// `key` is `charactersIgnoringModifiers`, or one of the names below for special keys.
    public static func from(key: String, shift: Bool) -> PlayerCommand? {
        switch key.lowercased() {
        case " ": .playPause
        case "left": .seek(shift ? -30 : -5)
        case "right": .seek(shift ? 30 : 5)
        case "up": .volume(0.05)
        case "down": .volume(-0.05)
        case "m": .mute
        case "n", "pagedown": .next
        case "p", "pageup": .previous
        case "=", "+": .size(1.05)
        case "-", "_": .size(1 / 1.05)
        case "]", "}": .distance(0.2)
        case "[", "{": .distance(-0.2)
        case ".", ">": .depth(0.002)
        case ",", "<": .depth(-0.002)
        case "0": .resetScreen
        case "s": .swapEyes
        case "f": .toggleAnchor
        case "r": .recenter
        case "g": .toggleGlasses
        case "escape": .leaveGlasses
        case "`": .layout(nil)
        case "1": .layout(.mono)
        case "2": .layout(.sbsFull)
        case "3": .layout(.sbsHalf)
        case "4": .layout(.ouFull)
        case "5": .layout(.ouHalf)
        case "6": .layout(.pair)
        default: nil
        }
    }

    public static let help = """
    空格 播放/暂停　←→ 退/进 5 秒(⇧ 30 秒)　↑↓ 音量　M 静音
    N/P 下/上一个文件　+/- 大小　[ ] 近/远　0 复位屏幕
    , . 深度(出屏/入屏)　S 左右眼互换　` 自动识别
    1 2D　2 左右全宽　3 左右半宽　4 上下全高　5 上下半高　6 空间
    F 跟随/固定　R 回正　G 眼镜/预览　Esc 退出眼镜全屏
    """
}
