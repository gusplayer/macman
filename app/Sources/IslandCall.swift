import CoreAudio
import SwiftUI

// Calls. There is no way to know that somebody is talking with somebody, so it is taken for a call when an app
// that is not a dictation keeps the microphone open. In doubt it is not one: nothing is held and nothing hidden.
// The microphone can be muted from the island for the whole Mac, whatever the app. Macman gives back what it
// muted when the call ends or when it closes, and never touches what somebody else muted.

/// What the island shows of a call.
struct IslandCall: Equatable {
    var id = ""
    var app: String
    var muted: Bool?           // nil: that microphone cannot be muted
    var camera = false

    var help: String {
        let who = L("\(app) usa el micrófono") + (camera ? L(" y la cámara está encendida") : "")
        return muted.map { $0 ? L("El micrófono está silenciado en todo el Mac. Pulsa para que te oigan") : who + L(". Pulsa para silenciarlo en todo el Mac") } ?? who
    }
}

/// When it begins, when it ends and what is muted. Pure: it gets readings and says what to change.
struct CallLogic: Equatable {
    static let starts: TimeInterval = 3, ends: TimeInterval = 5      // a voice message is not a call; an app may let go of the microphone for a moment
    static let settles: TimeInterval = 1             // just muted, a microphone may still say that it is open
    static let remembers: TimeInterval = 600         // the same app takes it again: the same call, for whoever had muted it
    private(set) var app: (id: String, name: String)?
    private(set) var muted: Bool?
    private(set) var ours: Set<String> = []          // the microphones Macman muted (their uid)
    private var since: Date?, gone: Date?
    private var wanted = false                       // the user muted this call: also the microphone it moves to
    private var mics: Set<String> = []
    private var asked: Date?                         // when Macman last asked for silence
    private var left: (id: String, at: Date)?        // the app that let go of the microphone while muted

    init(ours: Set<String> = []) { self.ours = ours }
    static func == (a: CallLogic, b: CallLogic) -> Bool { a.app?.id == b.app?.id && a.muted == b.muted && a.ours == b.ours }

    struct Change: Equatable { let device: AudioDeviceID, mute: Bool }
    struct Outcome: Equatable {
        var changes: [Change] = []
        var again: TimeInterval?         // nothing will tell when this time passes: look again then
        var heard = false                // the user had muted it, and it is open or cannot be muted
    }

    mutating func look(_ r: MicReading, ignoring: Set<String> = [], _ now: Date = Date()) -> Outcome {
        let users = r.users.filter { u in u.caller.map { !ignoring.contains($0.id) } ?? false }
        let wait = asked.map { Self.settles - now.timeIntervalSince($0) } ?? 0, fresh = wait > 0, checking = asked != nil && !fresh
        if !fresh { asked = nil }
        // somebody opened it again. Not in the look that checks: one slow to obey may be muted a moment later
        if !fresh, !checking { for d in r.devices where d.muted == false { ours.remove(d.uid) } }
        guard let first = users.first?.caller else {
            since = nil
            if app != nil {
                gone = gone ?? now
                let left = Self.ends - now.timeIntervalSince(gone!)
                if left > 0 { return Outcome(again: left) }
                if wanted, let app { self.left = (app.id, now) }
                (app, muted, wanted, gone, mics, asked) = (nil, nil, false, nil, [], nil)
            }
            return Outcome(changes: giveBack(r))
        }
        gone = nil
        since = since ?? now
        let used = Self.used(users, r.devices), uids = Set(used.map(\.uid))
        var out = Outcome()
        if app == nil {
            let left = Self.starts - now.timeIntervalSince(since!)
            if left > 0 { return Outcome(again: left) }
            wanted = used.contains { ours.contains($0.uid) }       // Macman was opened again in the middle of it
            if let l = self.left, l.id == first.id, now.timeIntervalSince(l.at) < Self.remembers, Self.muted(used) != true { out.heard = true }
            self.left = nil
        }
        if uids != mics {
            if wanted {
                out.changes = used.filter { $0.muted == false }.map { ours.insert($0.uid); return Change(device: $0.id, mute: true) }
                if !out.changes.isEmpty { (asked, out.again) = (now, Self.settles) }
                out.heard = used.contains { $0.muted == nil }
            }
        } else if wanted, !fresh, used.contains(where: { $0.muted == false }) {      // opened from somewhere else: then all of them
            wanted = false
            out.changes = giveBack(r)
            out.heard = checking                     // or it never closed
        }
        if fresh { out.again = wait }
        app = first
        mics = uids
        muted = Self.muted(used)
        if wanted, fresh || !out.changes.isEmpty, muted != nil { muted = true }
        return out
    }

    /// The button: mutes, or lets the others hear, whoever muted it.
    mutating func press(_ r: MicReading, ignoring: Set<String> = [], _ now: Date = Date()) -> [Change] {
        let used = Self.used(r.users.filter { u in u.caller.map { !ignoring.contains($0.id) } ?? false }, r.devices)
        // just muted: what it says is not yet so
        guard app != nil, let silent = Self.muted(used).map({ $0 || asked != nil && muted == true }) else { return [] }
        wanted = !silent
        muted = !silent
        asked = silent ? nil : now
        mics = Set(used.map(\.uid))
        if silent {
            ours.subtract(used.map(\.uid))
            return used.map { Change(device: $0.id, mute: false) } + giveBack(r)       // also the one the call was on before
        }
        let open = used.filter { $0.muted == false }
        ours.formUnion(open.map(\.uid))
        return open.map { Change(device: $0.id, mute: true) }
    }

    /// Everything Macman muted, open again. What is not connected now, when it comes back.
    mutating func giveBack(_ r: MicReading) -> [Change] {
        let mine = r.devices.filter { ours.contains($0.uid) }
        ours.subtract(mine.map(\.uid))
        return mine.filter { $0.muted != nil }.map { Change(device: $0.id, mute: false) }          // also if it says it is open: it may be late
    }

    /// The microphones of the call: the ones its app says, or, if those are made by software, the real ones behind.
    private static func used(_ users: [MicReading.User], _ all: [MicReading.Device]) -> [MicReading.Device] {
        let named = Set(users.flatMap(\.devices)), theirs = all.filter { $0.real && named.contains($0.id) }
        return theirs.isEmpty ? all.filter { $0.real && $0.running } : theirs
    }
    /// All of them or it is not muted; nil: some cannot be, and saying "muted" would be a lie.
    private static func muted(_ used: [MicReading.Device]) -> Bool? {
        used.isEmpty || used.contains { $0.muted == nil } ? nil : used.allSatisfy { $0.muted == true }
    }
}

@MainActor
final class CallWatch {
    static let shared = CallWatch()
    private(set) var call: IslandCall?
    var changed: () -> Void = {}
    var heard: () -> Void = {}
    private var logic = CallLogic(), on = false, again: Task<Void, Never>?
    private static let mutedKey = "islandMicMuted", ignoredKey = "islandCallIgnored"

    static var ignored: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: ignoredKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: ignoredKey) }
    }

    func run(_ want: Bool) {
        guard want != on else { return }
        on = want
        if want {
            // left muted if Macman was closed by force
            logic = CallLogic(ours: Set(UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? []))
            SensorWatch.shared.changed = { [weak self] in self?.look() }
            SensorWatch.shared.run(true)
            look()
        } else { stop() }
    }

    /// Also when Macman closes: nobody is left muted without the button that shows it.
    func stop() {
        again?.cancel()
        SensorWatch.shared.run(false)
        if !logic.ours.isEmpty { apply(logic.giveBack(.now())) }
        logic = CallLogic(ours: logic.ours)
        on = false
        publish()
    }

    func toggle() {
        guard on else { return }
        apply(logic.press(.now(), ignoring: Self.ignored))
        publish()
        lookAgain(CallLogic.settles + 0.05)
    }
    private func lookAgain(_ seconds: TimeInterval) {
        again?.cancel()
        again = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.look() }
        }
    }

    func look() {
        guard on else { return }
        let o = logic.look(.now(), ignoring: Self.ignored)
        apply(o.changes)
        if let s = o.again { lookAgain(s + 0.05) } else { again?.cancel() }
        SensorWatch.shared.camera(logic.app != nil)
        publish()
        if o.heard { heard() }
    }

    private func apply(_ l: [CallLogic.Change]) {
        for c in l { AudioRead.set(c.device, kAudioDevicePropertyMute, AudioRead.input, to: c.mute ? 1 : 0) }
        let kept = UserDefaults.standard.stringArray(forKey: Self.mutedKey) ?? []
        if Set(kept) != logic.ours {
            if logic.ours.isEmpty { UserDefaults.standard.removeObject(forKey: Self.mutedKey) } else { UserDefaults.standard.set(logic.ours.sorted(), forKey: Self.mutedKey) }
        }
    }

    private func publish() {
        let now = logic.app.map { IslandCall(id: $0.id, app: $0.name, muted: logic.muted, camera: SensorWatch.shared.cameraOn) }
        guard now != call else { return }
        call = now
        changed()
    }
}

extension IslandController {
    func watchCalls() { CallWatch.shared.run(model.prefs.enabled && Quiet.on(Quiet.callKey)) }

    func callChanged() {
        if model.call != CallWatch.shared.call { model.call = CallWatch.shared.call }
        hideQuotes()                     // the screen may be shared from now on
        offerMic()
        update()
        hushChanged()
    }

    /// The button comes with the call. With the pointer on the open island it neither comes nor goes: it would
    /// move the others.
    func offerMic() {
        let offered = model.call?.muted != nil
        if offered != model.micOffered, !isOpen || !pointerOnOpen && !model.keyboard { model.micOffered = offered }
    }

    /// The user had muted it and it is open: nobody should find out by being heard. Before any other notice.
    func heardAgain() {
        let can = CallWatch.shared.call?.muted != nil
        interrupt(IslandPeek(icon: "mic.fill", color: .orange, title: L("Te pueden oír"), detail: can ? L("El micrófono ya no está silenciado") : L("La llamada cambió a un micrófono que no se puede silenciar desde aquí"),
                             button: can ? L("Silenciar") : L("Entendido"), acts: true, stillTrue: { can ? CallWatch.shared.call?.muted == false : CallWatch.shared.call != nil }) {
            if CallWatch.shared.call?.muted == false { CallWatch.shared.toggle() }
        }, seconds: 12)
    }
}

/// Beside the notch during a call: red and crossed out, nobody hears you.
struct MicMark: View {
    let call: IslandCall
    var body: some View {
        Image(systemName: call.muted == true ? "mic.slash.fill" : "mic.fill").font(.system(size: 12, weight: .semibold))
            .foregroundStyle(call.muted == true ? Color.red : .white.opacity(0.7))
            .frame(width: IslandMetrics.micCell)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("\(call.app) usa el micrófono") + (call.muted == true ? ", " + L("silenciado") : ""))
    }
}

/// Its button on the open island: what it says is what is so now.
struct MicTool: View {
    let call: IslandCall?          // nil: it ended with the pointer here
    let run: () -> Void
    var body: some View {
        let off = call?.muted == true
        IslandTile(icon: off ? "mic.slash.fill" : "mic.and.signal.meter.fill", title: off ? L("Silenciado") : L("Silenciar"), help: call?.help ?? L("La llamada terminó"),
                   background: off ? .red.opacity(0.75) : nil, run: run)
            .opacity(call == nil ? 0.4 : 1)
    }
}
