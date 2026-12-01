import ApplicationServices

// MARK: - Accessibility helpers

func axAttr<T>(_ el: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
    return v as? T
}

func axFrame(_ el: AXUIElement) -> CGRect? {
    var pv: CFTypeRef?, sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success,
          let pv, let sv,
          CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID()
    else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
    AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}

func axSetFrame(_ el: AXUIElement, _ r: CGRect) {
    var pt = r.origin, sz = r.size
    if let p = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, p) }
    if let s = AXValueCreate(.cgSize, &sz) { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, s) }
    if let p = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, p) }
}

/// The AX window of `pid` whose frame matches `b` (falls back to the focused window).
func axWindow(pid: pid_t, matching b: CGRect) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    let wins: [AXUIElement] = axAttr(app, kAXWindowsAttribute) ?? []
    let match = wins.first { w in axFrame(w).map { framesMatch($0, b) } ?? false }
    return match ?? axAttr(app, kAXFocusedWindowAttribute)
}

func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2
        && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
}

/// The app's AX main (else focused) window frame. Excludes popups like Safari's tab-hover previews,
/// which show up in the CG window list as ordinary layer-0 windows.
func axMainWindowFrame(pid: pid_t) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    guard let w: AXUIElement = axAttr(app, kAXMainWindowAttribute) ?? axAttr(app, kAXFocusedWindowAttribute)
    else { return nil }
    return axFrame(w)
}

/// Breadth-first search for the page area of a browser window.
func findWebArea(in root: AXUIElement) -> AXUIElement? {
    var queue = [root]
    var visited = 0
    while !queue.isEmpty && visited < 600 {
        let el = queue.removeFirst()
        visited += 1
        let role: String? = axAttr(el, kAXRoleAttribute)
        if role == "AXWebArea" { return el }
        if let kids: [AXUIElement] = axAttr(el, kAXChildrenAttribute) { queue.append(contentsOf: kids) }
    }
    return nil
}

/// The on-screen part of an element: its frame clipped by its ancestors (scroll view, groups) up to the window.
/// Needed because a browser's AXWebArea is the whole document and moves/grows when you scroll.
func axVisibleFrame(_ el: AXUIElement) -> CGRect? {
    guard var r = axFrame(el) else { return nil }
    var cur = el
    for _ in 0..<10 {
        guard let parent: AXUIElement = axAttr(cur, kAXParentAttribute) else { break }
        let role: String? = axAttr(parent, kAXRoleAttribute)
        if role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) { break }
        if let f = axFrame(parent), f.width > 0, f.height > 0 { r = r.intersection(f) }
        cur = parent
    }
    return r.isNull ? nil : r
}

func locateWebArea(pid: pid_t, bounds: CGRect) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    // Chromium-based browsers only build their accessibility tree when asked.
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    guard let win = axWindow(pid: pid, matching: bounds) else { return nil }
    return findWebArea(in: win)
}
