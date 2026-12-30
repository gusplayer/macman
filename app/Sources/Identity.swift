import AppKit
import SwiftUI

// How an AI account is shown everywhere: a human name (the organization, not the config folder),
// a stable color, the company logo (from the company's own website, cached), and the provider.

let freeMailDomains: Set<String> = ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com",
                                    "icloud.com", "me.com", "yahoo.com", "proton.me", "protonmail.com"]

let accountPalette: [Color] = [
    Color(red: 0.36, green: 0.55, blue: 0.98),   // blue
    Color(red: 0.96, green: 0.55, blue: 0.20),   // orange
    Color(red: 0.70, green: 0.40, blue: 0.95),   // violet
    Color(red: 0.18, green: 0.75, blue: 0.66),   // teal
    Color(red: 0.95, green: 0.38, blue: 0.55),   // pink
    Color(red: 0.55, green: 0.75, blue: 0.25),   // green
]

struct AccountIdentity {
    let key: String            // config folder name: personal (~/.claude), work (~/.claude-work), codex…
    let name: String           // what people read: the organization ("Acme Inc"), or the folder name, or ChatGPT
    let email: String?
    let plan: String?
    let domain: String?        // company domain for the logo (nil for gmail & co.)
    let color: Color
    let isCodex: Bool

    init(key: String, info: AccountLimit?) {
        self.key = key
        isCodex = AccountsStore.isCodex(key)
        email = info?.email
        plan = info?.subscriptionType?.capitalized
        let org = info?.orgName ?? ""
        if isCodex {
            name = key == "codex" ? "ChatGPT" : "ChatGPT · " + key.dropFirst("codex-".count)
        } else if !org.isEmpty && !org.hasSuffix("'s Organization") {
            name = org
        } else {
            name = key == "personal" ? L("Personal") : key.capitalized
        }
        let d = email?.split(separator: "@").last.map(String.init)?.lowercased()
        domain = isCodex ? nil : (d.flatMap { freeMailDomains.contains($0) ? nil : $0 })
        // stable color per account (djb2 hash of the key), ChatGPT in its own green
        var h: UInt64 = 5381
        for b in key.utf8 { h = (h &* 33) &+ UInt64(b) }
        color = isCodex ? Color(red: 0.06, green: 0.64, blue: 0.50) : accountPalette[Int(h % UInt64(accountPalette.count))]
    }

    var initials: String {
        let words = name.split(separator: " ").prefix(2)
        return words.map { String($0.prefix(1)) }.joined().uppercased()
    }
}

extension Store {
    func identity(_ key: String) -> AccountIdentity {
        AccountIdentity(key: key, info: full?.agents.limits?.accounts?[key])
    }
}

/// Company logo, downloaded once from the company's own site (apple-touch-icon, then favicon)
/// and cached in Application Support. Falls back to colored initials.
@MainActor
final class LogoCache: ObservableObject {
    static let shared = LogoCache()
    @Published private(set) var images: [String: NSImage] = [:]
    private var requested: Set<String> = []
    /// Off in Settings: nothing is asked to those sites, and the initials are used.
    nonisolated static let key = "companyLogos"
    private let dir = NSHomeDirectory() + "/Library/Application Support/mac-care/logos"

    func image(for domain: String) -> NSImage? {
        if let img = images[domain] { return img }
        let file = dir + "/" + domain + ".img"   // original bytes (png, ico or svg; svg stays sharp)
        if let data = FileManager.default.contents(atPath: file), let img = NSImage(data: data) {
            images[domain] = img
            return img
        }
        if !requested.contains(domain), UserDefaults.standard.object(forKey: LogoCache.key) as? Bool ?? true {
            requested.insert(domain)
            Task { await fetch(domain, to: file) }
        }
        return nil
    }

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// At most `limit` bytes, and only over https (the page of the site chooses the address). Past the
    /// limit: nothing, or what arrived so far with `partial`.
    private func get(_ url: URL, limit: Int, partial: Bool = false) async -> Data? {
        guard url.scheme == "https" else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(LogoCache.userAgent, forHTTPHeaderField: "User-Agent")   // many sites 403 non-browsers
        guard let (bytes, resp) = try? await URLSession.shared.bytes(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200, partial || resp.expectedContentLength <= Int64(limit) else { return nil }
        return try? await LogoCache.read(bytes, limit: limit, partial: partial)
    }

    nonisolated static func read<S: AsyncSequence>(_ bytes: S, limit: Int, partial: Bool) async throws -> Data? where S.Element == UInt8 {
        var data = Data()
        for try await b in bytes {
            if data.count == limit { return partial ? data : nil }
            data.append(b)
        }
        return data
    }

    /// Icons the home page declares (<link rel="apple-touch-icon"|"icon" href=…>), best first.
    private func declaredIcons(_ domain: String) async -> [URL] {
        guard let base = URL(string: "https://" + domain + "/"), let data = await get(base, limit: 512 << 10, partial: true),
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        var touch: [URL] = [], icons: [URL] = []
        let tag = try! NSRegularExpression(pattern: "<link[^>]+>", options: .caseInsensitive)
        let href = try! NSRegularExpression(pattern: "href=[\"']([^\"']+)", options: .caseInsensitive)
        for m in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let t = String(html[Range(m.range, in: html)!])
            let lower = t.lowercased()
            guard lower.contains("icon"), let h = href.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let url = URL(string: String(t[Range(h.range(at: 1), in: t)!]), relativeTo: base)?.absoluteURL else { continue }
            if lower.contains("apple-touch-icon") { touch.append(url) } else { icons.append(url) }
        }
        return touch + icons.reversed()   // larger sizes are usually declared last
    }

    private func fetch(_ domain: String, to file: String) async {
        var candidates = await declaredIcons(domain)
        candidates += ["/apple-touch-icon.png", "/favicon.ico"].compactMap { URL(string: "https://" + domain + $0) }
        for url in candidates {
            guard let data = await get(url, limit: 2 << 20), let img = NSImage(data: data), img.size.width >= 16 || url.pathExtension == "svg" else { continue }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: file))
            images[domain] = img
            return
        }
    }
}

struct AccountAvatar: View {
    let id: AccountIdentity
    var size: CGFloat = 34
    @ObservedObject private var logos = LogoCache.shared

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if id.isCodex {
                    ProviderBadge(isCodex: true, size: size)
                } else if let d = id.domain, let img = logos.image(for: d) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                        .padding(size * 0.12)
                        .background(.white, in: .rect(cornerRadius: size * 0.24))
                } else {
                    Text(id.initials).font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .background(id.color.gradient, in: .rect(cornerRadius: size * 0.24))
                }
            }
            .frame(width: size, height: size)
            if !id.isCodex {
                ProviderBadge(isCodex: false, size: size * 0.46).offset(x: size * 0.14, y: size * 0.14)
            }
        }
    }
}

/// Small Claude / ChatGPT mark: the installed app's own icon when present, else a symbol.
struct ProviderBadge: View {
    let isCodex: Bool
    var size: CGFloat = 16
    var body: some View {
        let paths = isCodex ? ["/Applications/ChatGPT.app", "/Applications/ChatGPT Atlas.app", "/Applications/Codex.app"]
                            : ["/Applications/Claude.app"]
        if let p = paths.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: isCodex ? "bubble.left.and.bubble.right.fill" : "sparkle")
                .font(.system(size: size * 0.6, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(isCodex ? Color.green : Color.orange, in: .circle)
        }
    }
}
