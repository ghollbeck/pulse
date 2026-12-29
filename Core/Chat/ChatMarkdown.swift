import Foundation

/// Zerlegt die Markdown-Teilmenge, die der Coach schreibt, in Blöcke. Muss mit
/// halbfertigem Text umgehen, weil die Antwort noch einläuft.
public enum ChatMarkdown {
    public enum Block: Hashable, Sendable {
        case paragraph(String)
        case heading(String)
        /// `marker` ist „•“ oder die Nummer.
        case item(marker: String, level: Int, text: String)
        case quote(String)
        case code(String)
        case table(header: [String], rows: [[String]])
        case rule
    }

    public static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmingCharacters(in: .whitespaces)
            index += 1
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("```") {
                flush()
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
            } else if line.hasPrefix("|"), index < lines.count, isDivider(lines[index]) {
                flush()
                let header = cells(line)
                index += 1
                var rows: [[String]] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let row = cells(lines[index])
                    rows.append((0..<header.count).map { $0 < row.count ? row[$0] : "" })
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
            } else if ["---", "***", "___"].contains(line) {
                flush()
                blocks.append(.rule)
            } else if let match = line.firstMatch(of: #/^#{1,6}\s+(.+)$/#) {
                flush()
                blocks.append(.heading(String(match.1)))
            } else if let match = line.firstMatch(of: #/^(?:[-*+•]|(\d{1,3})[.)])\s+(.+)$/#) {
                flush()
                let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                blocks.append(.item(marker: match.1.map { "\($0)." } ?? "•", level: min(indent / 2, 3), text: String(match.2)))
            } else if line.hasPrefix(">") {
                flush()
                blocks.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else if paragraph.isEmpty, raw.hasPrefix("  "), case .item(let marker, let level, let text)? = blocks.last {
                // Eingerückte Fortsetzung des Listenpunkts.
                blocks[blocks.count - 1] = .item(marker: marker, level: level, text: text + "\n" + line)
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    private static func isDivider(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.contains("-") && line.contains("|") && line.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var line = Substring(line.trimmingCharacters(in: .whitespaces))
        if line.hasPrefix("|") { line = line.dropFirst() }
        if line.hasSuffix("|") { line = line.dropLast() }
        return line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Fett, kursiv und Code. Links verlieren ihr Ziel: der Coach hat keine
    /// Websuche, Adressen wären erfunden.
    public static func inline(_ text: String) -> AttributedString {
        var source = text
        // Noch offenes Fett beim Einlaufen gleich fett zeigen.
        if source.components(separatedBy: "**").count.isMultiple(of: 2) { source += "**" }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: source, options: options) else { return AttributedString(text) }
        for run in result.runs where run.link != nil { result[run.range].link = nil }
        return result
    }
}
