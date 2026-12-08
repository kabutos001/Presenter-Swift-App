// Menus: the status item (right side: presenting) and the app menu (left side: config).

import AppKit

extension Controller {
    // MARK: Menu bar

    /// Status item menu (right side, always visible). Rebuilt each time it opens (menuNeedsUpdate),
    /// so the window list and checkmarks are current.
    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) // fixed: button.image is nil while the symbol view shows
        statusItem.isVisible = true // macOS persists isVisible across launches; never inherit a hidden state
        if let button = statusItem.button {
            let v = StatusSymbolView(frame: button.bounds)
            v.autoresizingMask = [.width, .height]
            button.addSubview(v)
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatus()
    }

    private func item(_ title: String, _ action: Selector?) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        if #available(macOS 27.0, *) { i.preferredImageVisibility = .visible } // macOS 27 hides menu item images by default
        return i
    }

    private func small(_ img: NSImage?, _ side: CGFloat = 16) -> NSImage? {
        guard let c = img?.copy() as? NSImage else { return nil }
        c.size = NSSize(width: side, height: side)
        return c
    }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = item(statusText(), nil)
        menu.addItem(status) // no action -> shown disabled
        menu.addItem(.separator())

        // Present Window ▸ any on-screen window, config or not.
        let windows = NSMenu()
        let follow = item("Follow Config Rules", #selector(followRules))
        follow.state = manual == nil ? .on : .off
        windows.addItem(follow)
        windows.addItem(.separator())
        let me = ProcessInfo.processInfo.processIdentifier
        for w in onScreenWindows() where w.pid != me {
            let app = NSRunningApplication(processIdentifier: w.pid)
            let name = app?.localizedName ?? "?"
            let i = item(w.name.isEmpty ? name : "\(name) — \(w.name)", #selector(presentWindow(_:)))
            i.tag = Int(w.id)
            i.image = small(app?.icon)
            i.state = w.id == manual ? .on : .off
            windows.addItem(i)
        }
        // label/icon name the action, not the state
        let stop = item(stopped ? "Show Screen" : "Hide Screen", #selector(toggleStopped))
        stop.keyEquivalent = "." // display only: the global HotKey handles the key press
        stop.keyEquivalentModifierMask = [.control, .option, .command]
        stop.image = NSImage(systemSymbolName: stopped ? "eye" : "eye.slash",
                             accessibilityDescription: nil)
        menu.addItem(stop)

        let windowsItem = NSMenuItem(title: "Present Window", action: nil, keyEquivalent: "")
        windowsItem.submenu = windows
        menu.addItem(windowsItem)

        menu.addItem(.separator())
        // No target: goes to NSApp via the responder chain.
        menu.addItem(withTitle: "Quit Presenter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    /// App menu (left side, while Presenter is frontmost): everything config-related.
    func buildMainMenu() {
        let appMenu = NSMenu()
        let apps = item("Presented Apps", #selector(showAppsWindow))
        apps.keyEquivalent = ","
        appMenu.addItem(apps)
        let displayItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        displayItem.submenu = NSMenu()
        displayItem.submenu?.delegate = self // filled in menuNeedsUpdate
        appMenu.addItem(displayItem)
        let fit = item("Fit Windows to Display Shape", #selector(toggleFit(_:)))
        fit.state = config.fitWindows ? .on : .off
        appMenu.addItem(fit)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Presenter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Presenter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File/Edit: only so ⌘W and copy/paste work in the Presented Apps window.
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let appsMenu = NSMenu(title: "Config Apps")
        appsMenu.delegate = self // filled in menuNeedsUpdate

        let main = NSMenu()
        for m in [appMenu, fileMenu, editMenu, appsMenu] {
            let i = NSMenuItem()
            i.submenu = m
            main.addItem(i)
        }
        NSApp.mainMenu = main
    }

    /// Config Apps ▸ the rules; clicking one brings that app to the front (which presents it).
    private func fillApps(_ apps: NSMenu) {
        apps.removeAllItems()
        let shownID = current.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        for (n, r) in config.rules.enumerated() {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: r.bundleID)
            let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? "\(r.bundleID) (not installed)"
            let i = item(name, url == nil ? nil : #selector(openRuleApp(_:)))
            i.tag = n
            i.image = url.map { small(NSWorkspace.shared.icon(forFile: $0.path)) } ?? nil
            i.state = r.bundleID == shownID ? .on : .off
            apps.addItem(i)
        }
        if config.rules.isEmpty { apps.addItem(item("No apps yet", nil)) }
    }

    /// Display ▸ which external screen to present on.
    private func fillDisplays(_ displays: NSMenu) {
        displays.removeAllItems()
        let screens = externalScreens()
        let chosen = externalScreen(config.display)
        for sc in screens {
            let dupe = screens.filter { $0.localizedName == sc.localizedName }.count > 1
            let size = "\(Int(sc.frame.width))×\(Int(sc.frame.height))"
            let i = item(dupe ? "\(sc.localizedName) (\(size), #\(sc.displayID))" : sc.localizedName, #selector(pickDisplay(_:)))
            i.tag = Int(sc.displayID)
            i.state = sc == chosen ? .on : .off
            displays.addItem(i)
        }
        if screens.isEmpty { displays.addItem(item("No external display", nil)) }
    }

    private func statusText() -> String {
        if externalScreen(config.display) == nil { return "No external display" }
        if stopped { return "Showing: —" }
        let name = current.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName } ?? "—"
        return manual == nil ? "Showing: \(name)" : "Showing: \(name) (picked)"
    }

    /// Status item icon — the presenting state, nothing more:
    /// • app icon  → that app's window is visible on the external display
    /// • red tv.slash.fill  → Hide Screen is on (takes precedence)
    /// • grey tv.slash.fill → anything else (no display, nothing to show, …)
    /// grey ↔ red: down-up replace into the new color (StatusSymbolView).
    func updateStatus() {
        let pid = current?.pid ?? 0
        let key = "\(pid) \(stopped)"
        guard key != iconKey, let button = statusItem?.button else { return }
        iconKey = key
        button.setAccessibilityLabel("Presenter — \(statusText())")
        let symbol = button.subviews.lazy.compactMap { $0 as? StatusSymbolView }.first
        // Stopped wins over everything: red, so it's obvious why the screen is black.
        if !stopped, let icon = small(NSRunningApplication(processIdentifier: pid)?.icon, 18) {
            button.image = icon
            symbol?.isHidden = true
            return
        }
        button.image = nil
        symbol?.isHidden = false
        symbol?.show(red: stopped)
    }

    @objc private func presentWindow(_ sender: NSMenuItem) {
        manual = CGWindowID(sender.tag) // shown once Hide Screen is turned off
        tick()
    }

    @objc private func pickDisplay(_ sender: NSMenuItem) {
        config.display = UInt32(sender.tag)
        saveConfig(config)
        fitted.removeAll() // re-fit windows to the new display's shape
        tick()             // output window moves on the next showOutput
    }

    @objc private func followRules() { manual = nil }

    @objc func toggleStopped() {
        stopped.toggle()
        if stopped {
            manual = nil
            awaitingReveal = false
            fadeOverlay(hide: true) // capture keeps running under the fade; stopped once covered
        } else {
            awaitingReveal = true
            tick() // restart the capture; handleFrame fades the overlay out on its first frame
            // Reveal now if content is still live (reversed mid-fade) or none is coming (idle screen underneath).
            if current != nil || target(onScreenWindows()) == nil { revealIfReady() }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.revealIfReady() // capture failed to start: reveal anyway
            }
        }
        updateStatus()
    }

    @objc private func openRuleApp(_ sender: NSMenuItem) {
        manual = nil
        guard config.rules.indices.contains(sender.tag),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: config.rules[sender.tag].bundleID)
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) // launches if needed
    }

    @objc private func toggleFit(_ sender: NSMenuItem) {
        config.fitWindows.toggle()
        sender.state = config.fitWindows ? .on : .off
        saveConfig(config)
        fitted.removeAll()
    }

    @objc func editConfig() {
        NSWorkspace.shared.open([configURL],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func reloadConfig() {
        config = loadConfig()
        fitted.removeAll()
        guard let cap = current, cap.windowID != manual else { return } // manual picks don't depend on rules
        guard let r = rule(for: cap.pid) else { blackout(); return }    // app removed: back to "Waiting for a window"
        if r != cap.rule, !switching, let w = onScreenWindows().first(where: { $0.id == cap.windowID }) {
            switching = true
            Task { await switchTo(w, rule: r) } // crop changed: hard cut to a fresh capture of the same window
        }
    }
}

extension Controller: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusItem.menu { fill(menu) }
        else if menu.title == "Config Apps" { fillApps(menu) }
        else { fillDisplays(menu) }
    }
}

/// Status item tv.slash. Grey ↔ red replaces the symbol with itself in the new color (off-up).
/// A slash-only redraw needs a magic replace, which same-symbol and outline tv ↔ tv.slash both fall back from; tv.fill ↔ tv.slash.fill does it.
final class StatusSymbolView: NSImageView {
    private var red: Bool?

    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks belong to the status button

    func show(red: Bool) {
        guard red != self.red else { return }
        let first = self.red == nil
        self.red = red
        let config = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize, weight: .regular)
            .applying(.init(paletteColors: [red ? .systemRed : .labelColor]))
        guard let img = NSImage(systemSymbolName: "tv.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        if first { image = img } else { setSymbolImage(img, contentTransition: .replace.offUp) }
    }
}
