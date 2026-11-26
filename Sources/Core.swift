// Shared helpers: logging, Accessibility access, SF Symbols, menu bar geometry.

import ApplicationServices
import Cocoa

// MARK: Logging

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orchard.log")

private let logStamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return f
}()

func log(_ s: String) {
    let line = "\(logStamp.string(from: Date())) \(s)\n"
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

// MARK: Accessibility

func ax<T>(_ el: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
    return v as? T
}

/// Frame in global coordinates, origin at the top-left of the primary display.
func axFrame(_ el: AXUIElement) -> CGRect? {
    var p: CFTypeRef?, s: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success,
          let pv = p, let sv = s, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &point)
    AXValueGetValue(sv as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

/// The last app other than Orchard to be frontmost. While Orchard's own window is in front,
/// its Apple menu is read from this app instead (the Apple menu is the same in every app).
var lastExternalApp: NSRunningApplication?
private var activationObserver: Any?

func trackActiveApps() {
    if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { lastExternalApp = app }
    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() {
            lastExternalApp = app
        }
    }
}

/// The frontmost app's menu bar, or the last other app's while Orchard's window is in front.
func frontmostMenuBar() -> (AXUIElement, NSRunningApplication)? {
    guard var app = NSWorkspace.shared.frontmostApplication else { return nil }
    if app.processIdentifier == getpid() {
        guard let other = lastExternalApp, !other.isTerminated else { return nil }
        app = other
    }
    let appEl = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appEl, 0.4) // never hang on an unresponsive app
    guard let bar: AXUIElement = ax(appEl, kAXMenuBarAttribute) else { return nil }
    return (bar, app)
}

/// The Apple item: always the first item of the frontmost app's menu bar.
func appleMenuBarItem() -> AXUIElement? {
    guard let (bar, _) = frontmostMenuBar(), let items: [AXUIElement] = ax(bar, kAXChildrenAttribute) else { return nil }
    return items.first
}

/// The role of whatever is on screen at a point (global, top-left origin).
func axRole(at p: CGPoint) -> String? {
    var el: AXUIElement?
    let sys = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(sys, 0.2)
    guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return nil }
    return ax(el, kAXRoleAttribute)
}

// MARK: Symbols

func symbolImage(_ name: String?, size: CGFloat = 13) -> NSImage? {
    guard let name, let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    return img.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
}

// MARK: Menu bar geometry

/// Height of the menu bar on the screen holding `p` (global, top-left origin), and whether p is inside it.
func isInMenuBar(_ p: CGPoint) -> Bool {
    guard let primary = NSScreen.screens.first else { return false }
    let primaryH = primary.frame.height
    for s in NSScreen.screens {
        let top = primaryH - s.frame.maxY
        guard p.x >= s.frame.minX, p.x < s.frame.maxX, p.y >= top, p.y < top + s.frame.height else { continue }
        // The menu bar is as tall as the notch area on notched screens, and visibleFrame doesn't
        // include it when the menu bar is hidden (fullscreen apps), so take the largest measure.
        let barH = max(s.frame.maxY - s.visibleFrame.maxY, s.safeAreaInsets.top, NSStatusBar.system.thickness, 24)
        return p.y < top + barH
    }
    return false
}
