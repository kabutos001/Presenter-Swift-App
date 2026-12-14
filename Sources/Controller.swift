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

    var fitted = Set<CGWindowID>()
    var seenCrop: [CGRect] = [] // crop and window size on the previous tick
    var webCache: (window: CGWindowID, el: AXUIElement, found: Date)?
    var webInsets: [pid_t: NSEdgeInsets] = [:] // last good page area per browser, as margins from the window edges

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
        ) { [weak self] _ in Task { @MainActor in self?.fitted.removeAll(); self?.tick() } }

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

    /// The app's main window. nil (popup in front, app not answering) keeps the current one.
    func frontWindow(of pid: pid_t, in wins: [WinInfo]) -> WinInfo? {
        let appWins = wins.filter { $0.pid == pid }
        guard AXIsProcessTrusted() else { return appWins.first } // no AX permission: front window
        guard let frames = axContentWindowFrames(pid: pid) else { return nil }
        return appWins.first { w in frames.contains { framesMatch(w.bounds, $0) } }
    }

    func rule(for pid: pid_t) -> Rule? {
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return config.rules.first { $0.bundleID == id }
    }

    func switchTo(_ w: WinInfo, rule: Rule) async {
        defer { switching = false }
        var win = w
        if config.fitWindows, !fitted.contains(win.id), let c = cropFor(win, rule: rule) {
            fit(win, crop: c)
            fitted.insert(win.id)
            try? await Task.sleep(nanoseconds: 100_000_000)
            win = onScreenWindows().first { $0.id == w.id } ?? win
        }
        // Page area unknown yet (e.g. browser's accessibility tree still building): retry next tick
        // rather than flash the whole window with its tabs.
        guard let crop = cropFor(win, rule: rule),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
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

    /// Keep the crop in sync with window resizes / toolbar changes; re-fit if needed.
    func refreshCurrent(_ wins: [WinInfo]) {
        guard let cap = current, let w = wins.first(where: { $0.id == cap.windowID }) else { return }
        guard let c = cropFor(w, rule: cap.rule) else { return } // keep the current crop
        // Follow a change only once it has held for two ticks: geometry in motion (space swipe, rubber-band
        // scrolling, toolbar sliding in, live resize) would otherwise reach the output as 0.25 s steps.
        let now = [c, CGRect(origin: .zero, size: w.bounds.size)]
        defer { seenCrop = now }
        if config.fitWindows, !fitted.contains(w.id) {
            fit(w, crop: c)
            fitted.insert(w.id)
            return // pick up the new size on the next tick
        }
        if now == seenCrop, !c.equalTo(cap.cropRect) || w.bounds.size != cap.windowSize {
            cap.update(crop: c, windowSize: w.bounds.size)
        }
    }


    // MARK: Cropping & fitting

    /// The part of the window to show, in window-local points. nil: "web" crop with no page area known yet.
    func cropFor(_ w: WinInfo, rule: Rule) -> CGRect? {
        let full = CGRect(origin: .zero, size: w.bounds.size)
        func topCrop(_ t: Double) -> CGRect {
            CGRect(x: 0, y: t, width: full.width, height: max(10, full.height - t))
        }
        switch rule.crop {
        case "top":
            return topCrop(rule.top ?? axChromeHeight(pid: w.pid, bounds: w.bounds))
        case "web":
            var el: AXUIElement?
            if let c = webCache, c.window == w.id, Date().timeIntervalSince(c.found) < 2 { el = c.el }
            if el == nil || axFrame(el!) == nil {
                el = locateWebArea(pid: w.pid, bounds: w.bounds)
                webCache = el.map { (w.id, $0, Date()) }
            }
            if !axHasSheet(pid: w.pid, bounds: w.bounds), let el, let f = axVisibleFrame(el) {
                // Measure from the page's own AX window: during a space swipe the window list's bounds and the
                // AX frames disagree about x, which would clip the page. Same size = it is this window.
                var origin = w.bounds.origin
                if let axWin: AXUIElement = axAttr(el, kAXWindowAttribute), let wf = axFrame(axWin),
                   abs(wf.width - full.width) < 2, abs(wf.height - full.height) < 2 { origin = wf.origin }
                let local = roundedInward(f.offsetBy(dx: -origin.x, dy: -origin.y).intersection(full))
                if local.width > 50 && local.height > 50 {
                    webInsets[w.pid] = NSEdgeInsets(top: local.minY, left: local.minX,
                                                    bottom: full.maxY - local.maxY, right: full.maxX - local.maxX)
                    return local
                }
            }
            // No page area right now (new-tab Start Page, page loading, tab switching): reuse the last good margins.
            if let i = webInsets[w.pid] {
                let r = CGRect(x: i.left, y: i.top, width: full.width - i.left - i.right,
                               height: full.height - i.top - i.bottom)
                if r.width > 50 && r.height > 50 { return r }
            }
            return rule.top.map(topCrop)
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
        fitted.removeAll()
    }
}
