import SwiftUI

/// Settings → Isla: when not to interrupt, and the user's own pomodoro. No profile changes them.
struct FocusSettings: View {
    @AppStorage(Quiet.focusKey) private var focus = true
    @AppStorage(Quiet.callKey) private var calls = true
    @AppStorage("pomodoroWork") private var work = 45
    @AppStorage("pomodoroBreak") private var rest = 10
    @State private var ignored = CallWatch.ignored
    private var model: IslandModel { IslandController.shared.model }

    var body: some View {
        SwiftUI.Section("Sin interrupciones") {
            Toggle("Guardar los avisos durante un pomodoro", isOn: $focus)
            Toggle("Guardar los avisos durante una llamada", isOn: $calls)
            note(L("Las sesiones que terminan y los avisos normales del Mac esperan, y al acabar salen juntos en uno solo. Siempre pasan una sesión que te espera, lo crítico y el propio pomodoro."))
            if calls {
                note(L("Se toma por llamada que una app tenga el micrófono abierto más de 3 segundos, si no es un dictado. Mientras dura, los avisos no enseñan lo que se te pregunta y la isla tiene un botón que silencia el micrófono en todo el Mac. Macman no lo abre ni oye nada: macOS le dice qué app lo usa."))
                HStack {
                    Text(model.call.map { L("Ahora: \($0.app) usa el micrófono") } ?? L("Ahora: ninguna llamada")).foregroundStyle(model.call == nil ? .secondary : .primary)
                    Spacer()
                    if let c = model.call { Button("No es una llamada") { set(ignored.union([c.id])) }.help("No volver a tomar por llamada que \(c.app) use el micrófono") }
                }
                ForEach(ignored.sorted(), id: \.self) { id in
                    HStack {
                        Text("No cuenta como llamada: \(Self.name(id))").foregroundStyle(.secondary)
                        Spacer()
                        Button("Volver a contarla") { set(ignored.subtracting([id])) }
                    }
                }
            }
        }
        SwiftUI.Section("Tu pomodoro") {
            minutes(L("Trabajo"), $work, Pomodoro.focusRange)
            minutes(L("Descanso"), $rest, Pomodoro.restRange)
            note(L("Es la cuarta opción al empezar uno. Cada 4, el descanso es de \(Pomodoro.Plan(focus: work, rest: rest).longRest) min."))
        }
    }

    private func set(_ l: Set<String>) { ignored = l; CallWatch.ignored = l; CallWatch.shared.look() }

    static func name(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    private func minutes(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number).labelsHidden().multilineTextAlignment(.trailing).frame(width: 52)
            Text(verbatim: "min").foregroundStyle(.secondary)
            Stepper(title, value: value, in: range).labelsHidden()
        }
        .onChange(of: value.wrappedValue) { _, v in if !range.contains(v) { value.wrappedValue = min(max(v, range.lowerBound), range.upperBound) } }
    }

    private func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}
