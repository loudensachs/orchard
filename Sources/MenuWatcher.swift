// Catches the real Apple menu however it opens.
//
// Clicks on the logo are intercepted by the event tap, but the Apple menu can also open without a
// click: sliding over from an open File menu, keyboard navigation (⌃F2), VoiceOver. This watches
// the frontmost app for menus opening through Accessibility; when the one that opened is the Apple
// menu, it closes it at once and opens Orchard's in its place.

import ApplicationServices
import Cocoa

final class MenuWatcher {
    static let shared = MenuWatcher()
    private var observer: AXObserver?
    private var watchedPID: pid_t = 0
    private var appObserver: Any?

    func start() {
        if let app = NSWorkspace.shared.frontmostApplication { watch(app) }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.watch(app) }
        }
    }

    private func watch(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != getpid(), pid != watchedPID else { return }
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        watchedPID = pid
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, _ in
            switch notification as String {
            case kAXMenuOpenedNotification as String: MenuWatcher.shared.menuOpened(element)
            case kAXMenuClosedNotification as String: MenuWatcher.shared.menuClosed(element)
            default: break
            }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        AXObserverAddNotification(obs, appEl, kAXMenuOpenedNotification as CFString, nil)
        AXObserverAddNotification(obs, appEl, kAXMenuClosedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        observer = obs
        // Read this app's Apple menu ahead of time so opening ours is instant.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { AppleMenu.shared.refreshSnapshot() }
    }

    private func menuClosed(_ menu: AXUIElement) {
        if let open = AppleMenu.shared.systemMenuOpen, CFEqual(open, menu) { AppleMenu.shared.systemMenuOpen = nil }
    }

    private func menuOpened(_ menu: AXUIElement) {
        guard Prefs.shared.takeOverHover, !AppleMenu.shared.isOpen else { return }
        // Is the menu that opened the Apple menu? Its parent is the first item of the app's menu bar.
        guard let parent: AXUIElement = ax(menu, kAXParentAttribute) else { return }
        guard let apple = appleMenuBarItem(), CFEqual(parent, apple) else {
            AppleMenu.shared.systemMenuOpen = menu // another menu: watch for a slide onto the logo
            return
        }
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        log("real Apple menu opened without a click; replacing it")
        DispatchQueue.main.async { AppleMenu.shared.openReplacingSystemMenu() }
    }
}
