import AppKit

// MARK: - Screens

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    var isBuiltin: Bool { CGDisplayIsBuiltin(displayID) != 0 }
}

func laptopScreen() -> NSScreen? { NSScreen.screens.first { $0.isBuiltin } ?? NSScreen.screens.first }
func externalScreens() -> [NSScreen] {
    let lap = laptopScreen()
    return NSScreen.screens.filter { $0 != lap }
}
/// The preferred external display if connected, else the first one.
func externalScreen(_ preferred: CGDirectDisplayID? = nil) -> NSScreen? {
    let all = externalScreens()
    return all.first { $0.displayID == preferred } ?? all.first
}

/// AppKit rect (origin bottom-left of primary screen) -> global top-left coordinates (CG / Accessibility).
func toTopLeft(_ r: CGRect) -> CGRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}

func roundedInward(_ r: CGRect) -> CGRect {
    let x0 = ceil(r.minX), y0 = ceil(r.minY), x1 = floor(r.maxX), y1 = floor(r.maxY)
    return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
}

// MARK: - Window list (front to back)

struct WinInfo {
    let id: CGWindowID
    let pid: pid_t
    let bounds: CGRect // global top-left coordinates, points
    let name: String   // window title (needs Screen Recording permission, else empty)
}

func onScreenWindows(_ options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]) -> [WinInfo] {
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
        as? [[String: Any]] else { return [] }
    return list.compactMap { d in
        guard (d[kCGWindowLayer as String] as? Int) == 0,
              let id = d[kCGWindowNumber as String] as? CGWindowID,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t,
              let bd = d[kCGWindowBounds as String] as? NSDictionary,
              let b = CGRect(dictionaryRepresentation: bd as CFDictionary),
              b.width >= 100, b.height >= 100,
              (d[kCGWindowAlpha as String] as? Double ?? 1) > 0
        else { return nil }
        return WinInfo(id: id, pid: pid, bounds: b, name: d[kCGWindowName as String] as? String ?? "")
    }
}
