// The status item (right side of the menu bar): its dynamic icon, menu and actions.

import AppKit

extension Controller {
    // MARK: Menu bar

    /// Status item menu (right side, always visible). Rebuilt each time it opens (menuNeedsUpdate),
    /// so the window list and checkmarks are current.
    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatus()
    }

    private func item(_ title: String, _ action: Selector?) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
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
        let stop = item("Stop Presenting", #selector(toggleStopped))
        stop.keyEquivalent = "." // display only: the global HotKey handles the key press
        stop.keyEquivalentModifierMask = [.control, .option, .command]
        stop.state = stopped ? .on : .off
        menu.addItem(stop)

        let windowsItem = NSMenuItem(title: "Present Window", action: nil, keyEquivalent: "")
        windowsItem.submenu = windows
        menu.addItem(windowsItem)

        // Config Apps ▸ the rules; clicking one brings that app to the front (which presents it).
        let apps = NSMenu()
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
        let appsItem = NSMenuItem(title: "Config Apps", action: nil, keyEquivalent: "")
        appsItem.submenu = apps
        menu.addItem(appsItem)
        menu.addItem(.separator())

        // Display ▸ which external screen to present on.
        let displays = NSMenu()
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
        let displayItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        displayItem.submenu = displays
        menu.addItem(displayItem)

        let fit = item("Fit Windows to Display Shape", #selector(toggleFit))
        fit.state = config.fitWindows ? .on : .off
        menu.addItem(fit)
        menu.addItem(item("Edit Config…", #selector(editConfig)))
        menu.addItem(item("Reload Config", #selector(reloadConfig)))

        menu.addItem(.separator())
        // No target: goes to NSApp via the responder chain.
        menu.addItem(withTitle: "Quit Presenter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    private func statusText() -> String {
        if externalScreen(config.display) == nil { return "No external display" }
        if stopped { return "Stopped" }
        let name = current.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName } ?? "—"
        return manual == nil ? "Showing: \(name)" : "Showing: \(name) (picked)"
    }

    /// Status item icon — the presenting state, nothing more:
    /// • app icon  → that app's window is visible on the external display
    /// • red tv.slash  → Stop Presenting is on (takes precedence)
    /// • grey tv.slash → anything else (no display, nothing to show, …)
    func updateStatus() {
        let pid = current?.pid ?? 0
        let key = "\(pid) \(stopped)"
        guard key != iconKey, let button = statusItem?.button else { return }
        iconKey = key
        let tv = NSImage(systemSymbolName: "tv.slash", accessibilityDescription: nil)
        // Stopped wins over everything: red, so it's obvious why the screen is black.
        button.image = stopped
            ? tv?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            : small(NSRunningApplication(processIdentifier: pid)?.icon, 18) ?? tv
        button.setAccessibilityLabel("Presenter — \(statusText())")
    }

    @objc private func presentWindow(_ sender: NSMenuItem) {
        manual = CGWindowID(sender.tag) // shown once Stop Presenting is turned off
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
        guard stopped else { tick(); return } // resume right away
        manual = nil
        current?.stop(); pending?.stop()
        current = nil; pending = nil
        contentLayer.contents = nil // black
        updateStatus()
    }

    @objc private func openRuleApp(_ sender: NSMenuItem) {
        manual = nil
        guard config.rules.indices.contains(sender.tag),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: config.rules[sender.tag].bundleID)
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) // launches if needed
    }

    @objc private func toggleFit() {
        config.fitWindows.toggle()
        saveConfig(config)
        fitted.removeAll()
    }

    @objc func editConfig() {
        NSWorkspace.shared.open([configURL],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func reloadConfig() {
        config = loadConfig()
        fitted.removeAll()
        current?.stop(); current = nil // re-pick with the new rules
    }
}

extension Controller: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }
}
