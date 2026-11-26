// A picture of Orchard's own menu, shown for the frame or two between the pointer reaching the
// Apple logo and the real menu appearing. macOS closes the app's menu the instant ours starts to
// open, but ours takes a moment to draw; without this there is a visible blank frame.
//
// The picture is taken from Orchard's own menu window the last time it was open (drawing our own
// views needs no Screen Recording permission), over a matching blurred background.

import Cocoa

final class MenuStandIn {
    static let shared = MenuStandIn()
    private var image: NSImage?
    private var frame: NSRect = .zero
    private var window: NSWindow?
    private var imageView: NSImageView?
    private(set) var isShowing = false

    var hasImage: Bool { image != nil }

    func invalidate() { image = nil }

    /// Renders the open menu window's contents into an image.
    func capture(_ menuWindow: NSWindow) {
        guard let view = menuWindow.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let img = NSImage(size: view.bounds.size)
        img.addRepresentation(rep)
        image = img
        frame = menuWindow.frame
        log("stand-in: captured the menu (\(Int(frame.width))x\(Int(frame.height)), window class \(menuWindow.className))")
        if let dir = ProcessInfo.processInfo.environment["ORCHARD_DEBUG_DUMP"], let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("standin.png"))
        }
    }

    func show() {
        guard let image, frame != .zero else { return }
        if window == nil {
            let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.ignoresMouseEvents = true
            w.animationBehavior = .none // no zoom-in: it must appear exactly in place, at once
            w.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let iv = NSImageView()
            iv.imageScaling = .scaleAxesIndependently
            iv.autoresizingMask = [.width, .height]
            if #available(macOS 26.0, *) {
                // The same Liquid Glass material real menus are made of
                let glass = NSGlassEffectView()
                glass.cornerRadius = 13
                glass.contentView = iv
                w.contentView = glass
            } else {
                let blur = NSVisualEffectView()
                blur.material = .menu
                blur.blendingMode = .behindWindow
                blur.state = .active
                blur.wantsLayer = true
                blur.layer?.cornerRadius = 13
                blur.layer?.cornerCurve = .continuous
                blur.layer?.masksToBounds = true
                blur.addSubview(iv)
                w.contentView = blur
            }
            window = w
            imageView = iv
        }
        guard let w = window else { return }
        w.setFrame(frame, display: false)
        imageView?.frame = w.contentView?.bounds ?? .zero
        imageView?.image = image
        w.orderFrontRegardless()
        isShowing = true
    }

    func hide() {
        guard isShowing else { return }
        isShowing = false
        window?.orderOut(nil)
    }
}
