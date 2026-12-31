import SwiftUI

/// What Claude asks, whole, and the buttons to answer it. The same card as a notice and as a page of the
/// open island. Its height is measured once, for the longest of its questions: nothing moves under the
/// pointer when going from one to the next.
struct AskCard: View {
    let item: AskItem
    let controller: IslandController
    var isPage = false
    private var center: AskCenter { .shared }

    static let head: CGFloat = 32, warning: CGFloat = 24, foot: CGFloat = 40, side: CGFloat = 14
    static let width = IslandMetrics.width - 2 * IslandMetrics.ear - 2 * side

    /// The text that fits: with more, the card would cover the screen. What does not fit is not answered here,
    /// so it takes less room: only enough to know what it is about.
    @MainActor static var tallest: CGFloat { min(460, (NSScreen.screens.map(\.frame.height).min() ?? 900) - 260) }
    static let glimpse: CGFloat = 170
    @MainActor static func height(_ i: AskItem) -> CGFloat { head + i.bodyHeight + (i.block == nil ? 0 : warning) + foot + IslandMetrics.bottom - 4 }

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: Self.head)
            if let over = item.over {
                HStack(spacing: 6) { if item.applied { Image(systemName: "checkmark").accessibilityHidden(true) }; Text(over) }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                AskBody(request: item.request, step: item.step, picked: item.picks.indices.contains(item.step) ? item.picks[item.step] : [], pick: item.block == nil ? { center.pick($0, item) } : nil, keys: isPage && controller.model.keyboard)
                    .frame(width: Self.width, height: item.bodyHeight, alignment: .top).clipped()
                if let b = item.block {
                    Label(b.text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange).lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.warning)
                }
                buttons.frame(height: Self.foot)
            }
        }
        .padding(.horizontal, isPage ? 0 : Self.side)
        .padding(.bottom, isPage ? 0 : IslandMetrics.bottom - 4)
        .onAppear { center.appeared(item) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AskCenter.title(item))
    }

    private var header: some View {
        let n = item.questions.count, others = center.others(item), s = item.session
        return HStack(spacing: 8) {
            if isPage {
                Button { controller.back() } label: { Label(AskCenter.title(item), systemImage: "chevron.left").frame(maxHeight: .infinity).contentShape(Rectangle()) }
                    .buttonStyle(.plain).lineLimit(1).accessibilityLabel(L("Volver. ") + AskCenter.title(item))
            } else {
                Image(systemName: item.questions.isEmpty ? "hand.raised.fill" : "questionmark.bubble.fill").foregroundStyle(Color.waits).accessibilityHidden(true)
                Text(AskCenter.title(item)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            if s.title != nil { Text(s.project).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
            Spacer(minLength: 8)
            if n > 1 { Text("\(item.step + 1) de \(n)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).fixedSize() }
            if others > 0 { Text(others == 1 ? L("1 más espera") : L("\(others) más esperan")).font(.system(size: 11)).foregroundStyle(Color.waits).fixedSize() }
            if !isPage {
                Button { controller.dismissPeek() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Dejarlo para luego").accessibilityLabel("Dejarlo para luego")
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if item.step > 0 { IslandButton(L("Atrás"), quiet: true) { center.move(-1, item) } }
            Spacer(minLength: 0)
            IslandButton(L("Ir"), quiet: true) { center.go(item) }.help("Contestar en su terminal").accessibilityLabel("Contestar en su terminal")
            if item.permission != nil {
                IslandButton(L("Denegar")) { center.deny(item) }
                if item.block == nil { IslandButton(L("Permitir una vez"), tint: .waits, main: true) { center.allow(item) } }
            } else if item.block == nil {
                IslandButton(item.isLast ? L("Enviar") : L("Siguiente"), tint: .waits, main: true) { item.isLast ? center.send(item) : center.move(1, item) }
                    .disabled(!item.isPicked).opacity(item.isPicked ? 1 : 0.4)
            }
        }
    }
}

/// The same card inside the open island.
struct AskPage: View {
    let controller: IslandController
    var body: some View {
        if let i = AskCenter.shared.page { AskCard(item: i, controller: controller, isPage: true).id(i.id) } else { PageHeader(AskCenter.gone, controller) }
        Spacer(minLength: 0)
    }
}

/// The text of the request, never cut short: what does not fit is measured, and then it cannot be approved.
struct AskBody: View {
    let request: AskRequest
    var step = 0
    var picked: Set<Int> = []
    var pick: ((Int) -> Void)?
    var keys = false                 // the numbers pick too

    /// Of the tallest of its questions, as SwiftUI itself lays it out.
    @MainActor static func height(_ r: AskRequest) -> CGFloat {
        var n = 1
        if case .questions(let q) = r.body { n = q.count }
        return (0..<n).map { i in
            let v = AskBody(request: r, step: i).frame(width: AskCard.width).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
            return NSHostingController(rootView: v).sizeThatFits(in: CGSize(width: AskCard.width, height: 100_000)).height.rounded(.up)
        }.max() ?? 0
    }

    var body: some View {
        Group {
            switch request.body {
            case .questions(let q): if q.indices.contains(step) { question(q[step]) }
            case .permission(let p): permission(p)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func question(_ q: AskQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: AskText.shown(q.text)).font(.system(size: 13, weight: .semibold))
            if q.multi { Text("Puedes elegir varias").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)) }
            VStack(spacing: 4) {
                ForEach(q.options.indices, id: \.self) { i in
                    AskOptionRow(option: q.options[i], multi: q.multi, on: picked.contains(i), run: pick.map { p in { p(i) } })
                        .environment(\.keyHint, pick != nil && keys && i < 9 ? i + 1 : nil)
                }
            }
        }
    }

    private func permission(_ p: AskPermission) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: ([p.tool + (request.cwd.isEmpty ? "" : L(" en ") + AskText.shown(request.cwd))] + p.notes.map(AskText.shown)).joined(separator: " · "))
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            ForEach(p.parts.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 2) {
                    if let n = p.parts[i].name { Text(verbatim: n).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)) }
                    Text(verbatim: p.parts[i].text.isEmpty ? L("(nada)") : AskText.shown(p.parts[i].text)).font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6).background(.white.opacity(0.1), in: .rect(cornerRadius: 8))
                }
            }
            if let c = p.claim, !c.isEmpty { Text(verbatim: L("Claude dice: «\(AskText.shown(c))»")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)) }
        }
    }
}

struct AskOptionRow: View {
    let option: AskOption, multi: Bool, on: Bool
    let run: (() -> Void)?           // nil: it is only shown
    @State private var hover = false
    var body: some View {
        Button { run?() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: on ? (multi ? "checkmark.square.fill" : "checkmark.circle.fill") : (multi ? "square" : "circle"))
                    .font(.system(size: 13)).foregroundStyle(on ? Color.waits : .white.opacity(0.5)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: AskText.shown(option.label)).font(.system(size: 12, weight: .semibold))
                    if !option.detail.isEmpty { Text(verbatim: AskText.shown(option.detail)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)) }
                }
                Spacer(minLength: 0)
            }
            .overlay(alignment: .topTrailing) { KeyHint() }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(.white.opacity(on ? 0.18 : (hover && run != nil ? 0.12 : 0.06)), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsHitTesting(run != nil).onHover { hover = $0 }
        .accessibilityLabel(AskText.shown(option.label + (option.detail.isEmpty ? "" : ". " + option.detail))).accessibilityAddTraits(on ? .isSelected : [])
    }
}
