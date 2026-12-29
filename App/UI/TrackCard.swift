import SwiftUI

/// Ein ruhiger Satz und höchstens ein Knopf.
struct TrackNotice: Equatable {
    enum Action { case enable, settings }

    var text: String
    var button: String?
    var action: Action?
}

/// Das eine Panel unter der Karte.
struct TrackCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scene: TrackScene?
    /// false, solange noch der vorige Zeitraum zu sehen ist.
    let isCurrent: Bool
    let period: TrackPeriod
    @Binding var metric: TrackMetric
    let style: TrackRouteStyle
    let selection: TrackSelection
    let notice: TrackNotice?
    let showsDemo: Bool
    let onFly: (TrackPick) -> Void
    /// Tipp auf einen Balken im Überblick.
    let onOpen: (String) -> Void
    let onAction: (TrackNotice.Action) -> Void

    var body: some View {
        Group {
            if let scene, !scene.isEmpty {
                content(scene)
                    .opacity(isCurrent ? 1 : 0.45)
                    .allowsHitTesting(isCurrent)
            } else if let notice {
                message(notice)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func content(_ scene: TrackScene) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(scene)
            if let scale = scene.scales[metric] {
                TrackLegend(scale: scale, style: style)
                    .transition(.opacity)
            }
            if let strip = scene.strips[metric] {
                TrackStripView(scene: scene, strip: strip, metric: metric, style: style, selection: selection)
            }
            if !scene.bars.isEmpty {
                TrackPeriodBars(scene: scene, metric: metric, style: style, onOpen: onOpen)
            }
            stats(scene)
            if let notice { hint(notice) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .trackGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.loc("Zusammenfassung", "Summary"))
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: style)
    }

    // MARK: - Kopf

    @ViewBuilder
    private func header(_ scene: TrackScene) -> some View {
        // Nicht ViewThatFits: die Anordnung darf beim Scrubben nicht umspringen.
        if !typeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 12) {
                TrackReadout(scene: scene, metric: metric, selection: selection, showsDemo: showsDemo)
                    .frame(maxWidth: .infinity, alignment: .leading)
                metricMenu
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                metricMenu
                TrackReadout(scene: scene, metric: metric, selection: selection, showsDemo: showsDemo)
            }
        }
    }

    private var metricMenu: some View {
        Menu {
            ForEach(TrackText.groups(in: period), id: \.title) { group in
                Picker(group.title, selection: $metric.animation(reduceMotion ? nil : .smooth(duration: 0.35))) {
                    ForEach(group.metrics) { metric in
                        Label(TrackText.name(metric), systemImage: TrackText.symbol(metric)).tag(metric)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: TrackText.symbol(metric))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TrackRamp.color(0.6, metric))
                Text(TrackText.name(metric))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Capsule().fill(Theme.textPrimary.opacity(0.08)))
            .contentShape(Rectangle().inset(by: -4))
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(model.loc("Farbe", "Color"))
        .accessibilityValue(TrackText.name(metric))
    }

    // MARK: - Werte

    @ViewBuilder
    private func stats(_ scene: TrackScene) -> some View {
        if !typeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 8) {
                statCells(scene)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                statCells(scene)
            }
        }
    }

    @ViewBuilder
    private func statCells(_ scene: TrackScene) -> some View {
        stat(value: TrackText.distance(scene.distance), label: model.loc("zu Fuß", "on foot"))
        if scene.isSingleDay {
            extremeCells(scene)
        } else {
            let days = scene.daysWithPaths
            stat(value: Fmt.hm(scene.movingTime / 60), unit: "h", label: model.loc("in Bewegung", "moving"))
            stat(value: "\(days)", label: days == 1 ? model.loc("Tag mit Weg", "day with a path") : model.loc("Tage mit Wegen", "days with paths"))
        }
    }

    @ViewBuilder
    private func extremeCells(_ scene: TrackScene) -> some View {
        extreme(scene.highest, name: "Max", spoken: model.loc("Höchster Puls", "Highest pulse"), scene)
        extreme(scene.lowest, name: "Min", spoken: model.loc("Niedrigster Puls", "Lowest pulse"), scene)
    }

    private func stat(value: String, unit: String? = nil, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                if let unit {
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Text(label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func extreme(_ pick: TrackPick?, name: String, spoken: String, _ scene: TrackScene) -> some View {
        if let pick, let bpm = pick.sample?.bpm {
            let time = scene.isSingleDay
                ? Fmt.clock(pick.time)
                : Fmt.dayShort(DayKey.string(from: pick.time))
            let value = TrackText.value(bpm, .pulse)
            Button {
                onFly(pick)
            } label: {
                stat(value: value, unit: "bpm", label: "\(name) · \(time)")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken)
            .accessibilityValue("\(value) bpm, \(time)")
            .accessibilityHint(model.loc("Zeigt die Stelle auf der Karte", "Shows the place on the map"))
        } else {
            stat(value: "–", label: name)
        }
    }

    // MARK: - Hinweise

    /// Eine Zeile unter den Werten, wenn trotz Hinweis ein Weg da ist.
    @ViewBuilder
    private func hint(_ notice: TrackNotice) -> some View {
        if let action = notice.action {
            Button {
                onAction(action)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    hintText(notice.text)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(notice.button ?? "")
        } else {
            hintText(notice.text)
        }
    }

    private func hintText(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Ohne Weg: nur der Satz und, falls nötig, der eine Knopf.
    private func message(_ notice: TrackNotice) -> some View {
        VStack(spacing: 18) {
            Text(notice.text)
                .font(.callout)
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            if let button = notice.button, let action = notice.action {
                Button {
                    onAction(action)
                } label: {
                    Text(button)
                        .font(.headline)
                        .foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Capsule().fill(Theme.textPrimary))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .trackGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}

// MARK: - Große Zahl

private struct TrackReadout: View {
    @Environment(AppModel.self) private var model
    let scene: TrackScene
    let metric: TrackMetric
    let selection: TrackSelection
    let showsDemo: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 48

    var body: some View {
        let pick = selection.pick
        let headline = scene.headline(metric)
        let number = pick.map { scene.value(of: $0, metric) } ?? headline.value
        let value = TrackText.value(number, metric)
        let unit = TrackText.unit(metric, number)
        let caption = pick.map { TrackText.caption($0, metric, in: scene) }
            ?? TrackText.caption(headline, metric, scene.scales[metric])

        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                    .kerning(-1)
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(selection.isScrubbing ? .identity : .numericText())
                Text(unit)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            // Die Zeilenhöhe großer Ziffern lässt sonst oben und unten Luft.
            .padding(.vertical, -6)
            HStack(spacing: 6) {
                Text(caption)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                if showsDemo, pick == nil {
                    Text("Demo")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.textPrimary.opacity(0.1)))
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TrackText.name(metric))
        .accessibilityValue("\(value) \(unit), \(caption)\(showsDemo ? ", Demo" : "")")
    }
}

// MARK: - Zeitstreifen

private struct TrackStripView: View {
    @Environment(AppModel.self) private var model
    let scene: TrackScene
    let strip: TrackStrip
    let metric: TrackMetric
    let style: TrackRouteStyle
    let selection: TrackSelection
    @GestureState private var isDragging = false

    private let height: CGFloat = 44

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                ZStack(alignment: .leading) {
                    let fraction = selection.pick.map { strip.fraction(of: $0.time) }
                    bars.opacity(fraction == nil ? 1 : 0.4)
                    if let fraction {
                        bars
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: width * CGFloat(fraction))
                            }
                        Capsule()
                            .fill(Theme.textPrimary)
                            .frame(width: 2, height: height + 8)
                            .shadow(color: Theme.bg.opacity(0.5), radius: 3)
                            .offset(x: width * CGFloat(fraction) - 1)
                    }
                }
                .frame(height: height)
                .contentShape(Rectangle().inset(by: -10))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in state = true }
                        .onChanged { drag in
                            selection.scrub(to: scene.pick(at: strip.time(at: Double(drag.location.x / width))))
                        }
                )
            }
            .frame(height: height)

            HStack {
                Text(Fmt.clock(strip.window.start))
                Spacer()
                Text(Fmt.clock(strip.window.end))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        }
        // GestureState fällt auch zurück, wenn das System die Geste abbricht.
        .onChange(of: isDragging) { _, dragging in
            if !dragging { selection.endScrubbing() }
        }
        .sensoryFeedback(.selection, trigger: tick) { old, new in old != nil && new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.loc("Zeitverlauf", "Timeline"))
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            let from = selection.pick.map { strip.fraction(of: $0.time) } ?? (step > 0 ? 0 : 1)
            selection.select(scene.pick(at: strip.time(at: from + step / 24)))
        }
    }

    /// Ein leiser Tick alle drei Balken.
    private var tick: Int? {
        guard selection.isScrubbing, let pick = selection.pick else { return nil }
        return Int(strip.fraction(of: pick.time) * Double(TrackStrip.count) / 3)
    }

    private var spokenValue: String {
        guard let pick = selection.pick else {
            return "\(Fmt.clock(strip.window.start)) – \(Fmt.clock(strip.window.end))"
        }
        return "\(TrackText.withUnit(scene.value(of: pick, metric), metric)), \(TrackText.caption(pick, metric, in: scene))"
    }

    private var bars: some View {
        TrackBars(bars: strip.bars, scale: scene.scales[metric], style: style).equatable()
    }
}

/// Reine Zeichnung, wird beim Scrubben nicht neu berechnet.
private struct TrackBars: View, Equatable {
    let bars: [TrackStrip.Bar]
    let scale: TrackScale?
    let style: TrackRouteStyle

    nonisolated static func == (lhs: TrackBars, rhs: TrackBars) -> Bool {
        lhs.scale == rhs.scale && lhs.style == rhs.style && lhs.bars == rhs.bars
    }

    var body: some View {
        Canvas { context, size in
            let pitch = size.width / CGFloat(max(bars.count, 1))
            let width = pitch * 0.6
            for (index, bar) in bars.enumerated() {
                var height: CGFloat = 3
                var color = Theme.textPrimary.opacity(0.2)
                switch bar {
                case .gap:
                    continue
                case .noValue:
                    break
                case .value(let value):
                    guard let scale else { break }
                    height = 5 + CGFloat(scale.position(value)) * (size.height - 5)
                    color = TrackRamp.color(scale.level(value, style), scale.metric)
                }
                let rect = CGRect(
                    x: (CGFloat(index) + 0.5) * pitch - width / 2,
                    y: size.height - height,
                    width: width,
                    height: height
                )
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color))
            }
        }
    }
}
