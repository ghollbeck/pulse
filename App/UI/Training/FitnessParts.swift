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

/// Eine Zeile Badges, die bis an den Bildschirmrand scrollt.
struct BadgeRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }.padding(.horizontal, 16)
        }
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

// MARK: - Zeitraum

enum FitnessRange: Int, CaseIterable, Identifiable {
    case month = 30, quarter = 91, year = 365, all = 0
    var id: Int { rawValue }

    /// `nil` heißt alles.
    var start: String? { self == .all ? nil : DayKey.addDays(DayKey.today(), -rawValue) }

    func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .month: return de ? "1 M" : "1M"
        case .quarter: return de ? "3 M" : "3M"
        case .year: return de ? "1 J" : "1Y"
        case .all: return de ? "Alles" : "All"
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
        case .sessions: return "\(Int(value))×"
        case .weeklyMinutes: return Fmt.hm(value) + " h"
        case .duration: return value >= 59.5 ? Fmt.hm(value) + " h" : TrainingFormat.duration(value >= 10 ? value.rounded() * 60 : value * 60)
        case .distance: return TrainingFormat.number(value / 1000, language, 1) + " km"
        case .pace: return Fmt.hm(value / 60) + " /km"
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
        case .pace: return Fmt.hm(value / 60)
        case .volume: return TrainingFormat.number(value / 1000, language) + " t"
        case .oneRepMax, .weight: return TrainingFormat.number(value, language) + " kg"
        default: return TrainingFormat.number(value, language)
        }
    }
}

/// Fortschritt als Kurve. Halten und Ziehen liest einzelne Werte ab.
struct FitnessCurveCard: View {
    @Environment(AppModel.self) private var model
    let curves: [FitnessCurve]
    @Binding var range: FitnessRange
    @Binding var measure: FitnessMeasure?
    @State private var selected: Date?

    var body: some View {
        if let full = curves.first(where: { $0.measure == measure }) ?? curves.first {
            let curve = range.start.map(full.since) ?? full
            SectionCard(model.loc("Fortschritt", "Progress")) {
                VStack(alignment: .leading, spacing: 16) {
                    if curves.count > 1 { measures(full.measure) }
                    header(curve)
                    if curve.points.count > 1 {
                        chart(curve)
                    } else {
                        Text(curve.points.isEmpty
                            ? model.loc("Nichts in diesem Zeitraum.", "Nothing in this period.")
                            : curve.measure.isWeekly
                                ? model.loc("Deine Kurve beginnt nächste Woche.", "Your curve starts next week.")
                                : model.loc("Ab dem zweiten Mal siehst du hier deine Kurve.", "Your curve starts with the second time."))
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    Picker(model.loc("Zeitraum", "Period"), selection: $range) {
                        ForEach(FitnessRange.allCases) { Text($0.label(model.language)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    private func measures(_ active: FitnessMeasure) -> some View {
        BadgeRow {
            ForEach(curves) { curve in
                Button { measure = curve.measure; selected = nil } label: {
                    Text(curve.measure.label(model.language))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(curve.measure == active ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 12).frame(minHeight: 32)
                        .background(Capsule().fill(curve.measure == active ? Theme.cardElevated : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(curve.measure == active ? .isSelected : [])
            }
        }
    }

    private func header(_ curve: FitnessCurve) -> some View {
        let point = nearest(curve) ?? curve.points.last
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(point.map { curve.measure.text($0.value, model.language) } ?? "–")
                    .font(.system(size: 32, weight: .bold, design: .rounded)).foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                Text(point.map { caption($0, curve) } ?? " ").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if let change = curve.change, abs(change) >= 1 {
                let better = (change > 0) != curve.measure.lowerIsBetter
                // Puls und Belastung sind weder gut noch schlecht.
                let neutral = curve.measure == .heartRate || curve.measure == .strain
                Label("\(Int(abs(change).rounded())) %", systemImage: change > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(neutral ? Theme.textSecondary : better ? Theme.green : Theme.orange)
                    .accessibilityLabel(model.loc("\(Int(change.rounded())) Prozent im Zeitraum", "\(Int(change.rounded())) percent over the period"))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func caption(_ point: FitnessCurve.Point, _ curve: FitnessCurve) -> String {
        guard curve.measure.isWeekly else { return Fmt.dayShort(point.day) }
        if point.day == TrainingAnalyzer.monday(of: DayKey.today()) { return model.loc("Diese Woche", "This week") }
        return model.loc("Woche ab ", "Week of ") + Fmt.dayShort(point.day)
    }

    private func nearest(_ curve: FitnessCurve) -> FitnessCurve.Point? {
        guard let selected else { return nil }
        return curve.points.min { distance($0, selected) < distance($1, selected) }
    }

    private func distance(_ point: FitnessCurve.Point, _ date: Date) -> Double { abs(self.date(point.day).timeIntervalSince(date)) }
    private func date(_ day: String) -> Date { DayKey.date(from: day) ?? Date() }

    private func chart(_ curve: FitnessCurve) -> some View {
        let values = curve.points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 1
        // Wochensummen beginnen bei null, alles andere zeigt den Unterschied.
        let pad = max((high - low) * 0.15, high * 0.02, 0.5)
        let domain = curve.measure.isWeekly ? 0...max(high * 1.1, 1) : max(0, low - pad)...(high + pad)
        // Eine schnellere Pace steht oben.
        let flip: (Double) -> Double = { curve.measure.lowerIsBetter ? domain.upperBound + domain.lowerBound - $0 : $0 }
        let color = Theme.strainBlue
        // Die laufende Woche ist noch nicht fertig und steht deshalb nur als Punkt da.
        let open = curve.measure.isWeekly ? curve.points.last : nil
        return Chart {
            if let open {
                PointMark(x: .value("d", date(open.day)), y: .value("v", open.value)).foregroundStyle(color.opacity(0.45)).symbolSize(50)
            }
            ForEach(Array((open == nil ? curve.points : curve.points.dropLast()).enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("d", date(point.day)), yStart: .value("0", domain.lowerBound), yEnd: .value("v", flip(point.value)))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.22), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("d", date(point.day)), y: .value("v", flip(point.value)))
                    .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
                if curve.points.count <= 24 {
                    PointMark(x: .value("d", date(point.day)), y: .value("v", flip(point.value))).foregroundStyle(color).symbolSize(22)
                }
            }
            if let point = nearest(curve) {
                RuleMark(x: .value("d", date(point.day))).foregroundStyle(Theme.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("d", date(point.day)), y: .value("v", flip(point.value))).foregroundStyle(Theme.textPrimary).symbolSize(60)
            }
        }
        .chartXSelection(value: $selected)
        .chartYScale(domain: domain)
        .chartXAxis { FitnessAxis.dates(model.language) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel { if let number = value.as(Double.self) { Text(curve.measure.axis(flip(number), model.language)) } }
            }
        }
        .frame(height: 180)
        .sensoryFeedback(.selection, trigger: nearest(curve))
        .accessibilityLabel(curve.measure.label(model.language))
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

    var body: some View {
        let timed = sessions.filter { $0.start != nil }
        let hours = timed.flatMap { session -> [Double] in let from = session.startHour ?? 0; return [from, end(session, from)] }
        let top = max(0, floor((hours.min() ?? 6) / 3) * 3), bottom = min(24, ceil((hours.max() ?? 21) / 3) * 3)
        Chart(timed) { session in
            let from = session.startHour ?? 0
            let day = DayKey.date(from: session.day) ?? Date()
            // Nach oben gezählt, damit der Morgen oben steht.
            RuleMark(x: .value("d", day), yStart: .value("a", -from), yEnd: .value("b", -end(session, from)))
                .lineStyle(StrokeStyle(lineWidth: 6, lineCap: .round))
                .foregroundStyle(Theme.strainBlue)
        }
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
