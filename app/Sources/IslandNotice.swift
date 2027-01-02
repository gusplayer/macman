import AppKit
import SwiftUI

// A notice comes as one thin line with its cross always in sight. What it quotes, or the card to answer it,
// only unfolds with the pointer resting on the line (or a click, or two fingers down), and folds when it leaves.

extension IslandPeek {
    /// The short one: "asks" and "wants permission" instead of "waits for your answer".
    var head: String { text?.title ?? title }

    /// What follows the title in the line. Nothing that the whole notice would not show.
    @MainActor var gist: String {
        if let a = ask, !veiled {
            if let over = a.over { return over }
            if let p = a.permission { return (p.parts.first?.text ?? p.tool).split(whereSeparator: \.isNewline).joined(separator: " ") }
            return a.questions.first.map { plain($0.text) } ?? detail
        }
        guard let t = text else { return detail }
        return t.body.count == 1 ? plain(t.body[0]) : t.aside ?? detail
    }
    private func plain(_ s: String) -> String { String(inlineMarkdown(s).characters).split(whereSeparator: \.isNewline).joined(separator: " ") }

    /// There is more than what fits in the line.
    @MainActor var unfolds: Bool { text != nil || ask != nil && !veiled || PeekLine.natural(self) > PeekLine.widest }
}

struct PeekLine: View {
    let peek: IslandPeek
    let controller: IslandController
    @State private var dwell: Task<Void, Never>?

    static let height: CGFloat = 30, widest: CGFloat = 420, cross: CGFloat = 30, rest = 0.35
    private static let title = NSFont.systemFont(ofSize: 12, weight: .semibold), gist = NSFont.systemFont(ofSize: 11), button = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private static func wide(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) + 2 }
    /// Everything in it, without cutting: edges, icon, title, what follows, button and cross.
    static func natural(_ p: IslandPeek) -> CGFloat {
        let g = String(p.gist.prefix(120))
        return 2 * IslandMetrics.ear + 10 + 16 + 7 + wide(p.head, title) + (g.isEmpty ? 0 : 7 + wide(g, gist)) + (p.acts ? 8 + wide(p.button, button) + 20 : 0) + 7 + 4 + cross + 6
    }
    static func width(_ p: IslandPeek) -> CGFloat { min(widest, natural(p)) }

    var body: some View {
        HStack(spacing: 4) {
            Button { peek.ask != nil && !peek.veiled || peek.acts ? controller.unfold() : controller.press(peek) } label: {
                HStack(spacing: 7) {
                    Image(systemName: peek.icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(peek.color).frame(width: 16).accessibilityHidden(true)
                    Text(peek.head).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    Text(verbatim: peek.gist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over in        // not with the pointer on the cross: it would move away from under it
                dwell?.cancel()
                guard over, peek.unfolds else { return }
                dwell = Task { try? await Task.sleep(for: .seconds(Self.rest)); if !Task.isCancelled { controller.unfold() } }
            }
            .accessibilityLabel((peek.text?.spoken ?? peek.title + ". " + peek.detail) + ". " + peek.button)
            if peek.acts { IslandButton(peek.button) { controller.press(peek) } }
            PeekCross(controller: controller)
        }
        .frame(height: Self.height)
        .onDisappear { dwell?.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Descartar") { controller.dismissPeek() }
    }
}

/// Always there and wider than it looks: a notice is easier to put away than to open.
struct PeekCross: View {
    let controller: IslandController
    @State private var hover = false
    var body: some View {
        Button { controller.dismissPeek() } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(hover ? 1 : 0.55))
                .frame(width: 18, height: 18).background(.white.opacity(hover ? 0.22 : 0), in: .circle)
                .frame(width: PeekLine.cross, height: PeekLine.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help("Descartar").accessibilityLabel("Descartar")
    }
}

extension IslandController {
    /// The whole notice, or its card.
    func unfold() {
        guard let p = model.peek, p.unfolds, !model.unfolded else { return }
        model.unfolded = true
        update()
    }

    /// The pointer left. What is being answered waits a little more for it to come back.
    func fold(_ s: IslandSurface) {
        guard model.unfolded, let p = model.peek, s.mode == .peek else { return }
        Task {
            if p.ask != nil { try? await Task.sleep(for: .seconds(1.5)) }
            guard model.unfolded, model.peek?.id == p.id, !s.pointerInside else { return }
            model.unfolded = false
            update()
        }
    }
}
