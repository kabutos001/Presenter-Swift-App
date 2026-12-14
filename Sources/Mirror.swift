// Small floating preview on the laptop screen of what the external display shows.

import AppKit

/// Mirror content: drag to move, double-click to toggle Hide Screen.
private final class MirrorView: NSView {
    var onDoubleClick: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { _ in self } } // not the icon
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { window?.performDrag(with: event) }
    }
}

extension Controller {
    /// Show, hide and shape the mirror. Called every tick.
    func updateMirror(for screen: NSScreen?) {
        guard config.mirror != false, let screen, let lap = laptopScreen() else { mirrorWindow?.orderOut(nil); return }
        let width: CGFloat = 320
        let size = NSSize(width: width, height: (width * screen.frame.height / screen.frame.width).rounded())
        let p = mirrorWindow ?? makeMirror(at: NSPoint(x: lap.visibleFrame.minX + 16, y: lap.visibleFrame.minY + 16))
        if p.frame.size != size { p.setFrame(NSRect(origin: p.frame.origin, size: size), display: true) }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func makeMirror(at origin: NSPoint) -> NSPanel {
        // Floating level keeps it out of onScreenWindows() (layer 0 only), so it is never presented or listed.
        let p = NSPanel(contentRect: NSRect(origin: origin, size: NSSize(width: 320, height: 180)),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let v = MirrorView(frame: NSRect(origin: .zero, size: p.frame.size))
        v.onDoubleClick = { [weak self] in self?.toggleStopped() }
        v.wantsLayer = true
        v.layer?.backgroundColor = overlayColor.cgColor
        v.layer?.cornerRadius = 8
        v.layer?.masksToBounds = true
        mirrorLayer.contentsGravity = .resizeAspect
        mirrorLayer.backgroundColor = NSColor.black.cgColor
        mirrorLayer.frame = v.bounds
        mirrorLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer?.addSublayer(mirrorLayer)

        let icon = NSImageView()
        icon.contentTintColor = NSColor(white: 1, alpha: 0.4) // brighter than the overlays: read at a glance, small
        icon.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        mirrorIcon = icon
        p.contentView = v
        mirrorWindow = p
        syncMirror()
        return p
    }

    /// Same surface as the output, or the icon of the overlay that covers it (hide / idle).
    func syncMirror() {
        let hidden = stopped || awaitingReveal
        mirrorLayer.contents = hidden ? nil : contentLayer.contents
        let symbol = hidden ? "eye.slash" : mirrorLayer.contents == nil ? "rectangle.dashed" : nil
        mirrorLayer.isHidden = symbol != nil // only one of layer and icon shows, so their order doesn't matter
        guard let icon = mirrorIcon else { return }
        icon.isHidden = symbol == nil
        guard let symbol, icon.identifier?.rawValue != symbol else { return } // called per frame
        icon.identifier = NSUserInterfaceItemIdentifier(symbol)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 72, weight: .light))
    }

    @objc func toggleMirror() {
        config.mirror = config.mirror == false
        saveConfig(config)
        tick()
    }
}
