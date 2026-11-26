// The editor window: opened from "Settings…" (the leaf) in the Apple menu (or by opening Orchard again).

import ApplicationServices
import Cocoa
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

final class EditorWindow {
    static let shared = EditorWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Apple Menu"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 900, height: 560)
            w.contentView = NSHostingView(rootView: EditorView(store: .shared, prefs: .shared))
            w.center()
            w.setFrameAutosaveName("OrchardEditor")
            window = w
            // Click into any other app and the window goes away, like a popover.
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.window?.orderOut(nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Root

struct EditorView: View {
    @ObservedObject var store: ItemStore
    @ObservedObject var prefs: Prefs
    @State private var selection: UUID?
    @State private var trusted = AXIsProcessTrusted()
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(store: store, prefs: prefs, selection: $selection)
                .frame(width: 280)
            Divider()
            VStack(spacing: 0) {
                if prefs.showPermissions { PermissionsView(prefs: prefs) }
                else if !trusted { PermissionBanner() }
                if prefs.showPermissions { EmptyView() } else if let i = store.items.firstIndex(where: { $0.id == selection }) {
                    ItemDetail(item: $store.items[i], onDelete: { delete(store.items[i].id) })
                        .id(store.items[i].id)
                } else {
                    EmptyDetail(add: add)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PreviewPane(store: store, prefs: prefs, selection: $selection)
                .frame(width: 300)
        }
        .frame(minWidth: 900, minHeight: 560)
        .onReceive(tick) { _ in trusted = AXIsProcessTrusted() }
        .onAppear { if selection == nil { selection = store.items.first(where: { $0.kind != .divider })?.id } }
    }

    private func add(_ kind: ItemKind) {
        let item = Sidebar.newItem(kind)
        store.items.append(item)
        selection = item.id
    }

    private func delete(_ id: UUID) {
        guard let i = store.items.firstIndex(where: { $0.id == id }) else { return }
        store.items.remove(at: i)
        selection = store.items.indices.contains(i) ? store.items[i].id : store.items.last?.id
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var store: ItemStore
    @ObservedObject var prefs: Prefs
    @Binding var selection: UUID?
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Menu").font(.system(size: 20, weight: .semibold))
                    Text(prefs.enabled ? "\(store.items.filter { $0.kind != .divider }.count) items added" : "Your items are off")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $prefs.enabled).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .help("Show your items in the Apple menu")
                Button { showSettings.toggle() } label: { Image(systemName: "gearshape").font(.system(size: 14)) }
                    .buttonStyle(.borderless)
                    .help("Orchard settings")
                    .popover(isPresented: $showSettings, arrowEdge: .bottom) { OrchardSettings(prefs: prefs) }
            }
            .padding(.horizontal, 18)
            .padding(.top, 38)
            .padding(.bottom, 12)

            List(selection: $selection) {
                ForEach(store.items) { item in
                    SidebarRow(item: item).tag(item.id)
                }
                .onMove { store.items.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            HStack(spacing: 6) {
                Menu {
                    ForEach(ItemKind.allCases) { k in
                        Button { add(k) } label: { Label(k == .divider ? "Divider" : "\(k.label)…", systemImage: k.symbol) }
                        if k == .command { Divider() }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Text("Drag to reorder").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
        }
        .background(.ultraThinMaterial)
    }

    private func add(_ k: ItemKind) {
        var item = Self.newItem(k)
        if k == .app, let url = Chooser.app() {
            item.value = url.path
            item.title = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        } else if k == .file, let url = Chooser.file() {
            item.value = (url.path as NSString).abbreviatingWithTildeInPath
            item.title = FileManager.default.displayName(atPath: url.path)
        } else if k == .app || k == .file {
            return // cancelled
        }
        store.items.append(item)
        selection = item.id
    }

    static func newItem(_ k: ItemKind) -> CustomItem {
        switch k {
        case .app: CustomItem(title: "", kind: .app, value: "")
        case .file: CustomItem(title: "", kind: .file, value: "")
        case .website: CustomItem(title: "", kind: .website, value: "")
        case .shortcut: CustomItem(title: "New Shortcut", kind: .shortcut, value: "")
        case .command: CustomItem(title: "New Command", kind: .command, value: "")
        case .divider: CustomItem(title: "", kind: .divider, value: "")
        }
    }
}

struct SidebarRow: View {
    let item: CustomItem
    var body: some View {
        if item.kind == .divider {
            HStack(spacing: 8) {
                Rectangle().fill(.quaternary).frame(height: 1)
                Text("Divider").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.tertiary)
                Rectangle().fill(.quaternary).frame(height: 1)
            }
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 10) {
                ItemIcon(item: item, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title.isEmpty ? "Untitled" : item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(item.kind == .app ? "App" : item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 3)
        }
    }
}

struct ItemIcon: View {
    let item: CustomItem
    var size: CGFloat
    var body: some View {
        if item.kind == .website, item.symbol == nil, let fav = WebMeta.icon(for: item.value) {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(.white)
                .frame(width: size, height: size)
                .overlay(Image(nsImage: fav).resizable().interpolation(.high).padding(size * 0.16))
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(.black.opacity(0.08)))
        } else if let img = item.icon(size: size * 2), item.symbol == nil, item.kind == .app || item.kind == .file || item.kind == .shortcut,
           !(img.isTemplate) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tint.gradient)
                .frame(width: size, height: size)
                .overlay(Image(systemName: item.symbol ?? item.kind.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white))
        }
    }

    private var tint: Color {
        switch item.kind {
        case .website: .blue
        case .shortcut: .pink
        case .command: Color(white: 0.25)
        case .file: .cyan
        case .app: .indigo
        case .divider: .gray
        }
    }
}

// MARK: - Orchard settings

struct OrchardSettings: View {
    @ObservedObject var prefs: Prefs
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Orchard").font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Icons beside my items", isOn: $prefs.showIcons)
                Toggle("Icons beside Apple's items", isOn: $prefs.systemIcons)
                Toggle("Also open when moving over from another menu", isOn: $prefs.takeOverHover)
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            log("login item: \(error)")
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            Button("Permissions…") { prefs.showPermissions = true }
            Divider()
            HStack {
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Quit Orchard") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(18)
        .frame(width: 330)
    }
}

// MARK: - Detail

struct ItemDetail: View {
    @Binding var item: CustomItem
    var onDelete: () -> Void
    @State private var shortcuts: [String] = []
    @State private var loadingShortcuts = false
    @State private var useSymbol = false
    @FocusState private var focus: Field?
    enum Field { case name, address, command, symbol }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if item.kind == .divider {
                    Card(title: "Divider") {
                        Text("Draws a separator line between your items in the Apple menu.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Card(title: "Name") { nameField }
                    Card(title: actionTitle) { actionControls }
                    Card(title: "Icon") { iconControls }
                }
                HStack {
                    if item.kind != .divider {
                        Button { ItemStore.shared.run(item) } label: { Label("Try It", systemImage: "play.fill") }
                            .controlSize(.large)
                            .disabled(item.value.isEmpty)
                    }
                    Spacer()
                    Button(role: .destructive, action: onDelete) { Label("Remove", systemImage: "trash") }
                        .controlSize(.large)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 28)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            // Clicking any empty space finishes editing, like clicking off a field anywhere else on the Mac.
            .background(Color.clear.contentShape(Rectangle()).onTapGesture { endEditing() })
        }
        .onExitCommand { endEditing() }
        .onAppear {
            useSymbol = item.symbol != nil
            if item.kind == .website && item.value.isEmpty { focus = .address }
        }
        .onChange(of: focus) { f in
            if f != .address, item.kind == .website { ItemStore.shared.fetchWebsite(item.id) }
        }
    }

    private func endEditing() {
        focus = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name", text: $item.title, prompt: Text(namePrompt))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focus, equals: .name)
                .onSubmit { endEditing() }
            Text(nameHint).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private var namePrompt: String {
        item.kind == .website ? "Filled in from the website" : "What it's called in the menu"
    }

    private var nameHint: String {
        switch item.kind {
        case .website where item.autoTitle != nil && item.title == item.autoTitle: "Taken from the website. Type your own to change it."
        case .website: "Leave it empty to use the website's own name."
        default: "Press Return when you're done."
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            ItemIcon(item: item, size: 60)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.kind == .divider ? "Divider" : item.title.isEmpty ? "Untitled" : item.title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(item.title.isEmpty && item.kind != .divider ? .secondary : .primary)
                    .lineLimit(1)
                Text(item.kind.label).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }

    private var actionTitle: String {
        switch item.kind {
        case .app: "Opens"
        case .file: "Opens"
        case .website: "Goes to"
        case .shortcut: "Runs shortcut"
        case .command: "Runs command"
        case .divider: ""
        }
    }

    @ViewBuilder private var actionControls: some View {
        switch item.kind {
        case .app:
            ChoiceRow(label: item.appURL.map { FileManager.default.displayName(atPath: $0.path) } ?? "No app chosen",
                      detail: item.appURL?.deletingLastPathComponent().path,
                      icon: item.appURL.map { NSWorkspace.shared.icon(forFile: $0.path) },
                      button: "Choose App…") {
                if let u = Chooser.app() {
                    let name = FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
                    if item.title.isEmpty || item.title == item.appURL.map({ FileManager.default.displayName(atPath: $0.path)
                        .replacingOccurrences(of: ".app", with: "") }) { item.title = name }
                    item.value = u.path
                }
            }
        case .file:
            ChoiceRow(label: item.fileURL.map { FileManager.default.displayName(atPath: $0.path) } ?? "Nothing chosen",
                      detail: item.fileURL.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath },
                      icon: item.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) },
                      button: "Choose…") {
                if let u = Chooser.file() {
                    if item.title.isEmpty { item.title = FileManager.default.displayName(atPath: u.path) }
                    item.value = (u.path as NSString).abbreviatingWithTildeInPath
                }
            }
        case .website:
            TextField("Address", text: $item.value, prompt: Text("apple.com"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focus, equals: .address)
                .onSubmit { endEditing() }
            Text("Press Return to save. Orchard fetches the site's name and icon, and it opens in your default browser.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        case .shortcut:
            HStack {
                Picker("", selection: $item.value) {
                    Text("Choose a shortcut").tag("")
                    ForEach(allShortcuts, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .controlSize(.large)
                if loadingShortcuts { ProgressView().controlSize(.small) }
                Button { reloadShortcuts() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Reload your shortcuts")
            }
            Button("Open Shortcuts") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app")) }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .onAppear { if shortcuts.isEmpty { reloadShortcuts() } }
        case .command:
            TextEditor(text: $item.value)
                .focused($focus, equals: .command)
                .font(.system(size: 12.5, design: .monospaced))
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            Text("Runs in zsh, in the background. Click outside the box or press Esc when you're done.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        case .divider:
            EmptyView()
        }
    }

    private var allShortcuts: [String] {
        item.value.isEmpty || shortcuts.contains(item.value) ? shortcuts : [item.value] + shortcuts
    }

    private func reloadShortcuts() {
        loadingShortcuts = true
        ItemStore.loadShortcuts { names in
            shortcuts = names
            loadingShortcuts = false
        }
    }

    @ViewBuilder private var iconControls: some View {
        Picker("", selection: $useSymbol) {
            Text(item.kind == .app || item.kind == .file ? "Its Own Icon" : "Automatic").tag(false)
            Text("Symbol").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .onChange(of: useSymbol) { on in item.symbol = on ? (item.symbol ?? item.kind.symbol) : nil }
        if useSymbol {
            SymbolGrid(selection: Binding(get: { item.symbol ?? "" }, set: { item.symbol = $0 }))
        }
    }
}

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(0.4)
            VStack(alignment: .leading, spacing: 10) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.quaternary.opacity(0.6)))
        }
    }
}

struct ChoiceRow: View {
    let label: String
    let detail: String?
    let icon: NSImage?
    let button: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 36, height: 36)
            } else {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(width: 36, height: 36)
                    .overlay(Image(systemName: "questionmark").foregroundStyle(.secondary))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer()
            Button(button, action: action).controlSize(.large)
        }
    }
}

struct SymbolGrid: View {
    @Binding var selection: String
    static let symbols = ["star.fill", "heart.fill", "bolt.fill", "flame.fill", "leaf.fill", "sparkles", "wand.and.stars", "house.fill",
                          "folder.fill", "doc.fill", "tray.full.fill", "archivebox.fill", "terminal.fill", "chevron.left.forwardslash.chevron.right",
                          "hammer.fill", "wrench.and.screwdriver.fill", "gearshape.fill", "paintbrush.fill", "pencil", "camera.fill",
                          "photo.fill", "music.note", "headphones", "gamecontroller.fill", "globe", "link", "envelope.fill", "message.fill",
                          "calendar", "clock.fill", "timer", "lock.fill", "key.fill", "cloud.fill", "moon.fill", "sun.max.fill",
                          "power", "trash.fill", "magnifyingglass", "bookmark.fill", "cart.fill", "airplane"]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 10), spacing: 6) {
                ForEach(Self.symbols, id: \.self) { s in
                    Button { selection = s } label: {
                        Image(systemName: s)
                            .font(.system(size: 14))
                            .frame(width: 34, height: 34)
                            .background(selection == s ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(selection == s ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(s)
                }
            }
            HStack {
                Text("Any SF Symbol:").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("e.g. figure.walk", text: $selection).textFieldStyle(.roundedBorder).frame(width: 200)
            }
        }
    }
}

struct EmptyDetail: View {
    var add: (ItemKind) -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "apple.logo").font(.system(size: 44)).foregroundStyle(.tertiary)
            Text("Add something to your Apple menu").font(.system(size: 17, weight: .semibold))
            Text("Apps, files and folders, websites, Shortcuts or commands,\none click away from anywhere.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack {
                ForEach([ItemKind.app, .website, .shortcut], id: \.self) { k in
                    Button { add(k) } label: { Label(k.label, systemImage: k.symbol) }.controlSize(.large)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PermissionsView: View {
    @ObservedObject var prefs: Prefs
    @State private var trusted = AXIsProcessTrusted()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Permissions").font(.title2.bold())
                Spacer()
                Button("Done") { prefs.showPermissions = false }
            }
            Toggle("Show permission warning in Apple menu", isOn: $prefs.showPermissionWarning)
                .toggleStyle(.switch)
            Divider()
            HStack {
                VStack(alignment: .leading) {
                    Text("Accessibility").font(.headline)
                    Text("Lets Orchard read and customize the Apple menu.").foregroundStyle(.secondary)
                }
                Spacer()
                Label(trusted ? "Granted" : "Not granted", systemImage: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(trusted ? .green : .orange)
            }
            Button("Grant Accessibility Access") {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }.disabled(trusted)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(tick) { _ in trusted = AXIsProcessTrusted() }
    }
}

struct PermissionBanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Orchard needs Accessibility access").font(.system(size: 13, weight: .semibold))
                Text("It's how Orchard notices clicks on the Apple logo and reads the menu.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
        .padding(14)
        .background(.orange.opacity(0.1))
    }
}

// MARK: - Preview

struct PreviewPane: View {
    @ObservedObject var store: ItemStore
    @ObservedObject var prefs: Prefs
    @Binding var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PREVIEW").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(0.4)
            Picker("", selection: $prefs.placement) {
                Text("Top").tag("top")
                Text("Middle").tag("belowAppStore")
                Text("Bottom").tag("bottom")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            ScrollView {
                MockMenu(rows: rows, selection: $selection)
            }
            Text("Hold ⌘ while clicking the Apple logo to open the normal menu.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 40)
        .padding(.bottom, 16)
        .background(.ultraThinMaterial)
    }

    enum Row: Hashable {
        case system(String, String)
        case mine(CustomItem)
        case edit
        case separator
    }

    private var rows: [Row] {
        let top: [Row] = [.system("About This Mac", "laptopcomputer")]
        let settings: [Row] = [.system("System Settings…", "gear"), .system("App Store", "bag")]
        let rest: [[Row]] = [[.system("Recent Items", "clock")], [.system("Force Quit…", "xmark.circle")],
                             [.system("Sleep", "moon"), .system("Restart…", "arrowtriangle.backward"), .system("Shut Down…", "power")],
                             [.system("Lock Screen", "lock"), .system("Log Out…", "person.crop.circle")]]
        var mine: [Row] = []
        if prefs.enabled {
            for it in store.items {
                if it.kind == .divider {
                    if let last = mine.last, last != .separator { mine.append(.separator) }
                } else {
                    mine.append(.mine(it))
                }
            }
            if mine.last == .separator { mine.removeLast() }
        }
        mine.append(.edit)
        var groups: [[Row]] = [top, settings] + rest
        switch prefs.placement {
        case "top": groups.insert(mine, at: 0)
        case "bottom": groups.append(mine)
        default: groups.insert(mine, at: 2)
        }
        return Array(groups.map { $0 + [.separator] }.joined().dropLast())
    }
}

struct MockMenu: View {
    let rows: [PreviewPane.Row]
    @Binding var selection: UUID?
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .separator:
                    Rectangle().fill(.primary.opacity(0.1)).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 4)
                case let .system(title, symbol):
                    line(prefs.systemIcons ? Image(systemName: symbol) : nil, title, mine: false, selected: false)
                case let .mine(item):
                    line(prefs.showIcons ? Image(nsImage: item.icon(size: 16) ?? NSImage()) : nil, item.title.isEmpty ? item.subtitle : item.title,
                         mine: true, selected: item.id == selection)
                        .onTapGesture { selection = item.id }
                case .edit:
                    line(prefs.showIcons ? Image(systemName: "leaf") : nil, "Settings…", mine: true, selected: false)
                }
            }
        }
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
        .padding(.vertical, 4)
    }

    private func line(_ icon: Image?, _ title: String, mine: Bool, selected: Bool) -> some View {
        HStack(spacing: 8) {
            if let icon {
                icon.resizable().scaledToFit().frame(width: 14, height: 14).foregroundStyle(selected ? .white : .primary)
            }
            Text(title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(selected ? Color.accentColor : mine ? Color.accentColor.opacity(0.1) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
    }
}

// MARK: - Choosers

enum Chooser {
    static func app() -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.prompt = "Add"
        p.message = "Choose an app to add to the Apple menu"
        NSApp.activate(ignoringOtherApps: true)
        return p.runModal() == .OK ? p.url : nil
    }

    static func file() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Add"
        p.message = "Choose a file or folder to add to the Apple menu"
        NSApp.activate(ignoringOtherApps: true)
        return p.runModal() == .OK ? p.url : nil
    }
}
