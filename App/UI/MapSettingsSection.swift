import SwiftUI

/// Farbdarstellung der Wege. Wirkt sofort auf Linie, Legende und Balken der Karte.
struct MapSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TrackRouteStyle.storageKey) private var style = TrackRouteStyle.smooth

    var body: some View {
        Section {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                ForEach(TrackRouteStyle.allCases) { option in
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { style = option }
                    } label: {
                        card(option)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name(option))
                    .accessibilityAddTraits(option == style ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .sensoryFeedback(.selection, trigger: style)
        } header: {
            Text(model.loc("Farben der Wege", "Route colours"))
        } footer: {
            Text(model.loc(
                "„Verlauf“ blendet die Farben fließend ineinander. „Stufen“ teilt den Weg in feste Wertebereiche mit klaren Schnitten, so siehst du genau, wo sich etwas ändert. Pulszonen sind immer Stufen.",
                "Smooth blends colours into each other. Steps splits the route into fixed value ranges with clear cuts, so you see exactly where something changes. HR zones always use steps."
            ))
        }
    }

    private func name(_ style: TrackRouteStyle) -> String {
        switch style {
        case .smooth: return model.loc("Verlauf", "Smooth")
        case .steps: return model.loc("Stufen", "Steps")
        }
    }

    private func card(_ option: TrackRouteStyle) -> some View {
        let isSelected = option == style
        return VStack(spacing: 10) {
            RoutePreview(style: option)
                .frame(height: 56)
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                Text(name(option))
                    .foregroundStyle(Theme.textPrimary)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.cardElevated))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? Theme.textPrimary : .clear, lineWidth: 1.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Dieselbe erfundene Strecke in beiden Darstellungen.
private struct RoutePreview: View {
    let style: TrackRouteStyle

    var body: some View {
        Canvas { context, size in
            let count = 90
            func point(_ i: Int) -> CGPoint {
                let f = Double(i) / Double(count)
                return CGPoint(
                    x: 6 + (size.width - 12) * f,
                    y: size.height / 2 + (size.height / 2 - 8) * sin(f * 2.3 * .pi) * (0.55 + 0.45 * f)
                )
            }
            for i in 0..<count {
                let f = (Double(i) + 0.5) / Double(count)
                let value = 0.5 - 0.5 * cos(f * 2 * .pi)
                let level = style == .smooth ? value : (min(value, 0.999) * 5).rounded(.down) / 4
                var path = Path()
                path.move(to: point(i))
                path.addLine(to: point(i + 1))
                context.stroke(path, with: .color(TrackRamp.color(level, .pulse)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
