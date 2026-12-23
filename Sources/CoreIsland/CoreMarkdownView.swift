import AppKit
import SwiftUI

enum CoreMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case unorderedList([String])
    case orderedList(start: Int, items: [String])
    case table(headers: [String], rows: [[String]])
    case code(language: String?, text: String)
    case quote(String)
    case divider
}

enum CoreMarkdownParser {
    static func parse(_ source: String) -> [CoreMarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n",
            omittingEmptySubsequences: false
        ).map(String.init)
        var blocks: [CoreMarkdownBlock] = []
        var paragraph: [String] = []
        var index = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll(keepingCapacity: true)
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                index += 1
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                blocks.append(.code(language: language.isEmpty ? nil : language, text: code.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.divider)
                index += 1
                continue
            }

            if let heading = heading(from: trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if index + 1 < lines.count,
               let headers = tableCells(from: line),
               isTableSeparator(lines[index + 1], expectedColumns: headers.count) {
                flushParagraph()
                index += 2
                var rows: [[String]] = []
                while index < lines.count,
                      let cells = tableCells(from: lines[index]),
                      !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(normalizeTableRow(cells, columnCount: headers.count))
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if unorderedItem(from: trimmed) != nil {
                flushParagraph()
                var items: [String] = []
                while index < lines.count, let item = unorderedItem(from: lines[index].trimmingCharacters(in: .whitespaces)) {
                    items.append(item)
                    index += 1
                }
                blocks.append(.unorderedList(items))
                continue
            }

            if let first = orderedItem(from: trimmed) {
                flushParagraph()
                var items = [first.text]
                let start = first.number
                index += 1
                while index < lines.count, let item = orderedItem(from: lines[index].trimmingCharacters(in: .whitespaces)) {
                    items.append(item.text)
                    index += 1
                }
                blocks.append(.orderedList(start: start, items: items))
                continue
            }

            if trimmed.hasPrefix("> ") {
                flushParagraph()
                var quote: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix("> ") else { break }
                    quote.append(String(candidate.dropFirst(2)))
                    index += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
                continue
            }

            paragraph.append(line)
            index += 1
        }

        flushParagraph()
        return blocks
    }

    private static func heading(from line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            guard character == "#", level < 6 else { break }
            level += 1
        }
        guard level > 0, line.dropFirst(level).first == " " else { return nil }
        return (level, String(line.dropFirst(level + 1)))
    }

    private static func unorderedItem(from line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return nil
    }

    private static func orderedItem(from line: String) -> (number: Int, text: String)? {
        guard let space = line.firstIndex(of: " ") else { return nil }
        let marker = line[..<space]
        guard marker.last == ".", let number = Int(marker.dropLast()) else { return nil }
        return (number, String(line[line.index(after: space)...]))
    }

    private static func tableCells(from line: String) -> [String]? {
        var content = line.trimmingCharacters(in: .whitespaces)
        guard content.contains("|") else { return nil }
        if content.first == "|" { content.removeFirst() }
        if content.last == "|" { content.removeLast() }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        var insideCode = false
        for character in content {
            if escaped {
                cell.append(character)
                escaped = false
                continue
            }
            if character == "\\" {
                cell.append(character)
                escaped = true
                continue
            }
            if character == "`" {
                insideCode.toggle()
                cell.append(character)
                continue
            }
            if character == "|", !insideCode {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
                continue
            }
            cell.append(character)
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells.count >= 2 ? cells : nil
    }

    private static func isTableSeparator(_ line: String, expectedColumns: Int) -> Bool {
        guard let cells = tableCells(from: line), cells.count == expectedColumns else { return false }
        return cells.allSatisfy { value in
            var marker = value.trimmingCharacters(in: .whitespaces)
            if marker.first == ":" { marker.removeFirst() }
            if marker.last == ":" { marker.removeLast() }
            return marker.count >= 3 && marker.allSatisfy { $0 == "-" }
        }
    }

    private static func normalizeTableRow(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        return Array(cells.prefix(columnCount - 1)) + [cells.dropFirst(columnCount - 1).joined(separator: " | ")]
    }
}

struct CoreMarkdownView: View {
    let source: String
    @State private var hovering = false

    private var blocks: [CoreMarkdownBlock] {
        CoreMarkdownParser.parse(source)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)

            if hovering {
                copyButton(source, label: "Copy message")
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy message") { copy(source) }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder
    private func blockView(_ block: CoreMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            inlineText(text)
                .font(.system(size: headingSize(level), weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .padding(.top, level == 1 ? 3 : 1)
        case .paragraph(let text):
            inlineText(text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineSpacing(3)
        case .unorderedList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(.white.opacity(0.58))
                            .frame(width: 4, height: 4)
                        inlineText(item)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineSpacing(3)
                    }
                }
            }
            .padding(.leading, 4)
        case .orderedList(let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("\(start + offset).")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                            .frame(minWidth: 20, alignment: .trailing)
                        inlineText(item)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineSpacing(3)
                    }
                }
            }
        case .table(let headers, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    tableRow(headers, isHeader: true)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        tableRow(row, isHeader: false)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.75)
            }
        case .code(let language, let text):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(language?.uppercased() ?? "CODE")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.34))
                    Spacer(minLength: 0)
                    copyButton(text, label: "Copy code")
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(.white.opacity(0.025))

                ScrollView(.horizontal) {
                    Text(text)
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineSpacing(3)
                        .padding(12)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .scrollIndicators(.automatic)
            }
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.75)
            }
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(width: 2)
                inlineText(text)
                    .font(.system(size: 13.5, weight: .medium))
                    .italic()
                    .foregroundStyle(.white.opacity(0.66))
                    .lineSpacing(3)
            }
        case .divider:
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 0.5)
                .padding(.vertical, 3)
        }
    }

    private func tableRow(_ cells: [String], isHeader: Bool) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { offset, cell in
                inlineText(cell)
                    .font(.system(size: isHeader ? 11.5 : 12.5, weight: isHeader ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(isHeader ? 0.78 : 0.66))
                    .lineSpacing(2)
                    .frame(minWidth: 112, maxWidth: 220, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, isHeader ? 9 : 8)
                    .background(isHeader ? Color.white.opacity(0.04) : Color.clear)
                    .overlay(alignment: .trailing) {
                        if offset < cells.count - 1 {
                            Rectangle()
                                .fill(.white.opacity(0.055))
                                .frame(width: 0.5)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(.white.opacity(isHeader ? 0.085 : 0.04))
                            .frame(height: 0.5)
                    }
            }
        }
    }

    private func inlineText(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        guard let attributed = try? AttributedString(markdown: value, options: options) else {
            return Text(value)
        }
        return Text(attributed)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 20
        case 2: 17
        case 3: 15
        default: 13.5
        }
    }

    private func copyButton(_ value: String, label: String) -> some View {
        Button { copy(value) } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.46))
                .frame(width: 26, height: 24)
                .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
