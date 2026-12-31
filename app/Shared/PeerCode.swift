import Foundation
import Security

/// The process at the other end of a Unix socket, by its code signature. The kernel says which process
/// it is and the system checks that what runs is what was signed: a name or a path would prove nothing.
struct PeerCode {
    let pid: pid_t
    private let code: SecCode

    init?(socket fd: Int32) {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, 0 /* SOL_LOCAL */, 0x006 /* LOCAL_PEERTOKEN */, &token, &size) == 0 else { return nil }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
        self.code = code
        pid = pid_t(bitPattern: token.val.5)
    }

    /// `team`: signed by that developer. `hash`: that very build, and no other.
    func matches(_ identifier: String, team: String?, hash: Data? = nil) -> Bool {
        var rule = "identifier \"\(identifier)\""
        if let team { rule += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" }
        if let hash { rule += " and cdhash H\"\(hash.map { String(format: "%02x", $0) }.joined())\"" }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    /// This process's own signature. An ad-hoc build has no team.
    static let own: (identifier: String?, team: String?, hash: Data?) = {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return (nil, nil, nil) }
        return (d[kSecCodeInfoIdentifier as String] as? String, d[kSecCodeInfoTeamIdentifier as String] as? String, d[kSecCodeInfoUnique as String] as? Data)
    }()
}
