// "Presented Apps" window: add apps with open windows to the config, remove them, set their crop.

import SwiftUI
import UniformTypeIdentifiers

struct OpenEntry: Identifiable {
    let id: String
    let bundleID: String
    let app: NSRunningApplication
    let detail: String
}

@MainActor @Observable
final class AppsModel {
    var rules: [Rule]
    private(set) var saved: [Rule]
    var search = ""
    var showAll = false { didSet { refresh() } }
    private var windows: [WinInfo] = []
    @ObservationIgnored private var nameCache: [String: [String]] = [:]
    private unowned let controller: Controller

    init(controller: Controller) {
        self.controller = controller
        rules = controller.config.rules
        saved = controller.config.rules
    }

    var changed: Bool { rules != saved }
    func isAdded(_ id: String) -> Bool { rules.contains { $0.bundleID == id } }

    func matches(name: String?, id: String) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || ([id, name ?? ""] + names(id)).contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// The app's name in each of the user's languages plus English, so "Vorschau" finds Preview and vice versa.
    private func names(_ id: String) -> [String] {
        if let n = nameCache[id] { return n }
        var out: [String] = []
        if let url = appURL(id), let b = Bundle(url: url) {
            out.append(FileManager.default.displayName(atPath: url.path))
            if let n = b.infoDictionary?["CFBundleName"] as? String { out.append(n) }
            if #available(macOS 15.4, *) { for lang in Locale.preferredLanguages + ["en"] {
                for key in ["CFBundleDisplayName", "CFBundleName"] {
                    let s = b.localizedString(forKey: key, value: "", table: "InfoPlist",
                                              localizations: [Locale.Language(identifier: lang)])
                    if !s.isEmpty, s != key { out.append(s) }
                }
            } }
        }
        nameCache[id] = out
        return out
    }

    /// Simple: one entry per app with a window that isn't added yet (front to back).
    /// All: every window, including minimized ones and other Spaces, plus running apps without windows.
    var openEntries: [OpenEntry] {
        let me = getpid()
        var seen = Set<String>()
        var out: [OpenEntry] = []
        for w in windows where w.pid != me {
            guard let app = NSRunningApplication(processIdentifier: w.pid), let id = app.bundleIdentifier else { continue }
            if showAll {
                seen.insert(id)
                out.append(OpenEntry(id: "w\(w.id)", bundleID: id, app: app, detail: w.name.isEmpty ? "Untitled window" : w.name))
            } else if !isAdded(id), seen.insert(id).inserted {
                out.append(OpenEntry(id: id, bundleID: id, app: app, detail: w.name.isEmpty ? id : w.name))
            }
        }
        if showAll {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { continue }
                out.append(OpenEntry(id: id, bundleID: id, app: app, detail: "No open windows"))
            }
            out.sort { ($0.app.localizedName ?? $0.bundleID).localizedCaseInsensitiveCompare($1.app.localizedName ?? $1.bundleID) == .orderedAscending }
        }
        return out.filter { matches(name: $0.app.localizedName, id: $0.bundleID) }
    }

    func refresh() { windows = onScreenWindows(showAll ? [.optionAll, .excludeDesktopElements] : [.optionOnScreenOnly, .excludeDesktopElements]) }
    func add(_ id: String) { rules.append(Rule(bundleID: id, crop: "none", top: nil)) }
    func remove(_ id: String) { rules.removeAll { $0.bundleID == id } }
    func reset() { rules = saved }

    func apply() {
        controller.config.rules = rules
        saveConfig(controller.config)
        controller.reloadConfig() // applies live, no restart
        saved = rules
        controller.appsWindow?.close()
    }

    func reloadFromFile() {
        controller.reloadConfig()
        rules = controller.config.rules
        saved = rules
    }

    func openFile() { controller.editConfig() }
}

struct AppsView: View {
    @Bindable var model: AppsModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps by name or bundle ID", text: $model.search)
                    .textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 20)

            Form {
                Section {
                    if model.rules.isEmpty {
                        Text("No apps yet. Add one from the open windows below.").foregroundStyle(.secondary)
                    }
                    ForEach($model.rules, id: \.bundleID) { $rule in
                        if model.matches(name: appName(rule.bundleID), id: rule.bundleID) {
                            RuleRow(rule: $rule) { withAnimation { model.remove(rule.bundleID) } }
                        }
                    }
                } header: {
                    Text("Presented Apps")
                } footer: {
                    Text("When one of these apps is frontmost, its window goes up on the external display.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    let entries = model.openEntries
                    if entries.isEmpty {
                        Text(model.search.isEmpty ? "Every app with an open window is already added." : "No matches.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        HStack {
                            AppLabel(icon: entry.app.icon, name: entry.app.localizedName ?? entry.bundleID, detail: entry.detail)
                            Spacer()
                            if model.isAdded(entry.bundleID) {
                                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                                    .help("Already added")
                            } else {
                                Button { withAnimation { model.add(entry.bundleID) } } label: {
                                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.green)
                                }
                                .buttonStyle(.borderless)
                                .help("Add \(entry.app.localizedName ?? entry.bundleID)")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Open Windows")
                        Spacer()
                        if #available(macOS 26, *) {
                            GlassSwitch(on: $model.showAll, off: "Simple", onLabel: "All")
                        } else {
                            Picker("View", selection: $model.showAll) {
                                Text("Simple").tag(false)
                                Text("All").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if model.changed {
                    Button("Reset Changes") { withAnimation { model.reset() } }
                        .controlSize(.large)
                }
                Spacer()
                Menu("Config File") {
                    Button("Open in TextEdit") { model.openFile() }
                    Button("Reload from File") { model.reloadFromFile() }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.trailing, 8)
                Button("Apply") { model.apply() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.changed)
            }
            .padding(14)
        }
        .frame(minWidth: 500, minHeight: 440)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh() // pick up windows opened while we were in the background
        }
    }
}

/// Two-way switch drawn in Liquid Glass: both halves are glass, the selected one is accent-tinted.
@available(macOS 26, *)
private struct GlassSwitch: View {
    @Binding var on: Bool
    let off: String, onLabel: String
    @State private var width: CGFloat = 0   // whole control
    @State private var dragX: CGFloat?      // pointer x while dragging

    var body: some View {
        let half = width / 2
        // Thumb's leading edge: follows the pointer while dragging, otherwise rests on the selection.
        let x = dragX.map { min(max($0 - half / 2, 0), half) } ?? (on ? half : 0)
        let lit = x > half / 2              // which label the thumb is mostly over
        HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { value in
                ZStack {                    // hidden copies keep both segments the same width
                    Text(off).hidden()
                    Text(onLabel).hidden()
                    Text(value ? onLabel : off).foregroundStyle(lit == value ? .white : .primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
            }
        }
        .background(alignment: .leading) {
            Color.clear
                .frame(width: max(half - 4, 0))
                .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
                .padding(2)
                .scaleEffect(dragX == nil ? 1 : 1.08)
                .offset(x: x)
        }
        .background(.quaternary, in: .capsule)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(.capsule)
        .gesture(
            DragGesture(minimumDistance: 0)   // 0 so a plain click selects too
                .onChanged { g in withAnimation(.interactiveSpring) { dragX = g.location.x } }
                .onEnded { g in withAnimation(.snappy) { on = g.location.x > half; dragX = nil } }
        )
        .accessibilityRepresentation {
            Picker("View", selection: $on) {
                Text(off).tag(false)
                Text(onLabel).tag(true)
            }
        }
    }
}

private func appURL(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
private func appName(_ id: String) -> String? { appURL(id).map { FileManager.default.displayName(atPath: $0.path) } }

private struct RuleRow: View {
    @Binding var rule: Rule
    let remove: () -> Void

    var body: some View {
        let url = appURL(rule.bundleID)
        HStack(spacing: 10) {
            AppLabel(icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application),
                     name: appName(rule.bundleID) ?? rule.bundleID,
                     detail: url == nil ? "Not installed" : rule.bundleID)
            Spacer()
            if rule.crop == "top" {
                if rule.top != nil {
                    TextField("Points", value: Binding(get: { rule.top ?? 0 }, set: { rule.top = $0 }), format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 48)
                    Text("pt").foregroundStyle(.secondary)
                }
                Toggle("Auto", isOn: Binding(get: { rule.top == nil }, set: { rule.top = $0 ? nil : 0 }))
                    .toggleStyle(.checkbox)
                    .help("Detect the title bar and toolbar height automatically")
            }
            Picker("Show", selection: $rule.crop) {
                Text("Whole Window").tag("none")
                Text("Web Page Only").tag("web")
                Text("Trim Top").tag("top")
            }
            .labelsHidden()
            .fixedSize()
            Button(action: remove) {
                Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Remove")
        }
    }
}

private struct AppLabel: View {
    let icon: NSImage?
    let name: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon ?? NSImage()).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

extension Controller {
    @objc func showAppsWindow() {
        if appsWindow?.isVisible != true { // fresh model each time it opens: unapplied edits are dropped on close
            let w = hostWindow(AppsView(model: AppsModel(controller: self)), title: "Presented Apps")
            w.setContentSize(NSSize(width: 560, height: 640))
            w.center()
            appsWindow = w
        }
        NSApp.activate()
        appsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Window for a SwiftUI view.
@MainActor func hostWindow<V: View>(_ view: V, title: String) -> NSWindow {
    let host = NSHostingController(rootView: view)
    host.sceneBridgingOptions = []
    let w = NSWindow(contentViewController: host)
    w.title = title
    w.setContentSize(host.view.fittingSize) // size before center(): SwiftUI otherwise sizes it later, off-center
    w.isReleasedWhenClosed = false
    return w
}
