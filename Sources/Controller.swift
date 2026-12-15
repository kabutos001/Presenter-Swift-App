import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// Picks the window to show, runs its capture, crops/fits it, and owns the output window.
@MainActor
final class Controller: NSObject {
    var config = loadConfig()

    var outputWindow: NSWindow?
    let contentLayer = CALayer()
    var mirrorWindow: NSPanel?
    let mirrorLayer = CALayer()
    var mirrorIcon: NSImageView?

    var current: Capture?
    var pending: Capture?
    var pendingSince = Date()
    var switching = false

    var seenCrop: [CGRect] = [] // crop and window size on the previous tick

    var statusItem: NSStatusItem!
    var appsWindow: NSWindow?
    var permissionsWindow: NSWindow?
    var iconKey = ""        // what the status icon currently shows; redraw only when it changes
    var hotKey: HotKey?
    var manual: CGWindowID? // window picked via "Present Window"; overrides the rules while open
    var stopped = false     // "Hide Screen": black screen until toggled off
    var timer: Timer?

    var hideOverlay: NSView?
    var idleOverlay: NSView?
    var fadeGen = 0             // latest fade; older completions are ignored
    var awaitingReveal = false  // overlay fades out once the content's first frame is back

    func start() {
        showPermissionsWindowIfNeeded()

        buildMainMenu()
        buildMenu()
        // ⌃⌥⌘.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_Period), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.toggleStopped()
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.tick() } }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.tick() } }

        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    // MARK: Main loop

    func tick() {
        let ext = externalScreen(config.display)
        updateMirror(for: ext)
        guard let ext else { hideOutput(); updateStatus(); return }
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
              let w = frontWindow(of: app.processIdentifier, in: wins) else { return nil }
        return (w, r)
    }

    /// The app's frontmost window. The App Sandbox rules out Accessibility, so there is no asking for the main window.
    func frontWindow(of pid: pid_t, in wins: [WinInfo]) -> WinInfo? {
        wins.first { $0.pid == pid }
    }

    func rule(for pid: pid_t) -> Rule? {
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return config.rules.first { $0.bundleID == id }
    }

    func switchTo(_ w: WinInfo, rule: Rule) async {
        defer { switching = false }
        let win = w
        let crop = cropFor(win, rule: rule)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let scw = content.windows.first(where: { $0.windowID == win.id })
        else { return }

        let filter = SCContentFilter(desktopIndependentWindow: scw)
        let cap = Capture(filter: filter, windowID: win.id, pid: win.pid, rule: rule,
                          crop: crop, windowSize: win.bounds.size, fps: config.fps)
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
        if stopped, c === pending { c.stop(); pending = nil; return } // started just before Hide Screen was clicked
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
        syncMirror()
        CATransaction.commit()
        updateIdle()
        if awaitingReveal { revealIfReady() }
    }

    func handleStop(_ c: Capture) {
        if c === current { current = nil } // keep the last frame on screen
        if c === pending { pending = nil }
        updateStatus()
    }

    /// Keep the crop in sync with window resizes.
    func refreshCurrent(_ wins: [WinInfo]) {
        guard let cap = current, let w = wins.first(where: { $0.id == cap.windowID }) else { return }
        let c = cropFor(w, rule: cap.rule)
        // Follow a change only once it has held for two ticks: geometry in motion (space swipe, rubber-band
        // scrolling, toolbar sliding in, live resize) would otherwise reach the output as 0.25 s steps.
        let now = [c, CGRect(origin: .zero, size: w.bounds.size)]
        defer { seenCrop = now }
        if now == seenCrop, !c.equalTo(cap.cropRect) || w.bounds.size != cap.windowSize {
            cap.update(crop: c, windowSize: w.bounds.size)
        }
    }


    // MARK: Cropping & fitting

    /// The part of the window to show, in window-local points.
    func cropFor(_ w: WinInfo, rule: Rule) -> CGRect {
        let t = rule.crop == "top" ? min(rule.top ?? 0, Double(w.bounds.height) - 10) : 0
        return CGRect(x: 0, y: t, width: w.bounds.width, height: w.bounds.height - t)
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
            addOverlays(to: view)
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
        blackout()
    }
}
