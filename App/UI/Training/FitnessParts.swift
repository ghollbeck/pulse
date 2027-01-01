import Charts
import SwiftUI

// Bausteine des Fitness-Tabs: Badges, Kurve, Zeiten.

// MARK: - Badges

struct FitnessBadge: View {
    let text: String
    var symbol: String?
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.footnote).accessibilityHidden(true) }
                Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .foregroundStyle(active ? Theme.bg : Theme.textPrimary)
            .background(Capsule().fill(active ? Theme.textPrimary : Theme.card))
            .overlay(Capsule().strokeBorder(active ? .clear : Theme.stroke, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Leise Auswahl in einer Karte: welcher Wert im Diagramm steht.
struct MeasureChip: View {
    let text: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(Capsule().fill(active ? Theme.cardElevated : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Eine Zeile Badges, die bis an den Bildschirmrand scrollt.
struct BadgeRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }.padding(.horizontal, 16)
        }
        // Zugeklappt liegt rechts vom Inhalt des iPhone Duo die Uhr.
        .clipped()
        .padding(.horizontal, -16)
    }
}

/// Badges, die in die nächste Zeile umbrechen.
struct BadgeFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = frames(width, subviews)
        return CGSize(width: width.isFinite ? width : frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            defer { x += size.width + spacing; row = max(row, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

// MARK: - Kurve

extension FitnessMeasure {
    func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .sessions: return de ? "Pro Woche" : "Per week"
        case .weeklyMinutes: return de ? "Zeit pro Woche" : "Time per week"
        case .duration: return de ? "Dauer" : "Duration"
        case .distance: return de ? "Strecke" : "Distance"
        case .pace: return "Pace"
        case .heartRate: return de ? "Ø Puls" : "Avg heart rate"
        case .strain: return "Strain"
        case .oneRepMax: return de ? "Geschätztes Maximum" : "Estimated max"
        case .weight: return de ? "Gewicht" : "Weight"
        case .reps: return de ? "Wiederholungen" : "Reps"
        case .volume: return de ? "Bewegt" : "Volume"
        }
    }

    func text(_ value: Double, _ language: PulseLanguage) -> String {
        switch self {
        case .sessions: return TrainingFormat.number(value, language) + "×"
        case .weeklyMinutes: return Fmt.hm(value) + " h"
        case .duration: return value >= 59.5 ? Fmt.hm(value) + " h" : TrainingFormat.duration(value >= 10 ? value.rounded() * 60 : value * 60)
        case .distance: return TrainingFormat.number(value / 1000, language, 1) + " km"
        case .pace: return Fmt.hm(value) + " /km"
        case .heartRate: return "\(Int(value.rounded())) bpm"
        case .strain: return TrainingFormat.number(value, language)
        case .oneRepMax, .weight: return TrainingFormat.number(value, language) + " kg"
        case .reps: return "\(Int(value))"
        case .volume: return value >= 10_000 ? TrainingFormat.number(value / 1000, language) + " t" : TrainingFormat.number(value, language, 0) + " kg"
        }
    }

    /// Kurz genug für die Achse.
    func axis(_ value: Double, _ language: PulseLanguage) -> String {
        switch self {
        case .weeklyMinutes: return TrainingFormat.number(value / 60, language) + " h"
        case .duration: return TrainingFormat.number(value, language) + " min"
        case .distance: return TrainingFormat.number(value / 1000, language) + " km"
        case .pace: return Fmt.hm(value)
        case .volume: return TrainingFormat.number(value / 1000, language) + " t"
        case .oneRepMax, .weight: return TrainingFormat.number(value, language) + " kg"
        default: return TrainingFormat.number(value, language)
        }
    }
}

/// Fortschritt als Kurve, offen auf der Woche und mit zwei Fingern bis auf Jahre.
/// Wochensummen zeigen in der Nähe die einzelnen Tage.
struct FitnessCurveCard: View {
    @Environment(AppModel.self) private var model
    let curves: [FitnessCurve]
    let viewport: ZoomViewport
    @Binding var measure: FitnessMeasure?

    var body: some View {
        if let curve = curves.first(where: { $0.measure == measure }) ?? curves.first {
            SectionCard(model.loc("Fortschritt", "Progress")) {
                VStack(alignment: .leading, spacing: 12) {
                    if curves.count > 1 { measures(curve.measure) }
                    DailyRangeBar(viewport: viewport)
                    ZoomChart(
                        content: content(curve), viewport: viewport, height: 180,
                        accessibilityName: curve.measure.label(model.language)
                    )
                    .overlay { FitnessEmptyWindow(curve: curve, viewport: viewport) }
                    .id(curve.measure)
                    FitnessChange(curve: curve, viewport: viewport)
                }
            }
        }
    }

    private func measures(_ active: FitnessMeasure) -> some View {
        BadgeRow {
            ForEach(curves) { curve in
                MeasureChip(text: curve.measure.label(model.language), active: curve.measure == active) { measure = curve.measure }
            }
        }
    }

    private func content(_ curve: FitnessCurve) -> ZoomChartContent {
        let measure = curve.measure
        let language = model.language
        // Eine schnellere Pace steht oben: negativ gezeichnet, positiv beschriftet.
        let sign: Double = measure.lowerIsBetter ? -1 : 1
        let pairs = curve.points.map { (key: $0.day, value: $0.value * sign) }
        var series = ZoomSeries(
            id: measure.rawValue, name: measure.label(language), color: Theme.strainBlue,
            style: measure.isWeekly ? .bars : .line(area: true),
            lods: measure.isWeekly
                ? [
                    ChartLOD(unit: .day, maxSpan: 24 * ChartMath.day, points: ChartBuilder.days(curve.daily.map { (key: $0.day, value: $0.value) })),
                    ChartLOD(unit: .week, maxSpan: .infinity, points: ChartBuilder.weeks(pairs)),
                ]
                // Wer einmal die Woche trainiert, soll trotzdem eine Linie sehen.
                : [
                    ChartLOD(unit: .day, maxSpan: 200 * ChartMath.day, points: ChartBuilder.days(pairs, maxGapDays: 60)),
                    ChartLOD(unit: .week, maxSpan: .infinity, points: ChartBuilder.weeks(pairs)),
                ],
            format: { measure.text($0 * sign, language) }
        )
        if measure.isWeekly {
            series.summed = [.day]
            series.openFrom = DayKey.date(from: TrainingAnalyzer.monday(of: DayKey.today()))?.timeIntervalSinceReferenceDate
        }
        let typical = abs(Stats.mean(pairs.map(\.value)))
        let minimum = measure == .sessions ? 2 : max(typical * 0.1, 1)
        return ZoomChartContent(
            series: [series],
            domain: .fitted(minimum: minimum, floor: measure.lowerIsBetter ? nil : 0),
            // Halbe Einheiten gibt es nicht.
            axisFormat: { measure == .sessions && $0 != $0.rounded() ? "" : measure.axis($0 * sign, language) }
        )
    }
}

/// Hinweis, wenn im sichtbaren Fenster nichts liegt.
private struct FitnessEmptyWindow: View {
    @Environment(AppModel.self) private var model
    let curve: FitnessCurve
    let viewport: ZoomViewport

    var body: some View {
        let window = viewport.settledWindow
        let isEmpty = !(curve.measure.isWeekly ? curve.daily : curve.points).contains { point in
            guard let day = DayKey.date(from: point.day)?.timeIntervalSinceReferenceDate else { return false }
            return day + ChartMath.day > window.start && day < window.end
        }
        if isEmpty {
            Text(model.loc("Nichts in diesem Zeitraum.", "Nothing in this period."))
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Theme.card))
                .allowsHitTesting(false)
        }
    }
}

/// Veränderung im sichtbaren Zeitraum, sobald genug Werte darin liegen.
private struct FitnessChange: View {
    @Environment(AppModel.self) private var model
    let curve: FitnessCurve
    let viewport: ZoomViewport

    var body: some View {
        let start = DayKey.string(from: Date(timeIntervalSinceReferenceDate: viewport.settledWindow.start))
        if let change = curve.since(start).change, abs(change) >= 1 {
            let better = (change > 0) != curve.measure.lowerIsBetter
            // Puls und Belastung sind weder gut noch schlecht.
            let neutral = curve.measure == .heartRate || curve.measure == .strain
            let day = Fmt.dayShort(start)
            Label(
                model.loc("\(Int(abs(change).rounded())) % seit \(day)", "\(Int(abs(change).rounded())) % since \(day)"),
                systemImage: change > 0 ? "arrow.up.right" : "arrow.down.right"
            )
            .font(.footnote.weight(.semibold))
            .foregroundStyle(neutral ? Theme.textSecondary : better ? Theme.green : Theme.orange)
            .accessibilityLabel(model.loc("\(Int(change.rounded())) Prozent seit \(day)", "\(Int(change.rounded())) percent since \(day)"))
        }
    }
}

enum FitnessAxis {
    @AxisContentBuilder
    static func dates(_ language: PulseLanguage) -> some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
            AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: language.localeIdentifier)))
        }
    }
}

// MARK: - Wann

/// Jeder Strich ist eine Einheit: waagerecht der Tag, senkrecht die Uhrzeit.
struct TrainingTimesChart: View {
    @Environment(AppModel.self) private var model
    let sessions: [FitnessSession]
    let viewport: ZoomViewport

    var body: some View {
        let window = viewport.settledWindow
        let range = Date(timeIntervalSinceReferenceDate: window.start)...Date(timeIntervalSinceReferenceDate: window.end)
        let timed = sessions.filter { $0.start.map(range.contains) ?? false }
        if timed.isEmpty {
            Text(model.loc("Keine Uhrzeiten in diesem Zeitraum.", "No times in this period."))
                .font(.footnote).foregroundStyle(Theme.textSecondary)
        } else {
            chart(timed, range)
        }
    }

    private func chart(_ timed: [FitnessSession], _ range: ClosedRange<Date>) -> some View {
        let hours = timed.flatMap { session -> [Double] in let from = session.startHour ?? 0; return [from, end(session, from)] }
        let top = max(0, floor((hours.min() ?? 6) / 3) * 3), bottom = min(24, ceil((hours.max() ?? 21) / 3) * 3)
        return Chart(timed) { session in
            let from = session.startHour ?? 0
            // In der Mitte des Tages, damit der erste nicht am Rand klebt.
            let day = (DayKey.date(from: session.day) ?? Date()).addingTimeInterval(12 * 3600)
            // Nach oben gezählt, damit der Morgen oben steht.
            RuleMark(x: .value("d", day), yStart: .value("a", -from), yEnd: .value("b", -end(session, from)))
                .lineStyle(StrokeStyle(lineWidth: 6, lineCap: .round))
                .foregroundStyle(Theme.strainBlue)
        }
        .chartXScale(domain: range)
        .chartYScale(domain: -bottom - 0.5 ... -top + 0.5)
        .chartXAxis { FitnessAxis.dates(model.language) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: Array(stride(from: -bottom, through: -top, by: bottom - top > 12 ? 6 : 3))) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel { if let hour = value.as(Double.self) { Text(String(format: "%02d:00", Int(-hour))) } }
            }
        }
        .frame(height: 150)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.loc("Uhrzeiten von \(timed.count) Einheiten", "Times of \(timed.count) sessions"))
    }

    /// Ohne bekanntes Ende nur ein Punkt; über Mitternacht endet der Strich um 24 Uhr.
    private func end(_ session: FitnessSession, _ from: Double) -> Double {
        guard let start = session.start, let end = session.end else { return from + 0.05 }
        return min(24, from + max(0.05, end.timeIntervalSince(start) / 3600))
    }
}

struct FitnessSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: FitnessSession

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.sports.first?.symbol ?? "dumbbell.fill").foregroundStyle(Theme.strainBlue).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(when).font(.caption).foregroundStyle(Theme.textPrimary)
                if !details.isEmpty { Text(details).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        let sports = session.sports.map { $0.label(model.language) }.joined(separator: " + ")
        guard let logged = session.logged else { return sports }
        if let title = logged.title, !title.isEmpty { return title }
        return session.sports == [.gym] ? "Gym · " + logged.displayTitle(model.language) : sports
    }

    private var when: String {
        let day = Fmt.dayShort(session.day)
        guard let start = session.start else { return day }
        return day + " · " + Fmt.clock(start) + (session.end.map { "–" + Fmt.clock($0) } ?? "")
    }

    private var details: String {
        var parts: [String] = []
        if let minutes = session.totalMinutes { parts.append(FitnessMeasure.duration.text(minutes, model.language)) }
        let meters = session.meters.values.reduce(0, +)
        if meters >= 100 { parts.append(FitnessMeasure.distance.text(meters, model.language)) }
        if let volume = session.logged?.volume, volume > 0 { parts.append(FitnessMeasure.volume.text(volume, model.language)) }
        if let heart = session.averageHR { parts.append("Ø \(Int(heart.rounded())) bpm") }
        if let strain = session.strain, strain > 0 { parts.append("Strain \(TrainingFormat.number(strain, model.language))") }
        return parts.joined(separator: " · ")
    }
}
