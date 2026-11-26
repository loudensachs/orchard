// The pill the real menu bar draws behind the Apple logo while its menu is open. Orchard's menu is
// its own window, so the menu bar doesn't draw it for us; this small window does, matched to the
// real one from screen recordings (a capsule from 5pt left of the logo frame, 24.5pt tall).

import Cocoa

final class LogoHighlight {
    static let shared = LogoHighlight()
    private var window: NSWindow?

    func show(around logo: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let rect = CGRect(x: logo.minX - 5, y: 4.25, width: logo.width + 9.5, height: 24.5)
        let frame = NSRect(x: rect.minX, y: primary.frame.height - rect.maxY, width: rect.width, height: rect.height)
        if window == nil {
            let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let v = NSView()
            v.wantsLayer = true
            w.contentView = v
            window = w
        }
        guard let w = window, let layer = w.contentView?.layer else { return }
        w.setFrame(frame, display: false)
        layer.cornerRadius = frame.height / 2
        layer.cornerCurve = .continuous
        // White veil on dark menu bars (measured ~20%), dark veil on light ones.
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        layer.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.2) : NSColor.black.withAlphaComponent(0.1)).cgColor
        w.orderFrontRegardless()
    }

    func hide() { window?.orderOut(nil) }
}
