import Foundation

// What Macman and its dictation helper say to each other: JSON lines over a Unix socket in the
// user's state folder. Shared by both targets. The helper listens; only Macman may connect
// (the helper checks the peer's code signature), because a command here opens the microphone.

/// Written by Macman to dictation.json, read by the helper.
struct DictationConfig: Codable, Equatable {
    enum Key: String, Codable, CaseIterable { case fn, rightCommand, rightOption }
    var key = Key.fn
    var orderKey: Key?                 // the one for telling Macman what to do; nil: none
    var locale = "es-MX"
    var vocabulary: [String] = []
    var replacements: [String: String] = [:]
}

enum DictationCommand: String, Codable {
    case status, reload, toggle, toggleOrder, cancel, requestMicrophone, requestAccessibility, installModel, quit
}

/// The helper's whole state, sent on every change.
struct DictationState: Codable, Equatable {
    enum Phase: String, Codable { case setup, conflict, ready, recording, transcribing }
    enum Permission: String, Codable { case granted, denied, undetermined }
    var phase = Phase.setup
    var forOrder = false               // what is being recorded is an order, not text to type
    var handsFree = false              // started with a button: no key to let go of
    var microphone = Permission.undetermined
    var accessibility = false
    var model = false                  // the language's on-device model is installed
    var modelProgress: Double?         // while it downloads
    var partial = ""
    var level: Float = 0               // 0…1, voice level
    var error: String?
    var undelivered: String?           // transcribed, but it could not be typed: offer to copy it
}

/// An order for Macman, as heard ("": nothing was said). Its own line, once: never part of the state,
/// which is sent again on every connection.
struct DictationOrder: Codable, Equatable { let heard: String }

/// Text for a terminal tab. Only after the user pressed a button that shows it: this one may press Return.
struct DictationDelivery: Codable, Equatable {
    let text: String
    let app: Int32
    let title: String                  // in the window's title when the right tab is in front; never empty
    let submit: Bool
}
struct DictationDelivered: Codable, Equatable { var delivered: Bool; var why: String? }

enum DictationPaths {
    static let dir = NSHomeDirectory() + "/Library/Application Support/mac-care"
    static let config = dir + "/dictation.json"
    static let socket = dir + "/dictation.sock"
    static let helperSuffix = ".dictation"   // bundle id = Macman's + this
}

/// One connected end: writes whole lines, delivers whole lines on the main queue.
final class LineSocket: @unchecked Sendable {
    let fd: Int32
    private let queue = DispatchQueue(label: "mac-care.dictation.socket")
    private var source: DispatchSourceRead?
    private var buffer = Data()

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            var chunk = [UInt8](repeating: 0, count: 16384)
            let n = read(self.fd, &chunk, chunk.count)
            guard n > 0 else { s.cancel(); return }
            self.buffer.append(contentsOf: chunk[0..<n])
            if self.buffer.count > 1_000_000 { s.cancel(); return }
            while let nl = self.buffer.firstIndex(of: 0x0A) {
                let line = self.buffer.subdata(in: self.buffer.startIndex..<nl)
                self.buffer.removeSubrange(self.buffer.startIndex...nl)
                DispatchQueue.main.async { MainActor.assumeIsolated { onLine(line) } }
            }
        }
        s.setCancelHandler { [fd] in
            Darwin.close(fd)
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } }
        }
        source = s
        s.resume()
    }

    func send<T: Encodable>(_ value: T) {
        guard var d = try? JSONEncoder().encode(value) else { return }
        d.append(0x0A)
        queue.async { [weak self] in
            guard let self, let s = self.source, !s.isCancelled else { return }
            d.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = write(self.fd, raw.baseAddress! + off, raw.count - off)
                    if n <= 0 { if errno == EINTR { continue }; s.cancel(); return }
                    off += n
                }
            }
        }
    }

    func close() { queue.async { [weak self] in self?.source?.cancel() } }

    static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }

    static func connect(_ path: String) -> LineSocket? {
        guard var a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { Darwin.close(fd); return nil }
        return LineSocket(fd: fd)
    }
}
