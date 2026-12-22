import AppKit
import GlassesKit
import SixDoFKit
import StereoKit
import SwiftUI

/// Starts the application and does not return.
@MainActor public enum DeskApp {
    public static func run(makeHeadPosition: @escaping (HeadSession) -> HeadPositionSource?) -> Never {
        let app = NSApplication.shared
        let delegate = Delegate(makeHeadPosition)
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.mainMenu = menu()
        withExtendedLifetime(delegate) { app.run() }
        exit(0)
    }

    private static func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let m = NSMenu(title: title)
            for i in items { m.addItem(withTitle: i.0, action: i.1, keyEquivalent: i.2) }
            let item = NSMenuItem()
            item.submenu = m
            bar.addItem(item)
        }
        add("3D 桌面", [("隐藏", #selector(NSApplication.hide(_:)), "h"), ("退出 3D 桌面", #selector(NSApplication.terminate(_:)), "q")])
        add("编辑", [("撤销", Selector(("undo:")), "z"), ("剪切", #selector(NSText.cut(_:)), "x"), ("拷贝", #selector(NSText.copy(_:)), "c"),
                   ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")])
        add("窗口", [("关闭", #selector(NSWindow.performClose(_:)), "w"), ("最小化", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return bar
    }

    private final class Delegate: NSObject, NSApplicationDelegate {
        let makeHeadPosition: (HeadSession) -> HeadPositionSource?
        var model: DeskModel?
        var window: NSWindow?
        init(_ make: @escaping (HeadSession) -> HeadPositionSource?) { makeHeadPosition = make }

        func applicationDidFinishLaunching(_ n: Notification) {
            do {
                let model = try DeskModel(makeHeadPosition: makeHeadPosition)
                self.model = model
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 700),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
                w.title = "3D 桌面"
                w.isReleasedWhenClosed = false
                w.sharingType = .none
                w.contentView = NSHostingView(rootView: ControlView(model: model))
                // On the Mac's own display, never under the picture on the glasses.
                let glasses = GlassesScreen.find()
                if let v = NSScreen.screens.first(where: { $0 != glasses })?.visibleFrame {
                    w.setFrameOrigin(NSPoint(x: v.minX + 24, y: max(v.minY, v.maxY - w.frame.height - 24)))
                }
                window = w
                w.makeKeyAndOrderFront(nil)
                NSApp.activate()
                model.start()
            } catch {
                let a = NSAlert(error: error)
                a.runModal()
                NSApp.terminate(nil)
            }
        }

        func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
            window?.makeKeyAndOrderFront(nil)
            return false
        }

        func applicationWillTerminate(_ n: Notification) { model?.stop() }
    }
}
