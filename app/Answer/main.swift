import Foundation

// `macman-answer`: the hook that lets the island answer Claude Code's questions and permissions.
//
// Claude Code runs it with the request on its input and reads the answer from its output. Whatever goes
// wrong — Macman closed, hung or not itself, a request it does not know, nobody answering — it ends
// well and prints nothing: that means "no decision", and the question stays in the terminal as always.

signal(SIGPIPE, SIG_IGN)
func quit() -> Never { exit(0) }

/// Everything on the input, or nil if it is too long. Always read to the end: whoever writes it must not fail.
func readInput() -> Data? {
    var all = Data(), chunk = [UInt8](repeating: 0, count: 65536), fits = true
    while true {
        let n = read(0, &chunk, chunk.count)
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { return fits ? all : nil }
        if all.count + n <= AskLink.maxInput { all.append(contentsOf: chunk[0..<n]) } else { fits = false }
    }
}

/// Seconds that do not count while the Mac sleeps.
func clock() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// The other end of the conversation. Every wait has an end.
struct Line {
    let fd: Int32
    private let events = kqueue()
    private var buffer = Data()

    init?(_ path: String) {
        guard var a = LineSocket.address(path) else { return nil }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, events >= 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if rc != 0 {
            var failed: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS, ready(POLLOUT, AskLink.connectWait), getsockopt(fd, SOL_SOCKET, SO_ERROR, &failed, &size) == 0, failed == 0 else { return nil }
        }
        // woken by an answer, or by the end of Claude Code: without it nobody would read the answer
        var watch = [kevent(ident: UInt(fd), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil),
                     kevent(ident: UInt(getppid()), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: NOTE_EXIT, data: 0, udata: nil)]
        guard kevent(events, &watch, 2, nil, 0, nil) == 0 else { return nil }
    }

    private func ready(_ what: Int32, _ seconds: Double) -> Bool {
        var p = pollfd(fd: fd, events: Int16(what), revents: 0)
        return poll(&p, 1, Int32(seconds * 1000)) == 1 && p.revents & Int16(what) != 0
    }

    func send(_ line: Data) -> Bool {
        (line + [0x0A]).withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n > 0 { off += n } else if errno == EAGAIN { guard ready(POLLOUT, 1) else { return false } } else if errno != EINTR { return false }
            }
            return true
        }
    }

    /// The next line; nil if it does not come in time, the other end hangs up or Claude Code is gone.
    mutating func next(within seconds: Double) -> Data? {
        let end = clock() + seconds
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            let left = end - clock()
            guard left > 0, buffer.count < 65536 else { return nil }
            var wait = timespec(tv_sec: Int(left), tv_nsec: Int(left.truncatingRemainder(dividingBy: 1) * 1e9)), event = kevent()
            let n = kevent(events, nil, 0, &event, 1, &wait)
            if n < 0, errno == EINTR { continue }
            guard n == 1, event.filter == Int16(EVFILT_READ), event.flags & UInt16(EV_ERROR) == 0 else { return nil }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let got = read(fd, &chunk, chunk.count)
            if got > 0 { buffer.append(contentsOf: chunk[0..<got]) } else if got == 0 || (errno != EAGAIN && errno != EINTR) { return nil }
        }
    }
}

let input = readInput()
// scripts (`claude -p`, the SDK) have nobody in front: they must not wait for a click
guard let input, let entry = getenv("CLAUDE_CODE_ENTRYPOINT"), ["cli", "claude-vscode"].contains(String(cString: entry)) else { quit() }

// It runs from Macman's folder, with the socket beside it
var size = UInt32(4096), path = [CChar](repeating: 0, count: 4096)
guard _NSGetExecutablePath(&path, &size) == 0, let real = realpath(path, nil) else { quit() }
let folder = (String(cString: real) as NSString).deletingLastPathComponent

guard var line = Line(folder + "/" + AskLink.socket),
      let own = PeerCode.own.identifier, own.hasSuffix(AskLink.helperSuffix), let peer = PeerCode(socket: line.fd),
      AskLink.trusts(peer, String(own.dropLast(AskLink.helperSuffix.count)), hash: { try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + AskLink.pin)) }) else { quit() }

let id = UUID().uuidString, reader = JSONDecoder()
func reply(_ d: Data?) -> AskReply? { d.flatMap { try? reader.decode(AskReply.self, from: $0) }.flatMap { $0.id == id ? $0 : nil } }

guard let hello = try? JSONEncoder().encode(AskHello(id: id, input: String(decoding: input, as: UTF8.self))), line.send(hello),
      reply(line.next(within: AskLink.seenWait))?.kind == .seen else { quit() }
let subagent = (try? JSONSerialization.jsonObject(with: input) as? [String: Any])?["agent_id"] != nil
if let answer = reply(line.next(within: subagent ? AskLink.agentWait : AskLink.wait)), let out = AskOutput.json(input, answer) {
    FileHandle.standardOutput.write(out)
}
quit()
