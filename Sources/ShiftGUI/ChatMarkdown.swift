import AppKit
import Markdown
import SwiftUI

struct ChatMarkdown: View {
    let source: String

    var body: some View {
        MarkdownBlocks(nodes: Array(Document(parsing: source).children))
            .textSelection(.enabled)
    }
}

private struct MarkdownBlocks: View {
    let nodes: [any Markup]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in
                block(node)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func block(_ node: any Markup) -> some View {
        if let heading = node as? Heading {
            inline(heading.children.map { $0.format() }.joined())
                .font(heading.level <= 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        } else if let fence = node as? CodeBlock {
            ChatCodeBlock(code: fence.code, language: fence.language)
        } else if let quote = node as? BlockQuote {
            HStack(alignment: .top, spacing: 10) {
                Rectangle().fill(mint.opacity(0.6)).frame(width: 2)
                MarkdownBlocks(nodes: Array(quote.children)).foregroundStyle(muted)
            }.fixedSize(horizontal: false, vertical: true)
        } else if let list = node as? OrderedList {
            listBody(Array(list.children), start: Int(clamping: list.startIndex))
        } else if let list = node as? UnorderedList {
            listBody(Array(list.children), start: nil)
        } else if let table = node as? Markdown.Table {
            tableBody(table)
        } else if node is ThematicBreak {
            Divider()
        } else if node is HTMLBlock {
            SwiftUI.Text(node.format()).font(.system(.caption, design: .monospaced))
        } else {
            inline(node.format())
        }
    }

    private func inline(_ text: String) -> SwiftUI.Text {
        let source = text.trimmingCharacters(in: .newlines)
        let rich = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return SwiftUI.Text(ChatLinks.detect(in: rich ?? AttributedString(source)))
    }

    private func listBody(_ items: [any Markup], start: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 8) {
                    SwiftUI.Text(start.map { String($0 + index) + "." } ?? "•").foregroundStyle(muted)
                    MarkdownBlocks(nodes: Array(item.children))
                }
            }
        }.padding(.leading, 3)
    }

    private func tableBody(_ table: Markdown.Table) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
                tableRow(Array(table.head.children), header: true)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.body.children.enumerated()), id: \.offset) { _, row in
                    tableRow(Array(row.children), header: false)
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
            }.padding(8)
        }.background(ink.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    private func tableRow(_ cells: [any Markup], header: Bool) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                inline(cell.children.map { $0.format() }.joined())
                    .font(header ? .subheadline.weight(.semibold) : .subheadline)
                    .padding(.vertical, 5)
                    .frame(maxWidth: 280, alignment: .leading)
            }
        }
    }
}

enum ChatLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func detect(in source: AttributedString) -> AttributedString {
        // Keep explicit Markdown links and make plain HTTP(S) URLs clickable as well.
        var result = source
        let string = String(source.characters)
        for match in detector?.matches(in: string, range: NSRange(string.startIndex..., in: string)) ?? [] {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let span = Range(match.range, in: source),
                  !source[span].runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true })
            else { continue }
            result[span].link = url
        }
        for run in source.runs where run.link == nil && run.inlinePresentationIntent?.contains(.code) == true {
            let file = String(source[run.range].characters)
            if file.wholeMatch(of: #/(?:[\w.\-]+\/|\/)*[\w.\-]+\.[A-Za-z0-9]+(?::[1-9][0-9]*(?::[0-9]+)?)?/#) != nil,
               let url = URL(string: file.hasPrefix("/") ? file : "./" + file) {
                result[run.range].link = url
            }
        }
        return result
    }
}

struct ChatCodeBlock: View {
    let code: String
    var language: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if let language, !language.isEmpty { SwiftUI.Text(language).foregroundStyle(muted).font(.caption) }
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                }.buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(mint)
            }.padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            ScrollView(.horizontal) {
                SwiftUI.Text(code.trimmingCharacters(in: .newlines))
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false).padding(10)
            }
        }.background(ink, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(rule))
    }
}
