import AppKit
import CoreAudio
import CoreMediaIO

// Who has the microphone open and whether a camera is on. macOS tells it to any app, without a permission and
// without opening either of them; nothing is heard or seen from here. It says when it changes: nothing is polled.

/// CoreAudio properties, with types.
enum AudioRead {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let global = kAudioObjectPropertyScopeGlobal, input = kAudioObjectPropertyScopeInput

    static func at(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = global) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func u32(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = global) -> UInt32? {
        var a = at(s, scope), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }
    static func ids(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = global) -> [AudioObjectID] {
        var a = at(s, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var v = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return [] }
        return Array(v.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
    static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = at(s), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), v: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
    static func canSet(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> Bool {
        var a = at(s, scope), ok: DarwinBoolean = false
        return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &ok) == noErr && ok.boolValue
    }
    @discardableResult static func set(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, to new: UInt32) -> Bool {
        var a = at(s, scope), value = new
        return canSet(id, s, scope) && AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

/// One look at the microphones and at who uses them.
struct MicReading: Equatable {
    struct User: Equatable { let path: String, bundle: String, devices: [AudioDeviceID] }
    struct Device: Equatable {
        let id: AudioDeviceID, uid: String, running: Bool
        let real: Bool             // not one made by software
        var muted: Bool?           // nil: it cannot be muted
    }
    var users: [User] = [], devices: [Device] = []

    static func now() -> MicReading {
        var r = MicReading()
        for p in AudioRead.ids(AudioRead.system, kAudioHardwarePropertyProcessObjectList) where AudioRead.u32(p, kAudioProcessPropertyIsRunningInput) == 1 {
            let pid = pid_t(bitPattern: AudioRead.u32(p, kAudioProcessPropertyPID) ?? 0)
            var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let path = pid > 0 && proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
            r.users.append(User(path: path, bundle: AudioRead.text(p, kAudioProcessPropertyBundleID) ?? "", devices: AudioRead.ids(p, kAudioProcessPropertyDevices, AudioRead.input)))
        }
        for d in AudioRead.ids(AudioRead.system, kAudioHardwarePropertyDevices) where !AudioRead.ids(d, kAudioDevicePropertyStreams, AudioRead.input).isEmpty {
            let kind = AudioRead.u32(d, kAudioDevicePropertyTransportType)
            r.devices.append(Device(id: d, uid: AudioRead.text(d, kAudioDevicePropertyDeviceUID) ?? "", running: AudioRead.u32(d, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1,
                                    real: ![kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeVirtual].contains(kind ?? 0),
                                    muted: AudioRead.canSet(d, kAudioDevicePropertyMute, AudioRead.input) ? AudioRead.u32(d, kAudioDevicePropertyMute, AudioRead.input).map { $0 != 0 } : nil))
        }
        return r
    }
}

extension MicReading.User {
    /// The app that makes this a call, or nil: a dictation, Siri, a program in a terminal (Claude Code listens
    /// too), a system service. A recorder counts as one: neither is a moment to interrupt.
    /// macOS keeps the "Hey Siri" service as recording all day, with no microphone: without one it is nobody.
    var caller: (id: String, name: String)? {
        guard !devices.isEmpty else { return nil }
        // the two that make calls from inside the system
        if path.hasSuffix("/com.apple.WebKit.GPU") { return ("com.apple.WebKit.GPU", L("el navegador")) }
        if path.hasSuffix("/avconferenced") { return ("com.apple.FaceTime", "FaceTime") }
        // the outermost app: "Slack Helper" is Slack
        guard let r = path.range(of: ".app/Contents/"), !path.hasPrefix("/System/Library/") else { return nil }
        let app = String(path[..<r.lowerBound]) + ".app", name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        let id = Bundle(path: app)?.bundleIdentifier ?? bundle, all = [id, bundle, name].joined(separator: " ").lowercased()
        return Self.listeners.contains { all.contains($0) } ? nil : (id, name)
    }
    /// They have the microphone to write or to obey, not to talk with somebody. The first one: Macman and its dictation.
    private static let listeners = ["mac-care", "wispr", "whisper", "dictat", "dictad", "voiceink", "voice ink", "talon", "aquavoice", "aqua voice", "willow", "siri"]
}

/// C functions and not blocks: Swift wraps a block again each time, so CoreAudio could not find it to remove it.
private func audioChanged(_ id: AudioObjectID, _ n: UInt32, _ a: UnsafePointer<AudioObjectPropertyAddress>, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    DispatchQueue.main.async { MainActor.assumeIsolated { SensorWatch.shared.event() } }
    return noErr
}
private func cameraChanged(_ id: CMIOObjectID, _ n: UInt32, _ a: UnsafePointer<CMIOObjectPropertyAddress>?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    DispatchQueue.main.async { MainActor.assumeIsolated { SensorWatch.shared.event() } }
    return noErr
}

@MainActor
final class SensorWatch {
    static let shared = SensorWatch()
    var changed: () -> Void = {}
    private var on = false, due = false
    private var devices = Set<AudioObjectID>(), processes = Set<AudioObjectID>(), cameras: [CMIOObjectID] = []

    func run(_ want: Bool) {
        guard want != on else { return }
        on = want
        for s in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyProcessObjectList] { listen(AudioRead.system, s) }
        if want { follow() } else {
            devices.forEach(device); processes.forEach(process)
            (devices, processes) = ([], [])
            camera(false)
        }
    }

    /// Whether the camera is looked at: only during a call, because the first look loads macOS's camera service.
    func camera(_ want: Bool) {
        guard want == cameras.isEmpty else { return }
        let list = want ? Self.cameraList() : cameras
        for c in list {
            var a = Self.running
            _ = want ? CMIOObjectAddPropertyListener(c, &a, cameraChanged, nil) : CMIOObjectRemovePropertyListener(c, &a, cameraChanged, nil)
        }
        cameras = want ? list : []
    }

    fileprivate func event() {
        guard on, !due else { return }
        due = true                        // several come together: one look
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.due = false
            guard self.on else { return }
            self.follow()
            self.changed()
        }
    }

    private func listen(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = AudioRead.global) {
        var a = AudioRead.at(s, scope)
        _ = on ? AudioObjectAddPropertyListener(id, &a, audioChanged, nil) : AudioObjectRemovePropertyListener(id, &a, audioChanged, nil)
    }
    private func device(_ d: AudioObjectID) { listen(d, kAudioDevicePropertyDeviceIsRunningSomewhere); listen(d, kAudioDevicePropertyMute, AudioRead.input) }
    /// "…IsRunningInput" is there too, but on macOS 27.2 it never says anything.
    private func process(_ p: AudioObjectID) { listen(p, kAudioProcessPropertyIsRunning); listen(p, kAudioProcessPropertyIsRunningInput) }

    /// New devices and programs get their listener; the ones that went away take theirs with them.
    private func follow() {
        let d = Set(AudioRead.ids(AudioRead.system, kAudioHardwarePropertyDevices).filter { !AudioRead.ids($0, kAudioDevicePropertyStreams, AudioRead.input).isEmpty })
        let p = Set(AudioRead.ids(AudioRead.system, kAudioHardwarePropertyProcessObjectList))
        d.subtracting(devices).forEach(device)
        p.subtracting(processes).forEach(process)
        (devices, processes) = (d, p)
    }

    // MARK: camera

    private nonisolated static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
    private nonisolated static var running: CMIOObjectPropertyAddress { address(kCMIODevicePropertyDeviceIsRunningSomewhere) }

    nonisolated static func cameraList() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var a = address(kCMIOHardwarePropertyDevices), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var v = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &v) == noErr else { return [] }
        return Array(v.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    /// Any camera, whoever uses it: macOS does not say which app.
    nonisolated static func cameraOn(_ list: [CMIOObjectID]) -> Bool {
        list.contains { c in
            var a = running, on: UInt32 = 0, used: UInt32 = 0
            return CMIOObjectGetPropertyData(c, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &on) == noErr && on != 0
        }
    }
    var cameraOn: Bool { Self.cameraOn(cameras) }

    // MARK: for the diagnosis

    /// What macOS says now and what Macman makes of it, for the settings and for a bug report.
    nonisolated static func diagnosis() -> String {
        let r = MicReading.now(), users = r.users.map { u in
            let who = u.bundle.isEmpty ? (u.path as NSString).lastPathComponent : u.bundle
            return "\(who) (\(u.devices.count) microphones, \(u.caller == nil ? "not a call" : "call"))"
        }
        return "microphone in use: \(users.isEmpty ? "nobody" : users.joined(separator: ", ")); can be muted: \(r.devices.filter { $0.muted != nil }.count) of \(r.devices.count); camera: \(cameraOn(cameraList()) ? "on" : "off")"
    }
}
