import SwiftUI

/// Farbskala im Panel, immer in derselben Darstellung wie die Linie: ein Verlauf
/// mit zwei Enden, oder je Farbstufe ein Feld mit seinem Wertebereich.
struct TrackLegend: View {
    @Environment(AppModel.self) private var model
    let scale: TrackScale
    let style: TrackRouteStyle

    private var metric: TrackMetric { scale.metric }
    private var low: String { TrackText.value(scale.low, metric) }
    private var high: String { TrackText.value(scale.high, metric) }

    var body: some View {
        Group {
            if scale.isStepped(style) {
                // Nebeneinander, solange jede Beschriftung passt; sonst umbrechen.
                ViewThatFits(in: .horizontal) {
                    columns
                    wrapped
                }
            } else {
                gradient
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(Theme.textSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.loc("Farbskala", "Color scale"))
        .accessibilityValue(spoken)
    }

    private var gradient: some View {
        HStack(spacing: 8) {
            Text(low)
            Capsule()
                .fill(TrackRamp.gradient(metric))
                .frame(height: 6)
            Text(high)
        }
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: 3) {
            ForEach(0..<scale.bandCount, id: \.self) { index in
                VStack(spacing: 4) {
                    swatch(index)
                        .frame(height: 6)
                        .frame(maxWidth: .infinity)
                    Text(TrackText.band(index, of: scale))
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var wrapped: some View {
        TrackFlow(spacing: 12, lineSpacing: 6) {
            ForEach(0..<scale.bandCount, id: \.self) { index in
                HStack(spacing: 5) {
                    swatch(index).frame(width: 14, height: 8)
                    Text(TrackText.band(index, of: scale))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }

    private func swatch(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(TrackRamp.color(scale.level(ofBand: index), metric))
    }

    private var spoken: String {
        let unit = TrackText.unit(metric)
        if scale.isStepped(style) {
            let bands = TrackText.spokenBands(scale)
            return metric == .zone ? bands : "\(bands) \(unit)"
        }
        return model.loc("\(low) bis \(high) \(unit)", "\(low) to \(high) \(unit)")
    }
}

/// Setzt Elemente nebeneinander und bricht um, wenn die Zeile voll ist.
private struct TrackFlow: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), origins)
    }
}

// MARK: - Balken im Überblick

/// Strecke je Tag, im Jahr je Monat, in der Farbe der Karte. Ein Tipp öffnet
/// den Tag bzw. Monat.
struct TrackPeriodBars: View {
    @Environment(AppModel.self) private var model
    let scene: TrackScene
    let metric: TrackMetric
    let style: TrackRouteStyle
    let onOpen: (String) -> Void

    private let height: CGFloat = 44

    var body: some View {
        let longest = max(scene.bars.map(\.distance).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(scene.bars) { bar in
                Button {
                    onOpen(bar.key)
                } label: {
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(color(bar))
                            .frame(width: scene.period == .month ? 6 : 14, height: barHeight(bar, longest))
                            .frame(height: height, alignment: .bottom)
                        // Breiter als die schmale Monatsspalte, darf aber überstehen.
                        Text(verbatim: TrackText.barLabel(bar.key, scene.period))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize()
                            .frame(width: 0, height: 14)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!bar.hasTrack)
                .accessibilityLabel(TrackText.barName(bar.key, scene.period))
                .accessibilityValue(spoken(bar))
                .accessibilityHint(scene.period == .year
                    ? model.loc("Öffnet den Monat", "Opens the month")
                    : model.loc("Öffnet den Tag", "Opens the day"))
                .accessibilityHidden(!bar.hasTrack)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.loc("Strecke zu Fuß", "Distance on foot"))
    }

    private func barHeight(_ bar: TrackPeriodBar, _ longest: Double) -> CGFloat {
        guard bar.hasTrack else { return 3 }
        return 6 + (height - 6) * CGFloat(bar.distance / longest)
    }

    private func color(_ bar: TrackPeriodBar) -> Color {
        guard bar.hasTrack else { return Theme.textPrimary.opacity(0.14) }
        guard let value = bar.values[metric], let scale = scene.scales[metric] else {
            return Theme.textPrimary.opacity(0.35)
        }
        return TrackRamp.color(scale.level(value, style), metric)
    }

    private func spoken(_ bar: TrackPeriodBar) -> String {
        var text = TrackText.distance(bar.distance)
        if let value = bar.values[metric] {
            text += ", \(TrackText.name(metric)) \(TrackText.withUnit(value, metric))"
        }
        return text
    }
}
