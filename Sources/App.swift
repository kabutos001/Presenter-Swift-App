// Presenter — show only selected app windows, borderless and fullscreen, on the external display.
//
// • Follows the frontmost app: if it has a rule, its front window is shown; otherwise nothing changes.
// • Hard cut between windows (the new stream replaces the old one only once its first frame is ready).
// • Browser chrome removed automatically by cropping to the page area (Accessibility "AXWebArea").
// • Optionally resizes the window on your laptop so the visible part matches the external screen's shape.
// • Matches apps by bundle ID, so closing/reopening windows "just works".
//
// Config: ~/Library/Application Support/Presenter/config.json (created on first launch).
// Requires macOS 14+. Build with build.sh.

import AppKit

// MARK: - App entry

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = Controller()
    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        controller.start()
    }

    /// Minimal app menu (left), only for the shortcuts while Presenter is frontmost. Everything else is in the status item.
    private func buildMainMenu() {
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: "Edit Config…", action: #selector(Controller.editConfig), keyEquivalent: ",")
        settings.target = controller
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Presenter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Presenter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let main = NSMenu()
        main.addItem(appItem)
        NSApp.mainMenu = main
    }
}

@main
struct PresenterMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular) // Dock icon + Cmd+Tab entry
        app.run()
    }
}
