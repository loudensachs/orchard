// The custom Apple menu. macOS has no API to add to it (each app builds its own copy with private
// code), so Orchard intercepts the click on the logo, reads the real menu through Accessibility,
// and pops up a native menu in the same place with the real items plus yours.

import ApplicationServices
import Cocoa

private let systemSymbols: [(prefix: String, symbol: String)] = [
    ("About This Mac", "laptopcomputer"), ("System Information", "info.circle"),
    ("System Settings", "gear"), ("App Store", "bag"), ("Recent Items", "clock"),
    ("Force Quit", "xmark.circle"), ("Sleep", "moon"), ("Restart", "arrowtriangle.backward"),
    ("Shut Down", "power"), ("Lock Screen", "lock"), ("Log Out", "person.crop.circle"),
]

final class AppleMenu: NSObject, NSMenuDelegate {
    static let shared = AppleMenu()
    private(set) var isOpen = false
    private var openMenu: NSMenu?

    /// Where the Apple logo was last found. Checking this first keeps the event tap fast: slow
    /// Accessibility calls inside the tap make macOS drop the click to the normal menu.
    private var logoFrame: CGRect?

    /// Called from the event tap for every plain left click. Returns true if the click was consumed.
    func handleClick(at p: CGPoint) -> Bool {
        guard p.x < 160, p.y < 60 else { return false }
        let near = "click (\(Int(p.x)),\(Int(p.y)))"
        guard isInMenuBar(p) else { log("\(near): below the menu bar, passed"); return false }
        if let f = logoFrame, f.contains(p) {
            if isOpen { openMenu?.cancelTracking() } else { DispatchQueue.main.async { self.open() } }
            return true
        }
        guard let apple = appleMenuBarItem() else {
            log("\(near): couldn't read the frontmost app's menu bar (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")), passed")
            return false
        }
        guard let frame = axFrame(apple), frame.contains(p) else {
            log("\(near): not on the logo (logo at \(axFrame(apple).map { "\($0)" } ?? "unknown")), passed")
            return false
        }
        log("\(near): logo found at \(frame)")
        logoFrame = frame
        if isOpen { openMenu?.cancelTracking() } else { DispatchQueue.main.async { self.open() } }
        return true
    }

    /// A menu of the frontmost app that is open right now (set by MenuWatcher), so a slide onto the
    /// logo can be caught before the app switches to its real Apple menu.
    var systemMenuOpen: AXUIElement?

    /// From the event tap, for every pointer move. Returns true to swallow the move: the pointer has
    /// slid from another open menu onto the logo, and the app must not see it.
    func interceptSlide(to p: CGPoint) -> Bool {
        guard !isOpen, Prefs.shared.takeOverHover, let other = systemMenuOpen, let f = logoFrame, f.contains(p) else { return false }
        systemMenuOpen = nil
        // macOS closes the app's own menu as soon as Orchard's starts, so there's nothing to close here.
        log("slide: pointer reached the logo")
        _ = other
        // Cover the frame or two before our menu is drawn with a picture of it from last time.
        if ProcessInfo.processInfo.environment["ORCHARD_DEBUG_NOSTANDIN"] == nil { MenuStandIn.shared.show() }
        if let f = logoFrame { LogoHighlight.shared.show(around: f) }
        DispatchQueue.main.async { self.open() }
        return true
    }

    // MARK: While the menu is open
    //
    // An open NSMenu runs the main thread in its own private run loop mode, so work queued with
    // DispatchQueue.main waits until the menu closes. A timer added to that mode keeps running:
    // it watches the pointer for slides onto other menu titles and handles close requests.

    private var trackingTimer: CFRunLoopTimer?
    private var closeRequested = false
    /// The other titles in the menu bar (File, Edit, ...) and where they are, from the last snapshot.
    private var titles: [(element: AXUIElement, frame: CGRect)] = []
    private var timerModes: Set<String> = []

    /// Set once the pointer has been seen on the logo or inside the menu. Until then a pointer over
    /// another title is just where it was before the slide (a swallowed move doesn't update the
    /// reported position), not a slide back.
    private var armed = false
    private var ticks = 0
    private var standInFrames = 0
    private var fadeStripped = false
    private let standInHold = Int(ProcessInfo.processInfo.environment["ORCHARD_DEBUG_HOLD"] ?? "") ?? 2

    /// Orchard's open menu window (AppKit creates it; found by class name).
    private func menuWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.className.contains("Menu") && $0.frame.height > 100 }
    }
    private var slideStarted: CFAbsoluteTime?

    func menuWillOpen(_ menu: NSMenu) {
        closeRequested = false
        ticks = 0
        fadeStripped = false
        standInFrames = 0
        armed = false
        slideStarted = nil
        timerModes = []
        let t = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.016, 0.016, 0, 0) { [weak self] _ in self?.tick() }
        trackingTimer = t
        CFRunLoopAddTimer(CFRunLoopGetMain(), t, .commonModes)
        addTimerToCurrentMode()
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        addTimerToCurrentMode() // by now the run loop is in the menu's private mode
    }

    func menuDidClose(_ menu: NSMenu) {
        MenuStandIn.shared.hide()
        if let t = trackingTimer { CFRunLoopTimerInvalidate(t) }
        trackingTimer = nil
    }

    private func addTimerToCurrentMode() {
        guard let t = trackingTimer, let mode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain()) else { return }
        let name = mode.rawValue as String
        guard !timerModes.contains(name) else { return }
        timerModes.insert(name)
        log("menu run loop mode: \(name)")
        CFRunLoopAddTimer(CFRunLoopGetMain(), t, mode)
        if let src = eventTapSource { CFRunLoopAddSource(CFRunLoopGetMain(), src, mode) }
    }

    private func tick() {
        guard isOpen, let menu = openMenu else { return }
        ticks += 1
        if let w = menuWindow() {
            // A popped-up menu fades in over several frames; menus you slide between don't. Finish the
            // fade at once so ours is fully drawn immediately.
            if !fadeStripped {
                fadeStripped = true
                var layers = 0, anims = 0
                func strip(_ l: CALayer) {
                    layers += 1
                    anims += l.animationKeys()?.count ?? 0
                    l.removeAllAnimations()
                    l.sublayers?.forEach(strip)
                }
                if let root = w.contentView?.superview?.layer ?? w.contentView?.layer { strip(root) }
                w.alphaValue = 1
                log("menu window up after \(ticks) ticks: stripped \(anims) animations from \(layers) layers")
            }
            // The real menu is on screen: the stand-in picture has done its job.
            if MenuStandIn.shared.isShowing {
                standInFrames += 1
                if standInFrames >= standInHold { MenuStandIn.shared.hide() }
            }
            // Keep a picture of the menu for next time (once, when settled and nothing is highlighted).
            if !MenuStandIn.shared.hasImage, ticks > 12, menu.highlightedItem == nil { MenuStandIn.shared.capture(w) }
        } else if ticks > 30 {
            MenuStandIn.shared.hide() // safety: never leave the picture up
        }
        if closeRequested {
            closeRequested = false
            menu.cancelTrackingWithoutAnimation()
            return
        }
        let m = NSEvent.mouseLocation // bottom-left origin; convert to top-left like Accessibility frames
        let p = CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
        let onLogo = logoFrame?.contains(p) ?? false
        if onLogo || !isInMenuBar(p) { armed = true; return }
        if let started = slideStarted {
            // The app should have taken over by now (opening its menu closes ours). If not, close ours.
            if CFAbsoluteTimeGetCurrent() - started > 0.25 { menu.cancelTrackingWithoutAnimation() }
            return
        }
        guard armed else { return }
        if let hit = titles.first(where: { $0.frame.contains(p) }) {
            log("slide: from the Apple menu to another menu")
            // Open the app's menu right away; macOS closes ours the moment it starts, so the swap is instant.
            slideStarted = CFAbsoluteTimeGetCurrent()
            let el = hit.element
            DispatchQueue.global(qos: .userInteractive).async { AXUIElementPerformAction(el, kAXPressAction as CFString) }
        }
    }

    /// Closes Orchard's menu if it's open (Mission Control, Space switches).
    func close() {
        guard isOpen else { return }
        closeRequested = true // also picked up by the timer that runs while the menu is open
        openMenu?.cancelTracking()
    }

    /// The real Apple menu opened without a click (see MenuWatcher): show ours instead.
    func openReplacingSystemMenu() { open() }

    private var pendingSlide: AXUIElement?

    func forgetLogo() { logoFrame = nil }

    // MARK: Snapshot
    //
    // While an app is showing one of its own menus it answers Accessibility slowly, so reading the
    // Apple menu at the moment it's needed (sliding over from File) left a visible blank gap. Orchard
    // keeps a ready copy instead: read when apps switch and after each use, built into a menu instantly.

    private struct Entry {
        var title: String
        var enabled: Bool
        var key = ""
        var mask: NSEvent.ModifierFlags = []
        var element: AXUIElement?
        var children: [Entry] = []
        var separator = false
    }
    private var snapshot: [Entry] = []
    private var snapshotPID: pid_t = 0

    /// Re-reads the frontmost app's Apple menu into the snapshot (and the logo's position).
    func refreshSnapshot() {
        guard !isOpen, let (bar, app) = frontmostMenuBar(), let items: [AXUIElement] = ax(bar, kAXChildrenAttribute),
              let apple = items.first, let kids: [AXUIElement] = ax(apple, kAXChildrenAttribute), let axMenu = kids.first else { return }
        let entries = read(axMenu, depth: 0)
        guard !entries.isEmpty else { return }
        snapshot = entries
        snapshotPID = app.processIdentifier
        if let f = axFrame(apple) { logoFrame = f }
        titles = items.dropFirst().compactMap { el in axFrame(el).map { (el, $0) } }
        rebuildReadyMenu()
    }

    private func read(_ axMenu: AXUIElement, depth: Int) -> [Entry] {
        guard depth < 2, let children: [AXUIElement] = ax(axMenu, kAXChildrenAttribute) else { return [] }
        return children.map { child in
            let title: String = ax(child, kAXTitleAttribute) ?? ""
            if title.isEmpty { return Entry(title: "", enabled: false, separator: true) }
            var e = Entry(title: title, enabled: (ax(child, kAXEnabledAttribute) as Bool?) ?? true, element: child)
            let mods: Int = ax(child, kAXMenuItemCmdModifiersAttribute) ?? 0
            if let c: String = ax(child, kAXMenuItemCmdCharAttribute), !c.isEmpty {
                e.key = c.lowercased()
            } else if let vk: Int = ax(child, kAXMenuItemCmdVirtualKeyAttribute), vk == 53 {
                e.key = "\u{1b}"
            }
            if !e.key.isEmpty {
                if mods & 8 == 0 { e.mask.insert(.command) }
                if mods & 1 != 0 { e.mask.insert(.shift) }
                if mods & 2 != 0 { e.mask.insert(.option) }
                if mods & 4 != 0 { e.mask.insert(.control) }
            }
            if let subs: [AXUIElement] = ax(child, kAXChildrenAttribute), let sub = subs.first {
                e.children = read(sub, depth: depth + 1)
            }
            return e
        }
    }

    @discardableResult
    private func build(_ entries: [Entry], into menu: NSMenu) -> Int {
        var count = 0
        for e in entries {
            if e.separator {
                if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
                continue
            }
            let item = NSMenuItem(title: e.title, action: #selector(pressOriginal(_:)), keyEquivalent: e.key)
            item.keyEquivalentModifierMask = e.mask
            item.target = self
            item.representedObject = e.element
            item.isEnabled = e.enabled
            item.image = Prefs.shared.systemIcons ? symbolImage(systemSymbols.first { e.title.hasPrefix($0.prefix) }?.symbol) : nil
            if !e.children.isEmpty {
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                if build(e.children, into: submenu) > 0 {
                    item.submenu = submenu
                    item.action = nil
                }
            }
            menu.addItem(item)
            count += 1
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        pairAlternates(in: menu)
        return count
    }

    private func open() {
        guard !isOpen else { return }
        let pid = NSWorkspace.shared.frontmostApplication.map { $0.processIdentifier == getpid() ? (lastExternalApp?.processIdentifier ?? 0) : $0.processIdentifier } ?? 0
        if snapshot.isEmpty || snapshotPID != pid || logoFrame == nil || readyMenu == nil { refreshSnapshot() }
        show(frame: logoFrame ?? CGRect(x: 10, y: 0, width: 34, height: 24))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshSnapshot() } // pick up any changes for next time
    }

    /// The whole menu, built ahead of time and reused, so opening it does no work at all: building it
    /// at the last moment (icons, items) was most of the delay when sliding over from another menu.
    private var readyMenu: NSMenu?

    /// Rebuilds the ready menu (after the snapshot refreshes, or your items or settings change).
    func rebuildReadyMenu() {
        guard !isOpen else { return }
        let menu = readyMenu ?? NSMenu()
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.delegate = self
        let originals = build(snapshot, into: menu)
        if originals == 0 {
            let item = NSMenuItem(title: "Couldn't read the Apple menu", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        insertCustomItems(into: menu)
        // NSMenu leaves less room under the last item than above the first; the real Apple menu is even.
        let spacer = NSMenuItem()
        spacer.view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 6))
        spacer.isEnabled = false
        menu.addItem(spacer)
        readyMenu = menu
        // The stand-in picture is only stale if what the menu shows has actually changed.
        let signature = menu.items.map { "\($0.title)|\($0.isEnabled)|\($0.keyEquivalent)|\($0.image != nil)|\($0.isSeparatorItem)|\($0.isAlternate)" }
            .joined(separator: "\n") + "\(logoFrame ?? .zero)"
        if signature != menuSignature {
            menuSignature = signature
            MenuStandIn.shared.invalidate()
        }
    }
    private var menuSignature = ""

    private func show(frame: CGRect) {
        if readyMenu == nil { rebuildReadyMenu() }
        guard let menu = readyMenu else { return }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        isOpen = true
        openMenu = menu
        LogoHighlight.shared.show(around: frame)
        // The real menu's edge sits 5pt left of the logo's frame (measured from screen recordings).
        menu.popUp(positioning: nil, at: NSPoint(x: frame.minX - 5, y: primaryH - frame.maxY - 2), in: nil)
        LogoHighlight.shared.hide()
        isOpen = false
        openMenu = nil
        if let next = pendingSlide {
            pendingSlide = nil
            DispatchQueue.global(qos: .userInteractive).async { AXUIElementPerformAction(next, kAXPressAction as CFString) }
        }
    }

    /// Accessibility lists Option-key alternates as ordinary items. Pair each with its normal item and
    /// mark it as an AppKit alternate, so it stays hidden until Option is held, like the real menu.
    private func pairAlternates(in menu: NSMenu) {
        var i = 0
        while i + 1 < menu.items.count {
            let a = menu.items[i], b = menu.items[i + 1]
            guard !a.isSeparatorItem, !b.isSeparatorItem, let altIsSecond = alternateOrder(a.title, b.title) else {
                i += 1
                continue
            }
            let (primary, alt) = altIsSecond ? (a, b) : (b, a)
            // AppKit can only hide an alternate whose shortcut adds modifiers to the primary's
            // (Force Quit… ⌥⌘⎋ vs Force Quit <App> ⌥⇧⌘⎋ doesn't), otherwise it shows the wrong one: drop it.
            if !primary.keyEquivalent.isEmpty, primary.keyEquivalent == alt.keyEquivalent,
               !alt.keyEquivalentModifierMask.isSuperset(of: primary.keyEquivalentModifierMask) {
                menu.removeItem(alt)
                i += 1
                continue
            }
            if !altIsSecond {
                menu.removeItem(alt)
                menu.insertItem(alt, at: i + 1)
            }
            if primary.keyEquivalent.isEmpty || primary.keyEquivalent != alt.keyEquivalent {
                primary.keyEquivalent = ""
                primary.keyEquivalentModifierMask = []
                alt.keyEquivalent = ""
                alt.keyEquivalentModifierMask = [.option]
            } else if primary.keyEquivalentModifierMask == alt.keyEquivalentModifierMask {
                alt.keyEquivalentModifierMask.insert(.option)
            }
            alt.isAlternate = true
            i += 2
        }
    }

    private func alternateOrder(_ a: String, _ b: String) -> Bool? {
        func bare(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "") }
        func dots(_ s: String) -> Bool { s.hasSuffix("…") || s.hasSuffix("...") }
        if bare(a) == bare(b), dots(a) != dots(b) { return dots(a) }
        if a.hasPrefix("About This Mac"), b.hasPrefix("System Information") { return true }
        if b.hasPrefix("About This Mac"), a.hasPrefix("System Information") { return false }
        if a.hasPrefix("Force Quit"), b.hasPrefix("Force Quit"), dots(a) != dots(b) { return dots(a) } // "Force Quit <App>" is the ⇧ alternate
        return nil
    }

    // MARK: Your items

    private func insertCustomItems(into menu: NSMenu) {
        var group: [NSMenuItem] = []
        if Prefs.shared.enabled {
            for (i, c) in ItemStore.shared.items.enumerated() {
                if c.kind == .divider {
                    if let last = group.last, !last.isSeparatorItem { group.append(.separator()) }
                    continue
                }
                let item = NSMenuItem(title: c.title.isEmpty ? c.subtitle : c.title, action: #selector(runCustom(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.image = Prefs.shared.showIcons ? c.icon(size: 16) : nil
                group.append(item)
            }
            if let last = group.last, last.isSeparatorItem { group.removeLast() }
        }
        if Prefs.shared.showPermissionWarning && !AXIsProcessTrusted() {
            let warning = NSMenuItem(title: "⚠ Accessibility access needed…", action: #selector(openPermissions), keyEquivalent: "")
            warning.target = self
            group.append(warning)
        }
        // Always offer the editor, so Orchard can be reached from where it lives.
        let edit = NSMenuItem(title: "Settings…", action: #selector(openEditor), keyEquivalent: "")
        edit.target = self
        edit.image = Prefs.shared.showIcons ? symbolImage("leaf") : nil
        group.append(edit)
        // Hold Shift and "Settings…" becomes "Quit Orchard", like the menu's other hidden alternates.
        edit.keyEquivalentModifierMask = []
        let quit = NSMenuItem(title: "Quit Orchard", action: #selector(quitOrchard), keyEquivalent: "")
        quit.target = self
        quit.image = Prefs.shared.showIcons ? symbolImage("xmark.circle") : nil
        quit.keyEquivalentModifierMask = [.shift]
        quit.isAlternate = true
        group.append(quit)

        switch Prefs.shared.placement {
        case "top":
            group.append(.separator())
            for (o, it) in group.enumerated() { menu.insertItem(it, at: o) }
        case "bottom":
            menu.addItem(.separator())
            group.forEach { menu.addItem($0) }
        default: // below App Store: after the second group
            var index = menu.items.count, seps = 0
            for (i, it) in menu.items.enumerated() where it.isSeparatorItem {
                seps += 1
                if seps == 2 { index = i + 1; break }
            }
            if index == menu.items.count { menu.addItem(.separator()) } else { group.append(.separator()) }
            for (o, it) in group.enumerated() { menu.insertItem(it, at: min(index + o, menu.items.count)) }
        }
    }

    @objc private func openPermissions() {
        Prefs.shared.showPermissions = true
        EditorWindow.shared.show()
    }

    @objc private func quitOrchard() {
        log("quit from the Apple menu")
        NSApp.terminate(nil)
    }

    @objc private func openEditor() {
        DispatchQueue.main.async { EditorWindow.shared.show() }
    }

    @objc private func pressOriginal(_ sender: NSMenuItem) {
        guard let obj = sender.representedObject else { return }
        let el = obj as! AXUIElement
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let r = AXUIElementPerformAction(el, kAXPressAction as CFString)
            log("pressed original \"\(sender.title)\": \(r == .success ? "ok" : "error \(r.rawValue)")")
        }
    }

    @objc private func runCustom(_ sender: NSMenuItem) {
        let items = ItemStore.shared.items
        guard sender.tag < items.count else { return }
        ItemStore.shared.run(items[sender.tag])
    }
}
