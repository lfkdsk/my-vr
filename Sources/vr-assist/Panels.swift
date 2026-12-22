import AppKit

/// Takes Return and Escape without making this app the active one.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private func makePanel(_ type: NSPanel.Type, _ content: NSView, level: NSWindow.Level) -> NSPanel {
    let p = type.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.level = level
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    let back = NSVisualEffectView()
    back.material = .hudWindow
    back.state = .active
    back.wantsLayer = true
    back.layer?.cornerRadius = 14
    back.layer?.masksToBounds = true
    content.translatesAutoresizingMaskIntoConstraints = false
    back.addSubview(content)
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 24),
        content.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -24),
        content.topAnchor.constraint(equalTo: back.topAnchor, constant: 18),
        content.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -18),
    ])
    p.contentView = back
    p.setContentSize(back.fittingSize)
    return p
}

/// A short message that never takes focus or clicks.
final class HUD {
    private var panel: NSPanel?
    private var serial = 0

    func show(_ text: String, on screen: NSScreen?, seconds: Double = 2.5) {
        panel?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.alignment = .center
        let p = makePanel(NSPanel.self, label, level: .statusBar)
        p.ignoresMouseEvents = true
        if let f = (screen ?? NSScreen.main)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - p.frame.height - 40))
        }
        p.orderFrontRegardless()
        panel = p
        serial += 1
        let mine = serial
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, serial == mine else { return }
            panel?.orderOut(nil); panel = nil
        }
    }
}

/// A question in the middle of a screen. The first button answers to Return, 取消 to Escape.
final class Prompt: NSObject {
    private var panel: NSPanel?
    private var actions: [() -> Void] = []

    func show(_ title: String, _ detail: String, on screen: NSScreen?, buttons: [(String, () -> Void)]) {
        close()
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 26, weight: .semibold)
        let d = NSTextField(wrappingLabelWithString: detail)
        d.font = .systemFont(ofSize: 15)
        d.alignment = .center
        d.preferredMaxLayoutWidth = 480
        actions = buttons.map(\.1)
        let row = NSStackView(views: buttons.enumerated().map { i, b in
            let v = NSButton(title: b.0, target: self, action: #selector(clicked(_:)))
            v.tag = i
            v.controlSize = .large
            v.keyEquivalent = b.0 == "取消" ? "\u{1b}" : i == 0 ? "\r" : ""
            return v
        }.reversed())
        row.spacing = 12
        let stack = NSStackView(views: [t, d] + (buttons.isEmpty ? [] : [row]))
        stack.orientation = .vertical
        stack.spacing = 14
        let p = makePanel(KeyPanel.self, stack, level: .modalPanel)
        if let f = (screen ?? NSScreen.main)?.frame {
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.midY - p.frame.height / 2))
        }
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    func close() { panel?.orderOut(nil); panel = nil; actions = [] }

    @objc private func clicked(_ b: NSButton) {
        guard actions.indices.contains(b.tag) else { return }
        actions[b.tag]()
    }
}
