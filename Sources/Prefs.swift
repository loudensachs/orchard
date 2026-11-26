// Settings and the items you add to the Apple menu (saved to items.json).

import Cocoa
import Combine
import UniformTypeIdentifiers

private let d = UserDefaults.standard

final class Prefs: ObservableObject {
    static let shared = Prefs()
    @Published var enabled = d.object(forKey: "appleMenu") as? Bool ?? true { didSet { d.set(enabled, forKey: "appleMenu") } }
    /// top | belowAppStore | bottom
    @Published var placement = d.string(forKey: "placement") ?? "belowAppStore" { didSet { d.set(placement, forKey: "placement") } }
    /// Icons beside your own items.
    @Published var showIcons = d.object(forKey: "showIcons") as? Bool ?? true { didSet { d.set(showIcons, forKey: "showIcons") } }
    /// Icons beside Apple's items. Off by default: the real macOS menu doesn't have them.
    @Published var systemIcons = d.object(forKey: "systemIcons") as? Bool ?? false { didSet { d.set(systemIcons, forKey: "systemIcons") } }
    /// Replace the real menu when it opens without a click (hovering over from File, keyboard, ...).
    @Published var takeOverHover = d.object(forKey: "takeOverHover") as? Bool ?? true { didSet { d.set(takeOverHover, forKey: "takeOverHover") } }
    @Published var showPermissionWarning = d.object(forKey: "showPermissionWarning") as? Bool ?? true { didSet { d.set(showPermissionWarning, forKey: "showPermissionWarning") } }
    @Published var showPermissions = false
    private var rebuild: AnyCancellable?
    init() {
        // Any setting change (icons, placement, on/off) rebuilds the ready-made menu.
        rebuild = objectWillChange.sink { DispatchQueue.main.async { AppleMenu.shared.rebuildReadyMenu() } }
    }

    var onboarded: Bool {
        get { d.bool(forKey: "onboarded") }
        set { d.set(newValue, forKey: "onboarded") }
    }
}

// MARK: Items

enum ItemKind: String, Codable, CaseIterable, Identifiable {
    case app, file = "open", website = "url", shortcut, command = "shell", divider
    var id: String { rawValue }
    var label: String {
        switch self {
        case .app: "App"
        case .file: "File or Folder"
        case .website: "Website"
        case .shortcut: "Shortcut"
        case .command: "Command"
        case .divider: "Divider"
        }
    }
    var symbol: String {
        switch self {
        case .app: "app.dashed"
        case .file: "folder"
        case .website: "globe"
        case .shortcut: "square.stack.3d.up"
        case .command: "terminal"
        case .divider: "minus"
        }
    }
}

struct CustomItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var kind: ItemKind
    var value: String
    /// SF Symbol to show instead of the automatic icon (app/file icon, or the kind's symbol).
    var symbol: String?
    /// The name Orchard filled in from the website, so a later address change can update it
    /// without overwriting a name the user typed.
    var autoTitle: String?

    enum CodingKeys: String, CodingKey { case title, kind, value, symbol }

    init(title: String, kind: ItemKind, value: String, symbol: String? = nil) {
        self.title = title; self.kind = kind; self.value = value; self.symbol = symbol
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        kind = (try? c.decode(ItemKind.self, forKey: .kind)) ?? .app
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        let s = try c.decodeIfPresent(String.self, forKey: .symbol)
        // older files stored the default symbols explicitly; let apps show their real icon
        symbol = (kind == .app || kind == .file) && ["waveform.path.ecg", "apple.terminal", "arrow.down.circle", "star"].contains(s ?? "") ? nil : s
    }

    /// Path of an app item: a full path, or a bare name looked up the way `open -a` would.
    var appURL: URL? {
        guard kind == .app, !value.isEmpty else { return nil }
        if value.hasPrefix("/") { return URL(fileURLWithPath: value) }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"] {
            let u = URL(fileURLWithPath: "\(dir)/\(value).app")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: value)
    }

    var fileURL: URL? {
        guard kind == .file, !value.isEmpty else { return nil }
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    }

    /// The icon shown in the menu and the editor.
    func icon(size: CGFloat = 16) -> NSImage? {
        if let symbol, !symbol.isEmpty, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            return img.withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .regular))
        }
        if kind == .website, let fav = WebMeta.icon(for: value), let copy = fav.copy() as? NSImage {
            copy.size = NSSize(width: size, height: size)
            return copy
        }
        var file: URL?
        switch kind {
        case .app: file = appURL
        case .file: file = fileURL
        case .shortcut: file = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        default: break
        }
        if let file, FileManager.default.fileExists(atPath: file.path) {
            let img = NSWorkspace.shared.icon(forFile: file.path)
            img.size = NSSize(width: size, height: size)
            return img
        }
        return NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .regular))
    }

    var subtitle: String {
        switch kind {
        case .app: appURL.map { FileManager.default.displayName(atPath: $0.path) } ?? (value.isEmpty ? "No app chosen" : value)
        case .file: value.isEmpty ? "No file chosen" : (value as NSString).abbreviatingWithTildeInPath
        case .website: value.isEmpty ? "No address" : value.replacingOccurrences(of: "https://", with: "")
        case .shortcut: value.isEmpty ? "No shortcut chosen" : "Runs “\(value)”"
        case .command: value.isEmpty ? "No command" : value
        case .divider: "Separator line"
        }
    }
}

final class ItemStore: ObservableObject {
    static let shared = ItemStore()
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Orchard")
    static let url = dir.appendingPathComponent("items.json")

    @Published var items: [CustomItem] = [] { didSet { if loaded { scheduleSave() } } }
    /// Bumped when a website icon arrives, so views showing icons redraw.
    @Published var iconVersion = 0

    func iconsChanged() {
        iconVersion += 1
        AppleMenu.shared.rebuildReadyMenu()
    }

    /// Fetches a website item's icon and, if the user hasn't named it, its name.
    func fetchWebsite(_ id: UUID) {
        guard let it = items.first(where: { $0.id == id }), it.kind == .website, !it.value.isEmpty else { return }
        let value = it.value
        WebMeta.fetch(value) { [weak self] name in
            guard let self, let name, let i = self.items.firstIndex(where: { $0.id == id }), self.items[i].value == value,
                  self.items[i].title.isEmpty || self.items[i].autoTitle == self.items[i].title else { return }
            self.items[i].title = name
            self.items[i].autoTitle = name
        }
    }
    private var loaded = false
    private var saveWork: DispatchWorkItem?

    init() {
        if let data = try? Data(contentsOf: Self.url), let decoded = try? JSONDecoder().decode([CustomItem].self, from: data) {
            items = decoded
        } else {
            items = [
                CustomItem(title: "Activity Monitor", kind: .app, value: "/System/Applications/Utilities/Activity Monitor.app"),
                CustomItem(title: "Downloads", kind: .file, value: "~/Downloads"),
            ]
        }
        loaded = true
        save()
        for it in items where it.kind == .website && WebMeta.icon(for: it.value) == nil { fetchWebsite(it.id) }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    func save() {
        DispatchQueue.main.async { AppleMenu.shared.rebuildReadyMenu() }
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? enc.encode(items).write(to: Self.url)
    }

    func run(_ c: CustomItem) {
        log("run \"\(c.title)\" (\(c.kind.rawValue))")
        switch c.kind {
        case .app:
            if let u = c.appURL {
                NSWorkspace.shared.openApplication(at: u, configuration: .init())
            } else {
                Self.process("/usr/bin/open", ["-a", c.value])
            }
        case .file:
            if let u = c.fileURL { NSWorkspace.shared.open(u) }
        case .website:
            var s = c.value.trimmingCharacters(in: .whitespaces)
            if !s.contains("://") { s = "https://" + s }
            if let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .shortcut:
            Self.process("/usr/bin/shortcuts", ["run", c.value])
        case .command:
            Self.process("/bin/zsh", ["-lc", c.value])
        case .divider:
            break
        }
    }

    static func process(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do { try p.run() } catch { log("couldn't run \(path): \(error)") }
    }

    /// The user's Shortcuts, from the `shortcuts` command-line tool.
    static func loadShortcuts(_ done: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["list"]
            let pipe = Pipe()
            p.standardOutput = pipe
            try? p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let names = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.isEmpty }.sorted()
            DispatchQueue.main.async { done(names) }
        }
    }
}
