import SwiftUI

/// What the assistant writes, in pieces that can be laid out: a bullet that wraps keeps its margin.
enum TextBlock: Equatable {
    case text(String), title(String), item(mark: String, level: Int, String), code(String)

    static func parse(_ s: String) -> [TextBlock] {
        var out: [TextBlock] = [], lines: [String] = [], code: [String]?
        func close() { if !lines.isEmpty { out.append(.text(lines.joined(separator: "\n"))); lines = [] } }
        for raw in s.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { close(); code = [] }
            } else if code != nil {
                code?.append(raw)
            } else if t.isEmpty {
                close()
            } else if let m = t.firstMatch(of: #/^\#{1,6}\s+(.+)$/#) {
                close(); out.append(.title(String(m.1)))
            } else if let m = t.firstMatch(of: #/^([-*•]|\d{1,3}[.)])\s+(.+)$/#) {
                close()
                let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                out.append(.item(mark: m.1.first!.isNumber ? String(m.1) : "•", level: min(indent / 2, 3), String(m.2)))
            } else if raw.first == " ", lines.isEmpty, case .item(let mark, let level, let before)? = out.last {
                out[out.count - 1] = .item(mark: mark, level: level, before + "\n" + t)      // the rest of that item
            } else {
                lines.append(t)
            }
        }
        close()
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }      // still being written
        return out
    }
}

struct AnswerText: View, Equatable {
    let text: String
    var selectable = true
    var body: some View {
        if selectable { laid.textSelection(.enabled) } else { laid }
    }

    private var laid: some View {
        let blocks = TextBlock.parse(text)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                Group {
                    switch b {
                    case .text(let s): Text(inlineMarkdown(s))
                    case .title(let s): Text(inlineMarkdown(s)).font(.headline)
                    case .code(let s): Text(s).font(.callout.monospaced()).padding(DS.Space.m).frame(maxWidth: .infinity, alignment: .leading).surface(DS.Radius.row)
                    case .item(let mark, let level, let s):
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            Text(mark).foregroundStyle(.secondary).monospacedDigit()
                            Text(inlineMarkdown(s))
                        }
                        .padding(.leading, CGFloat(level) * DS.Space.l)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, i == 0 ? 0 : isItem(b) && isItem(blocks[i - 1]) ? 6 : DS.Space.m)
            }
        }
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isItem(_ b: TextBlock) -> Bool { if case .item = b { true } else { false } }
}
