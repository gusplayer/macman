import AppKit

/// Turns raw key events into "start", "stop and type" and "forget it". Pure: tested with synthetic
/// sequences. Hold the key to talk; double-tap for hands-free until the next tap; the key plus any
/// other key is a shortcut and cancels.
struct TalkKey {
    enum Action: Equatable { case none, begin, finish, cancel }
    static let hold = 0.30, doubleTap = 0.40  // seconds

    let key: DictationConfig.Key
    private var downAt: Double?, lastTap = -10.0, latched = false, spoiled = false

    init(_ key: DictationConfig.Key) { self.key = key }

    private var code: Int64 { switch key { case .fn: return 63; case .rightCommand: return 54; case .rightOption: return 61 } }
    /// The bit that says this very key is down (left and right modifiers share the generic flag).
    private var ownFlag: CGEventFlags {
        switch key {
        case .fn: return .maskSecondaryFn
        case .rightCommand: return CGEventFlags(rawValue: 0x10)   // NX_DEVICERCMDKEYMASK
        case .rightOption: return CGEventFlags(rawValue: 0x40)    // NX_DEVICERALTKEYMASK
        }
    }
    private var others: CGEventFlags {
        var o: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        if key == .rightCommand { o.remove(.maskCommand) }
        if key == .rightOption { o.remove(.maskAlternate) }
        return o
    }

    mutating func handle(_ type: CGEventType, code: Int64, flags: CGEventFlags, at now: Double) -> Action {
        if type == .keyDown {                 // fn+arrow, ⌥+e…: a shortcut, not dictation
            guard downAt != nil, !spoiled, code != 179 else { return .none }   // 179: the Globe key itself
            spoiled = true
            return latched ? .none : .cancel
        }
        guard type == .flagsChanged else { return .none }
        guard code == self.code else {        // another modifier joined while the key was down
            guard downAt != nil, !spoiled, !flags.isDisjoint(with: others) else { return .none }
            spoiled = true
            return latched ? .none : .cancel
        }
        if flags.contains(ownFlag) {
            guard downAt == nil else { return .none }
            downAt = now; spoiled = !flags.isDisjoint(with: others)
            return latched || spoiled ? .none : .begin
        }
        guard let start = downAt else { return .none }
        downAt = nil
        if spoiled { return .none }
        if latched { latched = false; lastTap = -10; return .finish }
        if now - start >= Self.hold { return .finish }
        if start - lastTap <= Self.doubleTap { latched = true; return .none }   // keeps recording
        lastTap = now
        return .cancel
    }

    /// Started from the island: hands-free, the next tap of the key ends it.
    mutating func latch() { reset(); latched = true }
    mutating func reset() { self = TalkKey(key) }
}

/// When to stop recording after the key is released: people let go while still finishing the last
/// word, so it goes on until the voice stops. Levels are relative to the room's own noise.
struct SpeechTail {
    static let most = 3.0
    private var floor: Float = 1, peak: Float = 0, voice = -10.0

    mutating func hear(_ level: Float, at now: Double) {
        floor = min(level, floor + 0.01)      // the room may get noisier; speech always has gaps
        peak = max(level, peak - 0.005)
        if peak - floor > 0.12, level > floor + (peak - floor) * 0.25 { voice = now }
    }

    /// With no key to let go of: they said something and then nothing for a while.
    func isDone(now: Double, quiet: Double) -> Bool { voice > 0 && now - voice >= quiet }

    /// `quiet`: how long a silence means that it is over.
    func isOver(released: Double, now: Double, quiet: Double) -> Bool {
        now - released >= Self.most || (now - released >= 0.15 && now - voice >= quiet)
    }
}

/// The key for typing and the key for orders.
struct TalkKeys {
    enum Purpose { case type, order }
    var type: TalkKey, order: TalkKey?

    init(_ c: DictationConfig) {
        type = TalkKey(c.key)
        order = c.orderKey.flatMap { $0 == c.key ? nil : TalkKey($0) }
    }

    mutating func handle(_ t: CGEventType, code: Int64, flags: CGEventFlags, at now: Double) -> [(Purpose, TalkKey.Action)] {
        var out: [(Purpose, TalkKey.Action)] = []
        let click = t == .leftMouseDown || t == .rightMouseDown
        // clicking while talking is fine when typing; with the order key it is ⌥+click, a shortcut
        if !click { out.append((.type, type.handle(t, code: code, flags: flags, at: now))) }
        if let a = order?.handle(click ? .keyDown : t, code: click ? 0 : code, flags: flags, at: now) { out.append((.order, a)) }
        return out.filter { $0.1 != .none }
    }

    mutating func reset() { type.reset(); order?.reset() }
}

/// Listen-only event tap: it can neither delay nor swallow what the user types, and it looks at
/// nothing but "was a key pressed while the talk key is down".
@MainActor
final class KeyMonitor {
    var onAction: (TalkKeys.Purpose, TalkKey.Action) -> Void = { _, _ in }
    var keys: TalkKeys
    private var tap: CFMachPort?, source: CFRunLoopSource?

    init(_ c: DictationConfig) { keys = TalkKeys(c) }
    var running: Bool { tap != nil }

    func start() -> Bool {
        guard tap == nil else { return true }
        var types: [CGEventType] = [.flagsChanged, .keyDown]
        if keys.order != nil { types += [.leftMouseDown, .rightMouseDown] }
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: Self.callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else { stop(); return false }
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil; keys.reset()
    }

    /// Call it after a wake too.
    func ensureEnabled() { if let tap, !CGEvent.tapIsEnabled(tap: tap) { recover() } }

    private func recover() {   // the release may have been lost: never leave the microphone open
        keys.reset(); onAction(.type, .cancel); onAction(.order, .cancel)
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        let code = event.getIntegerValueField(.keyboardEventKeycode), flags = event.flags, at = Double(event.timestamp) / 1e9
        MainActor.assumeIsolated {   // its run loop source lives on the main run loop
            let me = Unmanaged<KeyMonitor>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return me.recover() }
            if event.getIntegerValueField(.eventSourceUserData) == TextInserter.mark { return }
            for (purpose, action) in me.keys.handle(type, code: code, flags: flags, at: at) { me.onAction(purpose, action) }
        }
        return Unmanaged.passUnretained(event)
    }
}
