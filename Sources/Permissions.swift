import Combine
import SwiftUI

struct PermissionsView: View {
    let done: () -> Void
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var askedScreen = false
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            VStack(spacing: 6) {
                Text("Presenter needs one permission").font(.title2.bold())
                Text("Click Grant, then switch on Presenter in the System Settings window that opens.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                PermissionRow(symbol: "rectangle.inset.filled.badge.record", title: "Screen Recording",
                              detail: "Shows the windows you pick on the external display.", granted: screen) {
                    if askedScreen { openSettings("Privacy_ScreenCapture") } else { _ = CGRequestScreenCaptureAccess() }
                    askedScreen = true
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            if screen {
                Text("All set. If Screen Recording still doesn't work, quit and reopen Presenter.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack {
                Spacer()
                Button(screen ? "Done" : "Later", action: done)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .tint(screen ? .accentColor : .secondary)
            }
        }
        .padding(28)
        .frame(width: 460)
        .onReceive(poll) { _ in
            screen = CGPreflightScreenCaptureAccess()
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
        guard !CGPreflightScreenCaptureAccess() else { return }
        let w = hostWindow(PermissionsView { [weak self] in self?.permissionsWindow?.close() }, title: "Permissions")
        w.styleMask.remove(.resizable)
        w.center()
        permissionsWindow = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}
