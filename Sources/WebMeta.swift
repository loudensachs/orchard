// Website items: fetch the site's name and icon from the site itself (no third-party favicon
// service), cache the icon under ~/Library/Application Support/Orchard/Icons.

import Cocoa

enum WebMeta {
    static let dir = ItemStore.dir.appendingPathComponent("Icons", isDirectory: true)
    private static var memory: [String: NSImage] = [:]
    private static var inFlight: Set<String> = []

    static func url(_ value: String) -> URL? {
        var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), u.host != nil else { return nil }
        return u
    }

    static func host(_ value: String) -> String? {
        url(value)?.host?.lowercased().replacingOccurrences(of: "www.", with: "")
    }

    private static func file(_ host: String) -> URL { dir.appendingPathComponent("\(host).png") }

    /// The cached icon for a website value, if it has been fetched.
    static func icon(for value: String) -> NSImage? {
        guard let h = host(value) else { return nil }
        if let m = memory[h] { return m }
        guard let img = NSImage(contentsOf: file(h)) else { return nil }
        memory[h] = img
        return img
    }

    /// Fetches the page, reads its name, and downloads its best icon. `done(name)` runs on the main thread.
    static func fetch(_ value: String, done: @escaping (_ name: String?) -> Void) {
        guard let page = url(value), let h = host(value), !inFlight.contains(h) else { done(nil); return }
        inFlight.insert(h)
        var req = URLRequest(url: page, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let base = resp?.url ?? page
            let html = data.flatMap { String(data: $0.prefix(400_000), encoding: .utf8) ?? String(data: $0.prefix(400_000), encoding: .isoLatin1) } ?? ""
            let name = siteName(html)
            var candidates = iconLinks(html, base: base)
            for path in ["/apple-touch-icon.png", "/favicon.ico"] {
                if let u = URL(string: path, relativeTo: base)?.absoluteURL { candidates.append(u) }
            }
            downloadFirst(candidates) { img in
                if let img, let png = pngData(img) {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? png.write(to: file(h))
                }
                DispatchQueue.main.async {
                    if let img { memory[h] = img }
                    inFlight.remove(h)
                    log("website \(h): name \(name ?? "none"), icon \(img == nil ? "none" : "saved")")
                    ItemStore.shared.iconsChanged()
                    done(name)
                }
            }
        }.resume()
    }

    // MARK: Parsing

    private static func siteName(_ html: String) -> String? {
        if let og = meta(html, "og:site_name"), !og.isEmpty { return og }
        guard let r = html.range(of: "<title[^>]*>([\\s\\S]*?)</title>", options: [.regularExpression, .caseInsensitive]) else { return nil }
        var t = String(html[r])
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = decode(t).trimmingCharacters(in: .whitespacesAndNewlines)
        // "Page – Site" style titles: keep the shorter, site-like part when the title is long
        if t.count > 32 {
            for sep in [" | ", " – ", " — ", " - ", " · "] where t.contains(sep) {
                let parts = t.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }
                if let shortest = parts.filter({ !$0.isEmpty }).min(by: { $0.count < $1.count }) { return shortest }
            }
        }
        return t.isEmpty ? nil : t
    }

    private static func meta(_ html: String, _ property: String) -> String? {
        for tag in matches(html, "<meta\\b[^>]*>") where tag.lowercased().contains("\"\(property)\"") || tag.lowercased().contains("'\(property)'") {
            if let c = attr(tag, "content") { return decode(c).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// <link rel=...icon...> hrefs, best first: apple-touch-icon, then the largest declared size.
    private static func iconLinks(_ html: String, base: URL) -> [URL] {
        var found: [(URL, Int)] = []
        for tag in matches(html, "<link\\b[^>]*>") {
            guard let rel = attr(tag, "rel")?.lowercased(), rel.contains("icon"), let href = attr(tag, "href"),
                  let u = URL(string: decode(href), relativeTo: base)?.absoluteURL else { continue }
            var score = rel.contains("apple-touch-icon") ? 1000 : 0
            if let sizes = attr(tag, "sizes"), let n = Int(sizes.split(separator: "x").first ?? "") { score += min(n, 512) }
            if u.pathExtension.lowercased() == "svg" { score -= 2000 } // NSImage can't always render site SVGs well at 16pt
            found.append((u, score))
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func matches(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    private static func attr(_ tag: String, _ name: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for i in 2...4 { if let r = Range(m.range(at: i), in: tag) { return String(tag[r]) } }
        return nil
    }

    private static func decode(_ s: String) -> String {
        var t = s
        for (k, v) in ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ",
                       "&ndash;": "–", "&mdash;": "—", "&middot;": "·"] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t
    }

    // MARK: Downloading

    private static func downloadFirst(_ urls: [URL], _ done: @escaping (NSImage?) -> Void) {
        guard let u = urls.first else { done(nil); return }
        URLSession.shared.dataTask(with: URLRequest(url: u, timeoutInterval: 6)) { data, resp, _ in
            if let data, (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400, let img = NSImage(data: data),
               img.size.width >= 8 {
                done(img)
            } else {
                downloadFirst(Array(urls.dropFirst()), done)
            }
        }.resume()
    }

    private static func pngData(_ img: NSImage) -> Data? {
        let side: CGFloat = 64
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
