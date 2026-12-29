import SwiftUI

/// Abschnitt einer Skala; `upper` ist das Ende als Anteil 0–1.
struct VitalSegment: Identifiable {
    let id: Int
    let label: String
    let range: String
    let color: Color
    let upper: Double
}

/// Farbiger 270°-Bogen mit Stufen und Zeiger. Die aktive Stufe leuchtet, die
/// übrigen bleiben blass; ohne Wert fehlt der Zeiger.
struct VitalBandGauge<Center: View>: View {
    let segments: [VitalSegment]
    let fraction: Double?
    let activeIndex: Int?
    var lineWidth: CGFloat = 14
    @ViewBuilder var center: Center

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0

    private static var sweep: Double { 0.75 }

    var body: some View {
        ZStack {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                let lower = index == 0 ? 0 : segments[index - 1].upper
                let gap = 0.006
                Circle()
                    .trim(
                        from: Self.sweep * (lower + (index == 0 ? 0 : gap)),
                        to: Self.sweep * max(lower + gap, segment.upper - (index == segments.count - 1 ? 0 : gap))
                    )
                    .stroke(segment.color.opacity(index == activeIndex ? 1 : 0.24), style: StrokeStyle(lineWidth: lineWidth))
                    .rotationEffect(.degrees(135))
            }
            if fraction != nil {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    Circle()
                        .fill(Theme.textPrimary)
                        .overlay(Circle().strokeBorder(Theme.card, lineWidth: 3))
                        .frame(width: lineWidth + 8, height: lineWidth + 8)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2 - side / 2)
                        .rotationEffect(.degrees(shown * 270 - 135))
                }
            }
            center
        }
        .padding(lineWidth / 2 + 4)
        .onAppear { move(to: fraction ?? 0) }
        .onChange(of: fraction) { _, new in move(to: new ?? 0) }
    }

    private func move(to value: Double) {
        let target = value.isFinite ? Stats.clamp(value, 0, 1) : 0
        if reduceMotion {
            shown = target
        } else {
            withAnimation(.smooth(duration: 0.8)) { shown = target }
        }
    }
}

/// Dieselbe Skala als flacher Balken für Kacheln.
struct VitalBandBar: View {
    let segments: [VitalSegment]
    let fraction: Double?
    let activeIndex: Int?
    var height: CGFloat = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                        let lower = index == 0 ? 0 : segments[index - 1].upper
                        Capsule()
                            .fill(segment.color.opacity(index == activeIndex ? 1 : 0.24))
                            .frame(width: max(3, (geo.size.width - CGFloat(segments.count - 1) * 2) * CGFloat(segment.upper - lower)))
                    }
                }
                .frame(height: height)
                if let fraction, fraction.isFinite {
                    let knob = height + 6
                    Circle()
                        .fill(Theme.textPrimary)
                        .overlay(Circle().strokeBorder(Theme.card, lineWidth: 2))
                        .frame(width: knob, height: knob)
                        .offset(x: (geo.size.width - knob) * CGFloat(Stats.clamp(fraction, 0, 1)))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: fraction)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + 6)
        .accessibilityHidden(true)
    }
}

/// Stufen mit Wertebereichen; die aktuelle ist hervorgehoben.
struct VitalBandLegend: View {
    @Environment(AppModel.self) private var model
    let segments: [VitalSegment]
    let activeIndex: Int?

    var body: some View {
        VStack(spacing: 2) {
            // Höchste Stufe oben, wie auf der Skala.
            ForEach(Array(segments.enumerated().reversed()), id: \.element.id) { index, segment in
                let active = index == activeIndex
                HStack(spacing: 10) {
                    Circle().fill(segment.color).frame(width: 9, height: 9)
                    Text(segment.label)
                        .fontWeight(active ? .semibold : .regular)
                        .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(segment.range)
                        .monospacedDigit()
                        .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                }
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(active ? Theme.cardElevated : .clear)
                )
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, -10)
    }
}

/// Balken 0–100 für einen Einflussfaktor.
struct VitalFactorBar: View {
    let label: String
    let detail: String
    let score: Double

    private var color: Color {
        if score >= 75 { return Theme.green }
        if score >= 45 { return Theme.yellow }
        return Theme.red
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { labelText; Spacer(minLength: 8); detailText }
                VStack(alignment: .leading, spacing: 2) { labelText; detailText }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.cardElevated)
                    Capsule().fill(color)
                        .frame(width: max(6, geo.size.width * CGFloat(Stats.clamp(score / 100, 0, 1))))
                }
            }
            .frame(height: 7)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(VitalFormat.whole(score) + (Fmt.language == .de ? " von 100" : " of 100"))
    }

    private var labelText: some View {
        Text(label).font(.subheadline).foregroundStyle(Theme.textPrimary)
    }

    private var detailText: some View {
        Text(detail).font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
    }
}
