// Permissions window: explains both permissions before macOS asks, one at a time, and shows live status.

import Combine
import SwiftUI

struct PermissionsView: View {
    let done: () -> Void
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var ax = AXIsProcessTrusted()
    @State private var askedScreen = false
    @State private var askedAX = false
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            VStack(spacing: 6) {
                Text("Presenter needs two permissions").font(.title2.bold())
                Text("macOS asks about each one separately. Click Grant, then switch on Presenter in the System Settings window that opens.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                PermissionRow(symbol: "accessibility", title: "Accessibility",
                              detail: "Finds the web page in browsers and resizes windows to fit.", granted: ax) {
                    if askedAX {
                        openSettings("Privacy_Accessibility")
                    } else {
                        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                    }
                    askedAX = true
                }
                Divider().padding(.leading, 52)
                PermissionRow(symbol: "rectangle.inset.filled.badge.record", title: "Screen Recording",
                              detail: "Shows the windows you pick on the external display.", granted: screen) {
                    if askedScreen { openSettings("Privacy_ScreenCapture") } else { _ = CGRequestScreenCaptureAccess() }
                    askedScreen = true
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            if screen && ax {
                Text("All set. If Screen Recording still doesn't work, quit and reopen Presenter.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack {
                Spacer()
                Button(screen && ax ? "Done" : "Later", action: done)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .tint(screen && ax ? .accentColor : .secondary)
            }
        }
        .padding(28)
        .frame(width: 460)
        .onReceive(poll) { _ in
            screen = CGPreflightScreenCaptureAccess()
            ax = AXIsProcessTrusted()
        }
    }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

private struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let grant: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Grant…", action: grant)
            }
        }
        .padding(12)
    }
}

extension Controller {
    func showPermissionsWindowIfNeeded() {
        guard !(CGPreflightScreenCaptureAccess() && AXIsProcessTrusted()) else { return }
        let w = hostWindow(PermissionsView { [weak self] in self?.permissionsWindow?.close() }, title: "Permissions")
        w.styleMask.remove(.resizable)
        w.center()
        permissionsWindow = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}
