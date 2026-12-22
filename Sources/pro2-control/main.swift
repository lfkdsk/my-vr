import AppKit
import ControlKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = ControlApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
