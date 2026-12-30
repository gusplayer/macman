import AppKit
import Security

// "Macman Dictado": the only part of Macman that holds the Microphone and Accessibility
// permissions. It is a separate app on purpose: child processes inherit those permissions, and
// Macman starts shells and AI agents; this helper starts nothing. It quits with Macman.

/// Listens on the socket and accepts one Macman at a time.
@MainActor
final class Server {
    var onCommand: (DictationCommand) -> Void = { _ in }
    var onDelivery: (DictationDelivery) -> Void = { _ in }
    var onConnect: () -> Void = {}
    private var client: LineSocket?
    private var accepting: DispatchSourceRead?

    func start() -> Bool {
        guard var a = LineSocket.address(DictationPaths.socket) else { return false }
        unlink(DictationPaths.socket)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let old = umask(0o177)     // the socket is created 0600
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(old)
        guard rc == 0, listen(fd, 2) == 0 else { close(fd); return false }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { [weak self] in
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            guard Peer.isMacCare(c) else { close(c); return }
            self?.client?.close()
            let line = LineSocket(fd: c)
            self?.client = line
            line.start(onLine: { d in
                if let cmd = try? JSONDecoder().decode([String: DictationCommand].self, from: d)["command"] { self?.onCommand(cmd) }
                else if let t = try? JSONDecoder().decode(DictationDelivery.self, from: d) { self?.onDelivery(t) }
            }, onClose: { if self?.client === line { self?.client = nil } })
            self?.onConnect()
        } }
        s.resume()
        accepting = s
        return true
    }

    func send<T: Encodable>(_ s: T) { client?.send(s) }
}

enum Peer {
    static let mainID = String((Bundle.main.bundleIdentifier ?? "").dropLast(DictationPaths.helperSuffix.count))

    /// The process at the other end is Macman, signed by the same team as this helper. An ad-hoc
    /// build has no team: there only the identifier can be compared.
    static func isMacCare(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, 0 /* SOL_LOCAL */, 0x006 /* LOCAL_PEERTOKEN */, &token, &size) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        var rule = "identifier \"\(mainID)\""
        if let team = ownTeam() { rule += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    private static func ownTeam() -> String? {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

@MainActor
final class HelperDelegate: NSObject, NSApplicationDelegate {
    private let controller = DictationController()
    private let server = Server()

    func applicationDidFinishLaunching(_ n: Notification) {
        guard server.start() else { NSApp.terminate(nil); return }
        controller.changed = { [weak self] in self?.server.send($0) }
        controller.ordered = { [weak self] in self?.server.send($0) }
        server.onConnect = { [weak self] in if let self { self.server.send(self.controller.state) } }
        server.onCommand = { [weak self] cmd in
            guard let c = self?.controller else { return }
            switch cmd {
            case .status: Task { await c.refresh(); self?.server.send(c.state) }
            case .reload: c.load()
            case .toggle: c.toggle()
            case .toggleOrder: c.toggle(.order)
            case .cancel: c.cancel()
            case .requestMicrophone: c.requestMicrophone()
            case .requestAccessibility: c.requestAccessibility()
            case .installModel: c.installModel()
            case .quit: NSApp.terminate(nil)
            }
        }
        server.onDelivery = { [weak self] d in Task { let r = await TextInserter.deliver(d); self?.server.send(r) } }
        controller.load()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appEnded), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        // started by hand, or Macman died before this observer existed
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { if NSRunningApplication.runningApplications(withBundleIdentifier: Peer.mainID).isEmpty { NSApp.terminate(nil) } }
        }.tolerance = 5
    }

    @objc private func appEnded(_ n: Notification) {
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == Peer.mainID { NSApp.terminate(nil) }
    }

    func applicationWillTerminate(_ n: Notification) { controller.cancel(); unlink(DictationPaths.socket) }
}

let delegate = MainActor.assumeIsolated { HelperDelegate() }   // NSApplication keeps it weakly
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
