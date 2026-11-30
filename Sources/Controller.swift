// Main loop: picks the window to show, runs its capture, crops/fits it, owns the output window.

import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

// MARK: - Controller

@MainActor
final class Controller: NSObject {
    var config = loadConfig()

    var outputWindow: NSWindow?
    let contentLayer = CALayer()

    var current: Capture?
    var pending: Capture?
    var pendingSince = Date()
    var switching = false

    var fitted = Set<CGWindowID>()
    var webCache: (window: CGWindowID, el: AXUIElement, found: Date)?

    var statusItem: NSStatusItem!
    var iconKey = ""        // what the status icon currently shows; redraw only when it changes
    var hotKey: HotKey?
    var manual: CGWindowID? // window picked via "Present Window"; overrides the rules while open
    var stopped = false     // "Stop Presenting": black screen until toggled off
    var timer: Timer?

    func start() {
        // Permissions (each prompts once).
        let axOpts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(axOpts)
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }

        buildMenu()
        // ⌃⌥⌘. — three modifiers + period: very unlikely to collide with app shortcuts.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_Period), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.toggleStopped()
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.tick() } }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.fitted.removeAll(); self?.tick() } }

        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    // MARK: Main loop

    func tick() {
        guard let ext = externalScreen(config.display) else { hideOutput(); updateStatus(); return }
        showOutput(on: ext)

        if let p = pending, Date().timeIntervalSince(pendingSince) > 3 {
            p.stop()
            pending = nil
        }

        let wins = onScreenWindows()
        if let m = manual, !wins.contains(where: { $0.id == m }) { manual = nil } // closed -> back to rules

        if !switching, let (w, rule) = target(wins),
           w.id != current?.windowID, w.id != pending?.windowID {
            switching = true
            Task { await switchTo(w, rule: rule) }
        }

        refreshCurrent(wins)
        updateStatus()
    }

    /// What should be on screen: the manually picked window, else the frontmost app's front window if it has a rule.
    func target(_ wins: [WinInfo]) -> (WinInfo, Rule)? {
        if stopped { return nil }
        if let m = manual, let w = wins.first(where: { $0.id == m }) {
            return (w, rule(for: w.pid) ?? Rule(bundleID: "", crop: "none", top: nil))
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let r = rule(for: app.processIdentifier),
              let w = wins.first(where: { $0.pid == app.processIdentifier }) else { return nil }
        return (w, r)
    }

    func rule(for pid: pid_t) -> Rule? {
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return config.rules.first { $0.bundleID == id }
    }

    func switchTo(_ w: WinInfo, rule: Rule) async {
        defer { switching = false }
        var win = w
        if config.fitWindows, !fitted.contains(win.id) {
            fit(win, crop: cropFor(win, rule: rule))
            fitted.insert(win.id)
            try? await Task.sleep(nanoseconds: 100_000_000)
            win = onScreenWindows().first { $0.id == w.id } ?? win
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let scw = content.windows.first(where: { $0.windowID == win.id })
        else { return }

        let filter = SCContentFilter(desktopIndependentWindow: scw)
        let cap = Capture(filter: filter, windowID: win.id, pid: win.pid, rule: rule,
                          crop: cropFor(win, rule: rule), windowSize: win.bounds.size, fps: config.fps)
        cap.onFrame = { [weak self] s, c in self?.handleFrame(s, from: c) }
        cap.onStop = { [weak self] c in self?.handleStop(c) }

        pending?.stop()
        pending = cap
        pendingSince = Date()
        do { try await cap.start() } catch {
            NSLog("Presenter: could not start capture: \(error.localizedDescription)")
            if pending === cap { pending = nil }
        }
    }

    func handleFrame(_ surface: IOSurface, from c: Capture) {
        if stopped, c === pending { c.stop(); pending = nil; return } // started just before Stop was clicked
        if c === pending {
            current?.stop()
            current = c
            pending = nil
            updateStatus()
        }
        guard c === current else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.contents = surface
        CATransaction.commit()
    }

    func handleStop(_ c: Capture) {
        if c === current { current = nil } // keep the last frame on screen
        if c === pending { pending = nil }
        updateStatus()
    }

    /// Keep the crop in sync with window resizes / toolbar changes; re-fit if needed.
    func refreshCurrent(_ wins: [WinInfo]) {
        guard let cap = current, let w = wins.first(where: { $0.id == cap.windowID }) else { return }
        if config.fitWindows, !fitted.contains(w.id) {
            fit(w, crop: cropFor(w, rule: cap.rule))
            fitted.insert(w.id)
            return // pick up the new size on the next tick
        }
        let c = cropFor(w, rule: cap.rule)
        if !c.equalTo(cap.cropRect) || w.bounds.size != cap.windowSize {
            cap.update(crop: c, windowSize: w.bounds.size)
        }
    }

    // MARK: Cropping & fitting

    /// The part of the window to show, in window-local points.
    func cropFor(_ w: WinInfo, rule: Rule) -> CGRect {
        let full = CGRect(origin: .zero, size: w.bounds.size)
        func topCrop(_ t: Double) -> CGRect {
            CGRect(x: 0, y: t, width: full.width, height: max(10, full.height - t))
        }
        switch rule.crop {
        case "top":
            return topCrop(rule.top ?? 0)
        case "web":
            var el: AXUIElement?
            if let c = webCache, c.window == w.id, Date().timeIntervalSince(c.found) < 2 { el = c.el }
            if el == nil || axFrame(el!) == nil {
                el = locateWebArea(pid: w.pid, bounds: w.bounds)
                webCache = el.map { (w.id, $0, Date()) }
            }
            if let el, let f = axVisibleFrame(el) {
                let local = roundedInward(f.offsetBy(dx: -w.bounds.minX, dy: -w.bounds.minY).intersection(full))
                if local.width > 50 && local.height > 50 { return local }
            }
            return rule.top.map(topCrop) ?? full
        default:
            return full
        }
    }

    /// Resize the window on the laptop so its visible (cropped) part has the external screen's shape.
    func fit(_ w: WinInfo, crop: CGRect) {
        guard let ext = externalScreen(config.display), let lap = laptopScreen(),
              let axWin = axWindow(pid: w.pid, matching: w.bounds) else { return }
        let ratio = ext.frame.width / ext.frame.height
        let vis = toTopLeft(lap.visibleFrame)
        let l = crop.minX, t = crop.minY
        let r = w.bounds.width - crop.maxX, b = w.bounds.height - crop.maxY
        let cw = min(vis.width - l - r, (vis.height - t - b) * ratio)
        guard cw > 100 else { return }
        let ch = cw / ratio
        let size = CGSize(width: (cw + l + r).rounded(), height: (ch + t + b).rounded())
        let origin = CGPoint(x: (vis.midX - size.width / 2).rounded(), y: (vis.midY - size.height / 2).rounded())
        axSetFrame(axWin, CGRect(origin: origin, size: size))
    }

    // MARK: Output window

    func showOutput(on screen: NSScreen) {
        if outputWindow == nil {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isOpaque = true
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

            let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.black.cgColor
            contentLayer.contentsGravity = .resizeAspect
            contentLayer.backgroundColor = NSColor.black.cgColor
            view.layer?.addSublayer(contentLayer)
            w.contentView = view
            outputWindow = w
        }
        guard let w = outputWindow else { return }
        if w.frame != screen.frame { w.setFrame(screen.frame, display: true) }
        if let v = w.contentView, contentLayer.frame != v.bounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentLayer.frame = v.bounds
            CATransaction.commit()
        }
        if !w.isVisible { w.orderFrontRegardless() }
    }

    func hideOutput() {
        guard outputWindow?.isVisible == true || current != nil || pending != nil else { return }
        outputWindow?.orderOut(nil)
        current?.stop(); pending?.stop()
        current = nil; pending = nil
        contentLayer.contents = nil
        fitted.removeAll()
    }
}
