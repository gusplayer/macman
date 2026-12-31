import Foundation

// What Macman and `macman-answer` say to each other. Claude Code runs that small program (its
// PermissionRequest hook) when it asks the user something; it passes the request on, waits, and prints the
// answer. JSON lines over a Unix socket: Macman listens, and each end checks the other's signature.
//
// The helper has the last word on what reaches Claude Code: Macman only says "allow", "deny" or which
// options were picked, and `AskOutput` turns that into the JSON. There is no way to ask it for another
// command, for a new permission rule or for an answer that was not among the options.

/// Helper → Macman, once.
struct AskHello: Codable {
    let id: String             // one per helper process: Claude Code gives none
    let input: String          // what Claude Code wrote, as it came
}

/// Macman → helper. First `seen`, at once: without it the helper does not wait.
struct AskReply: Codable, Equatable {
    enum Kind: String, Codable { case seen, allow, deny, answers }
    let id: String
    let kind: Kind
    var picks: [[Int]]?        // the options chosen in each question, by their place
}

enum AskLink {
    static let folder = DictationPaths.dir + "/answer"        // 0700: nobody else can reach the socket
    static let program = "macman-answer"
    static let socket = "answer.sock"
    static let pin = "macman.hash"                            // see `trusts`
    static let helperSuffix = ".answer"                       // signing identifier = Macman's + this

    static let questions = "AskUserQuestion"
    static let permissions = ["Bash", "Monitor", "Edit", "Write", "NotebookEdit", "WebFetch"]

    static let maxInput = 512 << 10
    static let connectWait = 0.3, seenWait = 2.0
    /// A bit less than the hook's own timeout (300 s). For a subagent the terminal shows nothing while the
    /// hook waits, so it is not kept long.
    static let wait = 290.0, agentWait = 20.0

    /// Signed by the same team; or, in a build without one, exactly the build that `hash` says. Macman
    /// writes its own hash beside the helper when it installs it: whoever could change that file could
    /// change the helper as well.
    static func trusts(_ peer: PeerCode, _ identifier: String, hash: () -> Data?) -> Bool {
        if let team = PeerCode.own.team { return peer.matches(identifier, team: team) }
        guard let hash = hash() else { return false }
        return peer.matches(identifier, team: nil, hash: hash)
    }
}

enum AskOutput {
    static let denied = "Denied by the user from Macman"

    /// What the hook prints; nil: nothing, and the terminal goes on asking.
    static func json(_ input: Data, _ reply: AskReply) -> Data? {
        guard let d = try? JSONSerialization.jsonObject(with: input) as? [String: Any], d["hook_event_name"] as? String == "PermissionRequest",
              let tool = d["tool_name"] as? String, let asked = d["tool_input"] as? [String: Any] else { return nil }
        var decision: [String: Any]
        switch reply.kind {
        case .seen: return nil
        case .allow:
            guard AskLink.permissions.contains(tool) else { return nil }
            decision = ["behavior": "allow"]
        case .deny:
            guard AskLink.permissions.contains(tool) else { return nil }
            decision = ["behavior": "deny", "message": denied]
        case .answers:
            guard tool == AskLink.questions, let picks = reply.picks, let answers = answers(asked, picks) else { return nil }
            var all = asked
            all["answers"] = answers
            decision = ["behavior": "allow", "updatedInput": all]
        }
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]], options: .withoutEscapingSlashes)
    }

    /// Question → chosen label (several: joined with ", ", as the terminal does). All of them or nothing.
    static func answers(_ asked: [String: Any], _ picks: [[Int]]) -> [String: String]? {
        guard let questions = asked["questions"] as? [[String: Any]], !questions.isEmpty, questions.count == picks.count, asked["answers"] == nil else { return nil }
        var out: [String: String] = [:]
        for (q, chosen) in zip(questions, picks) {
            let multi = q["multiSelect"] as? Bool ?? false
            guard let text = q["question"] as? String, out[text] == nil, let labels = (q["options"] as? [[String: Any]])?.map({ $0["label"] as? String }),
                  !chosen.isEmpty, multi || chosen.count == 1, Set(chosen).count == chosen.count, chosen.allSatisfy(labels.indices.contains) else { return nil }
            let words = chosen.sorted().compactMap { labels[$0] }
            guard words.count == chosen.count, !multi || !words.contains(where: { $0.contains(",") }) else { return nil }
            out[text] = words.joined(separator: ", ")
        }
        return out
    }
}
