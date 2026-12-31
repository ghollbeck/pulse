import Charts
import SwiftUI

extension CardTone {
    var color: Color {
        switch self {
        case .neutral: return Theme.textSecondary
        case .good: return Theme.green
        case .caution: return Theme.yellow
        case .bad: return Theme.red
        case .blue: return Theme.strainBlue
        case .purple: return Theme.sleepPurple
        case .teal: return Theme.teal
        case .orange: return Theme.orange
        }
    }
}

/// Eine Karte des Coachs, im Chat und im Gespräch per Stimme.
struct CoachCardView: View, Equatable {
    @Environment(AppModel.self) private var model
    let card: CoachCard

    static func == (a: Self, b: Self) -> Bool { a.card == b.card }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !heading.isEmpty {
                Text(heading)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            switch card {
            case .chart(let card): ChartCardView(card: card)
            case .flow(let card): FlowCardView(card: card)
            case .breakdown(let card): BreakdownCardView(card: card)
            case .scale(let card): ScaleCardView(card: card)
            case .stats(let card): StatsCardView(card: card)
            case .steps(let card): StepsCardView(card: card)
            case .weather(let card): WeatherCardView(card: card)
            case .workout(let card): WorkoutCardView(card: card)
            case .food(let card): FoodCardView(card: card)
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card).strokeBorder(Theme.stroke, lineWidth: 0.5)
        )
    }

    private var heading: String {
        switch card {
        case .weather, .workout, .food: return ""
        default: return card.title
        }
    }

    private var note: String? {
        switch card {
        case .chart(let card): return card.note
        case .flow(let card): return card.note
        case .breakdown(let card): return card.note
        case .scale(let card): return card.note
        default: return nil
        }
    }
}

// MARK: - Diagramm

private struct ChartCardView: View {
    @Environment(AppModel.self) private var model
    let card: ChartCard
    @State private var selectedDate: Date?
    @State private var selectedNumber: Double?
    @State private var selectedLabel: String?

    private struct Item: Identifiable {
        let id: Int
        let series: String
        let tone: CardTone
        let x: String
        let y: Double
        var date: Date { DayKey.date(from: x) ?? .distantPast }
        var number: Double { Double(x) ?? 0 }
    }

    private var items: [Item] {
        card.series.flatMap { series in series.points.map { (series, $0) } }.enumerated().map { index, entry in
            Item(id: index, series: entry.0.name, tone: entry.0.tone, x: entry.1.x, y: entry.1.y)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Group {
                switch card.axis {
                case .days:
                    Chart {
                        ForEach(items) { mark($0, x: .value("x", $0.date, unit: .day)) }
                        reference
                        if let selectedDate { RuleMark(x: .value("x", selectedDate, unit: .day)).foregroundStyle(Theme.stroke) }
                    }
                    .chartXSelection(value: $selectedDate)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisGridLine().foregroundStyle(Theme.stroke)
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: model.language.localeIdentifier)))
                        }
                    }
                case .numbers:
                    Chart {
                        ForEach(items) { mark($0, x: .value("x", $0.number)) }
                        reference
                        if let selectedNumber { RuleMark(x: .value("x", selectedNumber)).foregroundStyle(Theme.stroke) }
                    }
                    .chartXSelection(value: $selectedNumber)
                case .labels:
                    Chart {
                        ForEach(items) { mark($0, x: .value("x", $0.x)) }
                        reference
                    }
                    .chartXSelection(value: $selectedLabel)
                }
            }
            .chartForegroundStyleScale(domain: card.series.map(\.name), range: colors)
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel()
                }
            }
            .chartYScale(domain: .automatic(includesZero: card.style == .bar || card.style == .area))
            .frame(height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.title)
            .accessibilityValue(spoken)
        }
    }

    /// Gleiche Töne wären in einem Diagramm nicht zu unterscheiden.
    private var colors: [Color] {
        var used: Set<CardTone> = []
        return card.series.map { series in
            let tone = used.contains(series.tone) ? CardTone.allCases.first { !used.contains($0) } ?? series.tone : series.tone
            used.insert(tone)
            return tone.color
        }
    }

    private func mark<X: Plottable>(_ item: Item, x: PlottableValue<X>) -> some ChartContent {
        ChartCardMark(style: card.style, x: x, y: item.y, series: item.series, grouped: card.series.count > 1, dots: items.count <= 14)
    }

    @ChartContentBuilder
    private var reference: some ChartContent {
        if let line = card.reference {
            RuleMark(y: .value(line.label, line.value))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .foregroundStyle(Theme.textSecondary)
                .annotation(position: .top, alignment: .leading) {
                    Text("\(line.label) \(value(line.value))").font(.caption2).foregroundStyle(Theme.textSecondary)
                }
        }
    }

    /// Legende; beim Berühren stehen hier die Werte an dieser Stelle.
    private var header: some View {
        let picked = selection
        return VStack(alignment: .leading, spacing: 4) {
            if let picked { Text(picked.title).font(.caption).foregroundStyle(Theme.textSecondary) }
            if card.series.count > 1 || picked != nil {
                ForEach(Array(card.series.enumerated()), id: \.offset) { index, series in
                    HStack(spacing: 6) {
                        Circle().fill(colors[index]).frame(width: 8, height: 8)
                        Text(series.name).foregroundStyle(Theme.textSecondary)
                        if let y = picked?.values[index] { Text(value(y) + unit).fontWeight(.semibold).foregroundStyle(Theme.textPrimary) }
                    }
                    .font(.caption)
                }
            } else if !card.unit.isEmpty {
                Text(card.unit).font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityHidden(true)
    }

    private var unit: String { card.unit.isEmpty ? "" : " " + card.unit }

    private func value(_ y: Double) -> String { TrainingFormat.number(y, model.language, abs(y) < 10 ? 2 : abs(y) < 100 ? 1 : 0) }

    private var selection: (title: String, values: [Double?])? {
        let xs = card.series.flatMap(\.points).map(\.x)
        let x: String?
        switch card.axis {
        case .days: x = selectedDate.map(DayKey.string(from:)).flatMap { key in xs.min { distance($0, key) < distance($1, key) } }
        case .numbers: x = selectedNumber.flatMap { number in xs.min { abs((Double($0) ?? 0) - number) < abs((Double($1) ?? 0) - number) } }
        case .labels: x = selectedLabel
        }
        guard let x else { return nil }
        return (card.axis == .days ? Fmt.dayShort(x) : x, card.series.map { $0.points.first { $0.x == x }?.y })
    }

    private func distance(_ a: String, _ b: String) -> Int { abs(DayKey.distance(from: a, to: b) ?? .max) }

    private var spoken: String {
        card.series.map { series in
            guard let first = series.points.first, let last = series.points.last else { return series.name }
            return model.loc("\(series.name): von \(value(first.y)) bis \(value(last.y))\(unit)", "\(series.name): from \(value(first.y)) to \(value(last.y))\(unit)")
        }
        .joined(separator: ". ")
    }
}

private struct ChartCardMark<X: Plottable>: ChartContent {
    let style: ChartCard.Style
    let x: PlottableValue<X>
    let y: Double
    let series: String
    let grouped: Bool
    let dots: Bool

    var body: some ChartContent {
        switch style {
        case .bar:
            if grouped {
                BarMark(x: x, y: .value("y", y)).cornerRadius(3)
                    .foregroundStyle(by: .value("s", series)).position(by: .value("s", series))
            } else {
                BarMark(x: x, y: .value("y", y)).cornerRadius(3).foregroundStyle(by: .value("s", series))
            }
        case .scatter:
            PointMark(x: x, y: .value("y", y)).foregroundStyle(by: .value("s", series)).symbolSize(40)
        case .line:
            LineMark(x: x, y: .value("y", y)).foregroundStyle(by: .value("s", series)).interpolationMethod(.monotone)
            if dots { PointMark(x: x, y: .value("y", y)).foregroundStyle(by: .value("s", series)).symbolSize(26) }
        case .area:
            AreaMark(x: x, y: .value("y", y), stacking: .unstacked).foregroundStyle(by: .value("s", series)).opacity(0.18).interpolationMethod(.monotone)
            LineMark(x: x, y: .value("y", y)).foregroundStyle(by: .value("s", series)).interpolationMethod(.monotone)
        }
    }
}

// MARK: - Flussdiagramm

private struct NodeBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct FlowCardView: View {
    @Environment(AppModel.self) private var model
    let card: FlowCard

    var body: some View {
        let layers = card.layers
        VStack(spacing: 34) {
            ForEach(Array(layers.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .center, spacing: 10) {
                    ForEach(row) { node in
                        box(node, narrow: row.count > 2)
                            .anchorPreference(key: NodeBounds.self, value: .bounds) { [node.id: $0] }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        // Platz für Linien, die zurückführen.
        .padding(.trailing, card.edges.contains(where: isBack) ? 18 : 0)
        .backgroundPreferenceValue(NodeBounds.self) { anchors in
            GeometryReader { area in
                let frames = anchors.mapValues { area[$0] }
                ForEach(Array(card.edges.enumerated()), id: \.offset) { _, edge in
                    if let from = frames[edge.from], let to = frames[edge.to] {
                        let back = to.minY < from.maxY
                        FlowArrow(from: from, to: to, right: area.size.width - 6)
                            .stroke(Theme.textSecondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: back ? [4, 4] : []))
                    }
                }
            }
        }
        .overlayPreferenceValue(NodeBounds.self) { anchors in
            GeometryReader { area in
                let frames = anchors.mapValues { area[$0] }
                ForEach(Array(card.edges.enumerated()), id: \.offset) { _, edge in
                    if let label = edge.label, !label.isEmpty, let from = frames[edge.from], let to = frames[edge.to] {
                        Text(label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .background(Theme.card)
                            .position(FlowArrow(from: from, to: to, right: area.size.width - 6).labelPoint)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func isBack(_ edge: FlowCard.Edge) -> Bool {
        let level = Dictionary(card.layers.enumerated().flatMap { index, row in row.map { ($0.id, index) } }, uniquingKeysWith: { a, _ in a })
        return (level[edge.to] ?? 0) <= (level[edge.from] ?? 0)
    }

    private func box(_ node: FlowCard.Node, narrow: Bool) -> some View {
        let tint = node.tone == .neutral ? Theme.stroke : node.tone.color
        let shape = RoundedRectangle(cornerRadius: node.shape == .start || node.shape == .result ? 22 : node.shape == .decision ? 4 : 12, style: .continuous)
        return VStack(spacing: 2) {
            if node.shape == .decision {
                Image(systemName: "arrow.triangle.branch").font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            Text(node.label)
                .font((narrow ? Font.caption : .footnote).weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            if let detail = node.detail, !detail.isEmpty {
                Text(detail).font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, narrow ? 8 : 14)
        .padding(.vertical, 10)
        .frame(minWidth: 64, minHeight: 44)
        .background(shape.fill(node.tone == .neutral ? Theme.cardElevated.opacity(0.6) : tint.opacity(0.14)))
        .background(shape.fill(Theme.card))
        .overlay(shape.strokeBorder(tint, lineWidth: node.shape == .result ? 1.5 : 1))
    }

    private var spoken: String {
        let names = Dictionary(card.nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        return card.edges.map { edge in
            "\(names[edge.from] ?? "")\(edge.label.map { ", \($0)" } ?? "") → \(names[edge.to] ?? "")"
        }
        .joined(separator: ". ")
    }
}

/// Linie mit Pfeilspitze zwischen zwei Knoten; zurück läuft sie rechts außen.
private struct FlowArrow: Shape {
    let from: CGRect
    let to: CGRect
    let right: CGFloat

    private var isBack: Bool { to.minY < from.maxY }

    var labelPoint: CGPoint {
        if isBack { return CGPoint(x: right - 10, y: (from.midY + to.midY) / 2) }
        // Bei langen Linien nah am Anfang, sonst läge das Wort unter einem Knoten.
        let gap = min(to.minY - from.maxY, 34)
        let share = gap / 2 / max(to.minY - from.maxY, 1)
        return CGPoint(x: from.midX + (to.midX - from.midX) * share, y: from.maxY + gap / 2 - 1)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tip: CGPoint
        let angle: CGFloat
        if isBack {
            tip = CGPoint(x: to.maxX + 2, y: to.midY)
            angle = .pi
            let start = CGPoint(x: from.maxX, y: from.midY)
            path.move(to: start)
            path.addLine(to: CGPoint(x: right - 8, y: start.y))
            path.addQuadCurve(to: CGPoint(x: right, y: start.y - 8), control: CGPoint(x: right, y: start.y))
            path.addLine(to: CGPoint(x: right, y: tip.y + 8))
            path.addQuadCurve(to: CGPoint(x: right - 8, y: tip.y), control: CGPoint(x: right, y: tip.y))
            path.addLine(to: tip)
        } else {
            tip = CGPoint(x: to.midX, y: to.minY - 2)
            angle = .pi / 2
            let start = CGPoint(x: from.midX, y: from.maxY)
            let bend = (tip.y - start.y) / 2
            path.move(to: start)
            path.addCurve(to: tip, control1: CGPoint(x: start.x, y: start.y + bend), control2: CGPoint(x: tip.x, y: tip.y - bend))
        }
        for side in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x + 7 * cos(angle + side), y: tip.y + 7 * sin(angle + side)))
        }
        return path
    }
}

// MARK: - Zusammensetzung

private struct BreakdownCardView: View {
    @Environment(AppModel.self) private var model
    let card: BreakdownCard

    private static let shades: [CardTone] = [.blue, .teal, .purple, .orange, .good, .caution, .bad, .neutral]

    /// Neutrale oder doppelte Töne bekommen eine eigene Farbe.
    private var tones: [CardTone] {
        var used: Set<CardTone> = []
        return card.parts.map { part in
            let tone = part.tone == .neutral || used.contains(part.tone) ? Self.shades.first { !used.contains($0) } ?? .neutral : part.tone
            used.insert(tone)
            return tone
        }
    }

    var body: some View {
        let total = max(card.parts.reduce(0) { $0 + $1.value }, 0.0001)
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { area in
                HStack(spacing: 2) {
                    ForEach(Array(card.parts.enumerated()), id: \.offset) { index, part in
                        Rectangle().fill(tones[index].color)
                            .frame(width: max(3, (area.size.width - CGFloat(card.parts.count - 1) * 2) * part.value / total))
                    }
                }
            }
            .frame(height: 18)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
            ForEach(Array(card.parts.enumerated()), id: \.offset) { index, part in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(tones[index].color).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(part.label).font(.subheadline).foregroundStyle(Theme.textPrimary)
                        if let detail = part.detail { Text(detail).font(.caption).foregroundStyle(Theme.textSecondary) }
                    }
                    Spacer(minLength: 8)
                    Text(TrainingFormat.number(part.value, model.language) + (card.unit.isEmpty ? "" : " " + card.unit))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Skala

private struct ScaleCardView: View {
    @Environment(AppModel.self) private var model
    let card: ScaleCard

    var body: some View {
        let low = card.zones.map(\.from).min() ?? 0, high = max(card.zones.map(\.to).max() ?? 1, low + 0.0001)
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { area in
                func x(_ value: Double) -> CGFloat { area.size.width * min(1, max(0, (value - low) / (high - low))) }
                return ZStack(alignment: .topLeading) {
                    ForEach(Array(card.zones.enumerated()), id: \.offset) { _, zone in
                        RoundedRectangle(cornerRadius: 4).fill(zone.tone.color.opacity(0.75))
                            .frame(width: max(2, x(zone.to) - x(zone.from) - 2), height: 14)
                            .offset(x: x(zone.from) + 1, y: 14)
                    }
                    ForEach(Array(card.markers.enumerated()), id: \.offset) { _, marker in
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textPrimary)
                            .position(x: min(area.size.width - 6, max(6, x(marker.value))), y: 6)
                    }
                }
            }
            .frame(height: 28)
            .accessibilityHidden(true)
            ForEach(Array(card.markers.enumerated()), id: \.offset) { _, marker in
                HStack {
                    Label(marker.label, systemImage: "arrowtriangle.down.fill").labelStyle(.titleAndIcon).imageScale(.small)
                    Spacer()
                    Text(number(marker.value)).font(.system(.subheadline, design: .rounded).weight(.bold))
                }
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityElement(children: .combine)
            }
            ForEach(Array(card.zones.enumerated()), id: \.offset) { _, zone in
                let here = card.markers.first.map { $0.value >= zone.from && $0.value <= zone.to } ?? false
                HStack(spacing: 8) {
                    Circle().fill(zone.tone.color).frame(width: 8, height: 8)
                    Text(zone.label).fontWeight(here ? .semibold : .regular).foregroundStyle(here ? Theme.textPrimary : Theme.textSecondary)
                    Spacer()
                    Text("\(TrainingFormat.number(zone.from, model.language))–\(number(zone.to))").foregroundStyle(Theme.textSecondary)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func number(_ value: Double) -> String {
        TrainingFormat.number(value, model.language) + (card.unit.isEmpty ? "" : " " + card.unit)
    }
}

// MARK: - Kennzahlen

private struct StatsCardView: View {
    let card: StatsCard

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .topLeading)], alignment: .leading, spacing: 16) {
            ForEach(Array(card.stats.enumerated()), id: \.offset) { _, stat in
                VStack(alignment: .leading, spacing: 3) {
                    Text(stat.label).font(.caption).foregroundStyle(Theme.textSecondary)
                    Text(stat.value)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if let detail = stat.detail {
                        Text(detail).font(.caption.weight(.medium)).foregroundStyle(stat.tone.color)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Schritte

private struct StepsCardView: View {
    let card: StepsCardData

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(card.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(step.tone == .neutral ? Theme.textPrimary : step.tone.color)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(step.tone == .neutral ? Theme.cardElevated : step.tone.color.opacity(0.16)))
                        if index < card.steps.count - 1 { Rectangle().fill(Theme.stroke).frame(width: 2).frame(maxHeight: .infinity) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if let when = step.when { Text(when).font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary) }
                        Text(step.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                        if let detail = step.detail { Text(detail).font(.footnote).foregroundStyle(Theme.textSecondary) }
                    }
                    .padding(.top, step.when == nil ? 4 : 0)
                    .padding(.bottom, 16)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.bottom, -16)
    }
}

// MARK: - Wetter

private struct WeatherCardView: View {
    @Environment(AppModel.self) private var model
    let card: WeatherCard

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.place.isEmpty ? model.loc("Dein Standort", "Your location") : card.place)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    Text(degrees(card.temperature)).font(.system(size: 40, weight: .semibold, design: .rounded)).foregroundStyle(Theme.textPrimary)
                    Text(subtitle).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: Self.symbol(card.code, night: isNight(card.hours.first?.time)))
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 44))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(Array(card.hours.prefix(24).enumerated()), id: \.offset) { index, hour in
                        VStack(spacing: 7) {
                            Text(index == 0 ? model.loc("Jetzt", "Now") : String(hour.time.dropFirst(11).prefix(2)))
                                .font(.caption2).foregroundStyle(Theme.textSecondary)
                            Image(systemName: Self.symbol(hour.code, night: isNight(hour.time))).symbolRenderingMode(.multicolor).font(.body).frame(height: 22)
                            Text(degrees(hour.temperature)).font(.system(.footnote, design: .rounded).weight(.semibold)).foregroundStyle(Theme.textPrimary)
                            Text(rain(hour.rainChance) ?? " ").font(.caption2).foregroundStyle(Theme.strainBlue)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            let low = card.days.map(\.low).min() ?? 0, high = max(card.days.map(\.high).max() ?? 1, low + 1)
            VStack(spacing: 10) {
                ForEach(Array(card.days.enumerated()), id: \.offset) { index, day in
                    HStack(spacing: 10) {
                        Text(index == 0 ? model.loc("Heute", "Today") : Fmt.dayShort(day.date)).frame(width: 66, alignment: .leading).foregroundStyle(Theme.textPrimary)
                        Image(systemName: Self.symbol(day.code, night: false)).symbolRenderingMode(.multicolor).frame(width: 26)
                        Text(rain(day.rainChance) ?? "").font(.caption2).foregroundStyle(Theme.strainBlue).frame(width: 34, alignment: .leading)
                        Text(degrees(day.low)).foregroundStyle(Theme.textSecondary).frame(width: 34, alignment: .trailing)
                        GeometryReader { area in
                            Capsule().fill(Theme.cardElevated)
                            Capsule().fill(LinearGradient(colors: [Theme.strainBlue, Theme.orange], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(6, area.size.width * (day.high - day.low) / (high - low)))
                                .offset(x: area.size.width * (day.low - low) / (high - low))
                        }
                        .frame(height: 5)
                        Text(degrees(day.high)).foregroundStyle(Theme.textPrimary).frame(width: 34, alignment: .trailing)
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
            }
            Link("Open-Meteo.com", destination: URL(string: "https://open-meteo.com/")!)
                .font(.caption2).foregroundStyle(Theme.textSecondary)
        }
    }

    private var subtitle: String {
        var parts = [WeatherTool.sky(card.code, model.language)]
        if let feels = card.feelsLike { parts.append(model.loc("gefühlt ", "feels like ") + degrees(feels)) }
        if let wind = card.wind { parts.append("\(Int(wind.rounded())) km/h") }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func degrees(_ value: Double) -> String { "\(Int(value.rounded()))°" }
    private func rain(_ chance: Double?) -> String? { chance.flatMap { $0 >= 10 ? "\(Int($0.rounded())) %" : nil } }

    private func isNight(_ time: String?) -> Bool {
        guard let time, let day = card.days.first(where: { time.hasPrefix($0.date) }) ?? card.days.first, let rise = day.sunrise, let set = day.sunset else { return false }
        let clock = String(time.dropFirst(11).prefix(5))
        return clock < rise || clock >= set
    }

    static func symbol(_ code: Int, night: Bool) -> String {
        switch code {
        case 0: return night ? "moon.stars.fill" : "sun.max.fill"
        case 1, 2: return night ? "cloud.moon.fill" : "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61, 63: return "cloud.rain.fill"
        case 65, 80...82: return "cloud.heavyrain.fill"
        case 66, 67: return "cloud.sleet.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}

// MARK: - Eingetragenes Training

private struct WorkoutCardView: View {
    @Environment(AppModel.self) private var model
    let card: WorkoutCard

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Theme.green).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.change == .added ? model.loc("Eingetragen", "Logged") : model.loc("Korrigiert", "Updated"))
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                    Text(card.workout.displayTitle(model.language)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                }
                Spacer()
                Text(Fmt.dayShort(card.workout.day)).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            WorkoutRows(workout: card.workout, records: card.records)
            NavigationLink { TrainingView() } label: {
                HStack {
                    Text(model.loc("Zum Training", "Open training"))
                    Spacer()
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
