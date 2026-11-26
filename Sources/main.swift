// Orchard: puts your own apps, files, websites, Shortcuts and commands in the Apple menu.

import ApplicationServices
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var tap: CFMachPort?
    private var trustTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        log("launched v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?")")
        if let mode = ProcessInfo.processInfo.environment["ORCHARD_DEBUG_SLIDE"] {
            DebugSlide.run(passive: mode == "real")
            if mode == "twice" { DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { DebugSlide.run(passive: false) } }
            if mode == "real" { return } // leave the real menu completely alone for comparison
        }
        _ = ItemStore.shared
        trackActiveApps()
        MenuWatcher.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            AppleMenu.shared.close()
        }
        if ProcessInfo.processInfo.environment["ORCHARD_DEBUG_OPEN"] != nil { // for screenshots while developing
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { AppleMenu.shared.openReplacingSystemMenu() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            AppleMenu.shared.forgetLogo()
        }
        if AXIsProcessTrusted() {
            installTap()
        } else {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            trustTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.installTap() }
            }
        }
        if !Prefs.shared.onboarded || !AXIsProcessTrusted() {
            Prefs.shared.onboarded = true
            EditorWindow.shared.show()
        }
    }

    // Opening Orchard again (from Finder or Spotlight) shows the editor.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        EditorWindow.shared.show()
        return false
    }

    private func installTap() {
        let mask = CGEventMask((1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.mouseMoved.rawValue) | (1 << 29)) // 29: trackpad gestures
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<AppDelegate>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(type, event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("event tap failed (permission?); retrying")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.installTap() }
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        eventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log("event tap installed")
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if type.rawValue == 29 {
            // Three or more fingers on the trackpad while our menu is open: a Mission Control or Space
            // swipe is starting. Real menus close for those, so ours does too.
            if AppleMenu.shared.isOpen, let e = NSEvent(cgEvent: event), e.touches(matching: .touching, in: nil).count >= 3 {
                AppleMenu.shared.close()
            }
            return pass
        }
        if type == .mouseMoved {
            // Cheap: only does anything while Orchard's Apple menu is open and the pointer is in the menu bar.
            let p = event.location
            if !AppleMenu.shared.isOpen, AppleMenu.shared.systemMenuOpen != nil, AppleMenu.shared.interceptSlide(to: p) {
                return nil // the app never sees the pointer reach the logo, so its real Apple menu never opens
            }
            return pass
        }
        guard type == .leftMouseDown, !event.flags.contains(.maskCommand), !event.flags.contains(.maskControl) else { return pass }
        return AppleMenu.shared.handleClick(at: event.location) ? nil : pass
    }
}

/// Development only: opens the frontmost app's File menu, then glides the pointer onto the Apple logo,
/// so the slide can be screen-recorded and compared with the real menu.
enum DebugSlide {
    static func run(passive: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard let (bar, _) = frontmostMenuBar(), let items: [AXUIElement] = ax(bar, kAXChildrenAttribute), items.count > 2,
                  let logo = axFrame(items[0]), let file = axFrame(items[1]) else { log("debug slide: no menu bar"); return }
            let start = CGPoint(x: file.midX, y: file.midY), end = CGPoint(x: logo.midX, y: logo.midY)
            move(to: start)
            let back = ProcessInfo.processInfo.environment["ORCHARD_DEBUG_BACK"] != nil
            // The whole sequence runs on its own thread: once Orchard's menu is open the main thread is busy.
            Thread.detachNewThread {
                usleep(150_000)
                AXUIElementPerformAction(items[1], kAXPressAction as CFString)
                log("debug slide: opened the app menu, sliding to the logo")
                usleep(800_000)
                let steps = 24
                for i in 1...steps {
                    let t = CGFloat(i) / CGFloat(steps)
                    move(to: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
                    usleep(16_000)
                }
                usleep(1_200_000)
                if back {
                    move(to: CGPoint(x: end.x + 30, y: end.y + 45)) // dip into the menu
                    usleep(400_000)
                    for i in 1...steps { // and slide back out onto the app's menu
                        let t = CGFloat(i) / CGFloat(steps)
                        move(to: CGPoint(x: end.x + (start.x - end.x) * t, y: end.y))
                        usleep(16_000)
                    }
                    usleep(1_400_000)
                }
                for k in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: k)?.post(tap: .cghidEventTap) }
                if passive { usleep(300_000); DispatchQueue.main.async { NSApp.terminate(nil) } }
            }
        }
    }

    private static func move(to p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}

/// The event tap's run loop source, also added to an open menu's private run loop mode so clicks and
/// gestures are still seen while Orchard's menu is open.
var eventTapSource: CFRunLoopSource?

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // no Dock icon, no menu bar item
app.run()
