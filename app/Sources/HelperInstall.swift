import Foundation
import Security

/// The dictation helper ships inside Macman but runs from a copy in the state folder. macOS files the
/// permissions of an app nested in another one under the outer app: the microphone would be Macman's
/// (and so of everything it launches), and as Macman does not declare it, the helper is killed for asking.
enum HelperInstall {
    static let name = "Macman Dictado.app"
    static var shipped: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name) }
    static var installed: URL { URL(fileURLWithPath: DictationPaths.dir).appendingPathComponent(name) }

    /// What the signature covers, if it is intact: two copies of the same build give the same one.
    static func identity(_ app: URL) -> Data? {
        var code: SecStaticCode?, info: CFDictionary?
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    static func upToDate(_ from: URL, _ to: URL) -> Bool {
        guard let id = identity(from) else { return false }
        return identity(to) == id
    }

    /// Replaces the copy in one step: there is never half an app in its place.
    static func copy(_ from: URL, _ to: URL) throws {
        let fm = FileManager.default, new = to.deletingLastPathComponent().appendingPathComponent(".helper-\(UUID().uuidString).app")
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: new) }
        try fm.copyItem(at: from, to: new)
        // as when Macman moves itself: the user already approved this app by opening it, and the copy
        // would be asked about again, with a name they do not know
        _ = Subprocess.run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", new.path], timeout: 30)
        if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: new) } else { try fm.moveItem(at: new, to: to) }
    }
}
