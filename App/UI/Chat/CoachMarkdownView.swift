import SwiftUI

/// Antworttext mit Listen, Fett und kleinen Tabellen. `Equatable`, damit beim
/// Einlaufen nur der letzte Abschnitt neu gezeichnet wird.
struct CoachMarkdownView: View, Equatable {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(ChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(_ block: ChatMarkdown.Block) -> some View {
        switch block {
        case .paragraph(let text):
            line(text)
        case .heading(let text):
            line(text).font(.headline).accessibilityAddTraits(.isHeader)
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                line(text)
            }
            .padding(.leading, CGFloat(level) * 18)
            .accessibilityElement(children: .combine)
        case .quote(let text):
            line(text)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.stroke).frame(width: 3) }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.callout.monospaced()).padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardElevated))
        case .table(let header, let rows):
            CoachTableView(header: header, rows: rows)
        case .rule:
            Rectangle().fill(Theme.stroke).frame(height: 1).accessibilityHidden(true)
        }
    }

    private func line(_ text: String) -> some View {
        Text(ChatMarkdown.inline(text))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CoachTableView: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        // Passt die Tabelle nicht in die Breite, lässt sie sich schieben.
        ViewThatFits(in: .horizontal) {
            grid
            ScrollView(.horizontal) { grid }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    Text(ChatMarkdown.inline(cell)).fontWeight(.semibold).foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityHidden(true)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Divider().overlay(Theme.stroke).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        Text(ChatMarkdown.inline(cell))
                            .accessibilityLabel("\(plain(header[column])): \(plain(cell))")
                    }
                }
            }
        }
        .font(.subheadline)
        .monospacedDigit()
        .fixedSize(horizontal: true, vertical: false)
        .padding(12)
    }

    private func plain(_ text: String) -> String { String(ChatMarkdown.inline(text).characters) }
}
