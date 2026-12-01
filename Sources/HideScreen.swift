// Full-screen notices over the output, same look:
// • hide overlay: "Hide Screen" is on; fades over the content, the capture behind it stops once covered
// • idle overlay: nothing to show (no window presented yet); sits under the hide overlay

import AppKit

extension Controller {
    /// Dark blue-grey with a big dimmed symbol and a line of text, centered.
    func makeOverlay(symbol: String, text: String, visible: Bool, z: CGFloat) -> NSView {
        let v = NSView()
        v.autoresizingMask = [.width, .height]
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).cgColor
        v.layer?.zPosition = z // above contentLayer
        v.alphaValue = visible ? 1 : 0

        let dim = NSColor(white: 1, alpha: 0.2)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 160, weight: .light))!)
        icon.contentTintColor = dim
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 40, weight: .medium)
        label.textColor = dim

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .vertical
        stack.spacing = 32
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return v
    }

    func addOverlays(to view: NSView) {
        let idle = makeOverlay(symbol: "rectangle.dashed", text: "Waiting for a window",
                               visible: contentLayer.contents == nil, z: 1)
        let hide = makeOverlay(symbol: "eye.slash", text: "Resuming soon", visible: stopped, z: 2)
        for o in [idle, hide] { o.frame = view.bounds; view.addSubview(o) }
        idleOverlay = idle
        hideOverlay = hide
    }

    private func fade(_ o: NSView, in show: Bool, done: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            o.animator().alphaValue = show ? 1 : 0
        }, completionHandler: { Task { @MainActor in done?() } })
    }

    /// Hide overlay in or out. Toggling mid-fade reverses from where it is.
    func fadeOverlay(hide: Bool) {
        guard let o = hideOverlay else { if hide { blackout() }; return }
        fadeGen += 1
        let gen = fadeGen
        fade(o, in: hide) { [weak self] in
            guard let self, gen == self.fadeGen, hide, self.stopped else { return }
            self.blackout() // fully covered: stop capturing
            self.updateStatus()
        }
    }

    /// Idle overlay follows whether there's anything on the output. Cheap when unchanged (called per frame).
    func updateIdle() {
        guard let o = idleOverlay else { return }
        let show = contentLayer.contents == nil
        guard o.alphaValue != (show ? 1 : 0) else { return }
        fade(o, in: show)
    }

    /// Fade the hide overlay out once the content is back (first frame drawn), or right away if there's none coming.
    func revealIfReady() {
        guard awaitingReveal, !stopped else { return }
        awaitingReveal = false
        fadeOverlay(hide: false)
    }

    func blackout() {
        current?.stop(); pending?.stop()
        current = nil; pending = nil
        contentLayer.contents = nil
        updateIdle()
    }
}
