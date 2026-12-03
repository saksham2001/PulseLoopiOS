import SwiftUI

struct CoachMarkdownTable {
    let alignments: [PresentationIntent.TableColumn.Alignment]
    let rows: [[AttributedString]]

    fileprivate init?(source: String, rowCount: Int, columnCount: Int) {
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else {
            return nil
        }

        var columns: [PresentationIntent.TableColumn] = []
        var cells = Array(repeating: Array(repeating: AttributedString(), count: columnCount), count: rowCount)
        for run in parsed.runs {
            guard let components = run.presentationIntent?.components, components.count == 3,
                  case .tableCell(let column) = components[0].kind,
                  case .table(let parsedColumns) = components[2].kind, parsedColumns.count == columnCount else {
                return nil
            }
            let row: Int
            switch components[1].kind {
            case .tableHeaderRow: row = 0
            case .tableRow(let index): row = index
            default: return nil
            }
            guard cells.indices.contains(row), cells[row].indices.contains(column) else { return nil }
            columns = parsedColumns
            var fragment = AttributedString(parsed[run.range])
            fragment.presentationIntent = nil
            cells[row][column].append(fragment)
        }
        guard columns.count == columnCount else { return nil }
        alignments = columns.map(\.alignment)
        rows = cells
    }
}

enum CoachMarkdownBlock {
    case text(String)
    case table(CoachMarkdownTable)

    // Isolate table blocks for Foundation's block parser while leaving other Markdown
    // with the existing inline renderer and preserving its original line breaks.
    static func split(_ source: String) -> [Self] {
        guard source.contains("|"), source.contains("-") else { return [.text(source)] }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var blocks: [Self] = []
        var fence: String?
        var index = 0
        var textStart = 0

        while index + 1 < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if let openFence = fence {
                if line.hasPrefix(openFence), line.allSatisfy({ $0 == openFence.first }) { fence = nil }
                index += 1
                continue
            }
            if let marker = line.first, marker == "`" || marker == "~" {
                let prefix = line.prefix { $0 == marker }
                if prefix.count >= 3 {
                    fence = String(prefix)
                    index += 1
                    continue
                }
            }
            guard let (table, end) = table(in: lines, at: index) else {
                index += 1
                continue
            }
            appendText(lines[textStart..<index], to: &blocks)
            blocks.append(.table(table))
            index = end
            textStart = end
        }
        guard !blocks.isEmpty else { return [.text(source)] }
        appendText(lines[textStart...], to: &blocks)
        return blocks
    }

    private static func appendText(_ lines: ArraySlice<String>, to blocks: inout [Self]) {
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !text.isEmpty { blocks.append(.text(text)) }
    }

    private static func table(in lines: [String], at start: Int) -> (CoachMarkdownTable, Int)? {
        guard let columns = columnCount(in: lines[start]), lines[start + 1].contains("-"),
              columnCount(in: lines[start + 1]) == columns else { return nil }
        var end = start + 2
        while end < lines.count, let count = columnCount(in: lines[end]) {
            // Foundation pads or truncates uneven rows. Preserve their original text instead.
            guard count == columns else { return nil }
            end += 1
        }
        let source = lines[start..<end].joined(separator: "\n")
        guard let table = CoachMarkdownTable(source: source, rowCount: end - start - 1, columnCount: columns) else {
            return nil
        }
        return (table, end)
    }

    private static func columnCount(in line: String) -> Int? {
        let row = line.trimmingCharacters(in: .whitespaces)
        guard let last = row.indices.last else { return nil }
        var columns = 1
        var hasDelimiter = false
        var escaped = false
        for index in row.indices {
            let character = row[index]
            if character == "|", !escaped {
                hasDelimiter = true
                if index != row.startIndex && index != last { columns += 1 }
            }
            escaped = character == "\\" && !escaped
        }
        return hasDelimiter ? columns : nil
    }
}

struct CoachMarkdownContent: View {
    let text: String

    var body: some View {
        let blocks = CoachMarkdownBlock.split(text)
        if blocks.count == 1, case .text(let text) = blocks[0] {
            Text(coachMarkdown: text)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks.indices, id: \.self) { index in
                    switch blocks[index] {
                    case .text(let text): Text(coachMarkdown: text)
                    case .table(let table): CoachMarkdownTableView(table: table)
                    }
                }
            }
        }
    }
}

private struct CoachMarkdownTableView: View {
    let table: CoachMarkdownTable
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var scrollColumnWidth: CGFloat = 132

    var body: some View {
        Group {
            if table.alignments.count > 3 || (dynamicTypeSize.isAccessibilitySize && table.alignments.count > 1) {
                ScrollView(.horizontal) { grid(columnWidth: scrollColumnWidth) }
            } else {
                grid(columnWidth: nil)
            }
        }
        .background(PulseColors.cardSoft, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PulseColors.borderSubtle, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private func grid(columnWidth: CGFloat?) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(table.rows.indices, id: \.self) { row in
                if row > 0 {
                    Divider().gridCellUnsizedAxes(.horizontal).accessibilityHidden(true)
                }
                GridRow(alignment: .top) {
                    ForEach(table.alignments.indices, id: \.self) { column in
                        cell(row: row, column: column, width: columnWidth)
                    }
                }
            }
        }
    }

    private func cell(row: Int, column: Int, width: CGFloat?) -> some View {
        let value = table.rows[row][column]
        return cellText(value)
            .font(PulseFont.footnote.weight(row == 0 ? .semibold : .regular))
            .foregroundStyle(PulseColors.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: width, maxWidth: width ?? .infinity, alignment: alignment(for: column))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .accessibilityAddTraits(row == 0 ? .isHeader : [])
            .accessibilityHint(Text(verbatim: row == 0 ? "" : String(table.rows[0][column].characters)))
    }

    @ViewBuilder
    private func cellText(_ value: AttributedString) -> some View {
        if value.characters.isEmpty {
            Text(verbatim: " ").accessibilityLabel("Empty cell")
        } else {
            Text(coachAttributed: value)
        }
    }

    private func alignment(for column: Int) -> Alignment {
        switch table.alignments[column] {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }
}
