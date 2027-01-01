import SwiftUI

/// Zoombares Diagramm: zwei Finger zoomen, ein Finger schiebt, Halten liest ab,
/// Doppeltipp zoomt hinein. Einzelwerte, Tage, Wochen und Monate blenden dabei
/// ineinander über.
struct ZoomChart: View {
    @Environment(AppModel.self) private var model
    let content: ZoomChartContent
    let viewport: ZoomViewport
    var events: [ZoomEvent] = []
    var height: CGFloat = 190
    var showsReadout = true
    /// Kleinere Ablesezeile, wenn der aktuelle Wert schon groß darüber steht.
    var compactReadout = false
    var accessibilityName: String
    var onSelectEvent: (String) -> Void = { _ in }

    @State private var scale = ZoomScale()

    static let axisWidth: CGFloat = 34
    static let axisHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsReadout {
                ZoomReadout(content: content, viewport: viewport, events: events, isCompact: compactReadout)
            }
            ZoomPlot(content: content, viewport: viewport, scale: scale, events: events)
                .frame(height: height)
                .overlay(alignment: .topLeading) {
                    ZoomGestureLayer(viewport: viewport, onTap: tap)
                        .padding(.trailing, Self.axisWidth)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityName)
                .accessibilityValue(ZoomReadout.spoken(content: content, window: viewport.settledWindow))
                .accessibilityHint(model.loc("Zum Zoomen nach oben oder unten wischen", "Swipe up or down to zoom"))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: viewport.zoom(by: 2)
                    case .decrement: viewport.zoom(by: 0.5)
                    @unknown default: break
                    }
                }
        }
        .onAppear {
            scale.target = { content.domain(for: $0) }
            viewport.attach(scale)
        }
        .onChange(of: contentKey) {
            scale.target = { content.domain(for: $0) }
            viewport.attach(scale)
        }
        .onDisappear { viewport.detach(scale) }
    }

    /// Ändert sich, wenn neue Daten da sind.
    private var contentKey: [Int] {
        var key = content.series.flatMap { series in series.lods.map { $0.points.count } }
        if let last = content.series.first?.lods.first?.points.last {
            key.append(Int(last.mean * 100))
            key.append(Int(last.x0))
        }
        return key
    }

    /// Tipp auf den Namen eines Termins öffnet ihn.
    private func tap(at point: CGPoint, size: CGSize) {
        let layout = ZoomEventLayout(events: events, window: viewport.window, width: size.width)
        if let event = layout.hit(point) { onSelectEvent(event.id) } else { viewport.selection = nil }
    }
}

// MARK: - Termine anordnen

/// Höchstens drei Termine mit Namen, der Rest bleibt weg.
struct ZoomEventLayout {
    struct Label {
        let event: ZoomEvent
        let x: CGFloat
        let rect: CGRect
    }

    static let laneHeight: CGFloat = 22
    let labels: [Label]

    /// `events` nach Gewicht absteigend sortiert.
    init(events: [ZoomEvent], window: ChartWindow, width: CGFloat) {
        let items = events.indices.map {
            EventLabelLayout.Item(id: $0, x: events[$0].x, width: Double(events[$0].labelWidth), importance: events[$0].importance)
        }
        labels = EventLabelLayout(items, window: window, width: Double(width)).placed.map {
            Label(event: events[$0.id], x: $0.anchor, rect: CGRect(x: $0.left, y: 1, width: $0.width, height: Self.laneHeight - 4))
        }
    }

    func hit(_ point: CGPoint) -> ZoomEvent? {
        labels.first { $0.rect.insetBy(dx: -4, dy: -14).contains(point) }?.event
    }
}

// MARK: - Zeichnung

private struct ZoomPlot: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let content: ZoomChartContent
    let viewport: ZoomViewport
    let scale: ZoomScale
    let events: [ZoomEvent]

    var body: some View {
        let window = viewport.window
        let lower = scale.lower
        let upper = scale.upper
        let reveal = scale.reveal
        let selection = viewport.selection

        Canvas(rendersAsynchronously: false) { context, size in
            var painter = ZoomPainter(
                content: content, events: events, window: window,
                lower: lower, upper: max(upper, lower + 1e-9),
                reveal: reveal, selection: selection, size: size,
                marksEvents: differentiate
            )
            painter.draw(in: &context)
        }
    }
}

private struct ZoomPainter {
    let content: ZoomChartContent
    let events: [ZoomEvent]
    let window: ChartWindow
    let lower: Double
    let upper: Double
    let reveal: Double
    let selection: Double?
    let size: CGSize
    let marksEvents: Bool

    private var plot: CGRect {
        let top = events.isEmpty ? 6 : ZoomEventLayout.laneHeight + 4
        return CGRect(x: 0, y: top, width: size.width - ZoomChart.axisWidth, height: size.height - top - ZoomChart.axisHeight)
    }

    private func x(_ time: Double) -> CGFloat {
        CGFloat((time - window.start) / window.span) * plot.width
    }

    private func y(_ value: Double, _ domain: ClosedRange<Double>? = nil) -> CGFloat {
        let low = domain?.lowerBound ?? lower
        let high = domain?.upperBound ?? upper
        return plot.maxY - CGFloat((value - low) / (high - low)) * plot.height
    }

    mutating func draw(in context: inout GraphicsContext) {
        drawTimeAxis(&context)
        drawValueAxis(&context)

        var clipped = context
        clipped.clip(to: Path(CGRect(x: 0, y: 0, width: plot.width, height: plot.maxY + 0.5)))
        drawNormalRange(&clipped)
        drawSpans(&clipped)
        let labels = events.isEmpty ? [] : ZoomEventLayout(events: events, window: window, width: plot.width).labels
        drawEventMarks(labels, &clipped)

        // Beim ersten Erscheinen zeichnet sich die Kurve von links ein.
        var unveiled = clipped
        if reveal < 1 {
            let eased = 1 - pow(1 - reveal, 3)
            unveiled.clip(to: Path(CGRect(x: 0, y: 0, width: plot.width * eased, height: size.height)))
        }
        for series in content.series { drawSeries(series, &unveiled) }
        drawEventLabels(labels, &clipped)
        drawSelection(&clipped)
    }

    // MARK: Achsen

    private func drawTimeAxis(_ context: inout GraphicsContext) {
        let perPoint = window.span / Double(max(plot.width, 1))
        let ticks = ChartTicks.ticks(from: window.start, to: window.end, minSpacing: perPoint * 16)
        var labels: [CGFloat] = []
        // Auf Wochenbreite steht der Name mitten im Tag, unter dessen Werten.
        let middle = window.span > 3 * ChartMath.day && window.span < 16 * ChartMath.day ? x(window.start + ChartMath.day / 2) : 0
        for tick in ticks {
            let position = x(tick.x)
            let spacing = tick.spacing / perPoint
            let line = ChartMath.smoothstep(spacing, 16, 40)
            var path = Path()
            path.move(to: CGPoint(x: position, y: plot.minY))
            path.addLine(to: CGPoint(x: position, y: plot.maxY))
            context.stroke(path, with: .color(Theme.stroke.opacity(line * (tick.kind == .hour ? 0.7 : 1))), lineWidth: tick.kind <= .month ? 1 : 0.6)

            let center = tick.kind == .hour ? position : position + middle
            let distance = labels.map { abs($0 - center) }.min() ?? .infinity
            let alpha = ChartMath.smoothstep(spacing, tick.kind == .month ? 26 : 30, tick.kind == .month ? 36 : 38)
                * ChartMath.smoothstep(Double(distance), tick.kind == .month ? 24 : 30, tick.kind == .month ? 32 : 38)
                * ChartMath.smoothstep(Double(min(center, plot.width + 20 - center)), 4, 18)
            guard alpha > 0.02 else { continue }
            labels.append(center)
            let strong = tick.kind <= .month || (tick.kind == .day && window.span < 3 * ChartMath.day)
            context.draw(
                Text(ZoomDates.label(tick, span: window.span))
                    .font(.system(size: 10, weight: strong ? .semibold : .regular).monospacedDigit())
                    .foregroundColor((strong ? Theme.textPrimary : Theme.textSecondary).opacity(alpha)),
                at: CGPoint(x: center, y: plot.maxY + 11)
            )
        }
    }

    /// Nahe an einer Nacht stehen rechts die Schlafphasen statt Stunden.
    private func drawStageAxis(_ context: inout GraphicsContext) -> Double {
        guard content.spansAsLanes else { return 0 }
        let alpha = ChartMath.weights([content.spanLimit], span: window.span)[0]
        guard alpha > 0.02 else { return 0 }
        let height = plot.height / CGFloat(Self.lanes.count)
        for (index, stage) in Self.lanes.enumerated() {
            context.draw(
                Text(content.stageName(stage)).font(.system(size: 10)).foregroundColor(Theme.textSecondary.opacity(alpha)),
                at: CGPoint(x: size.width, y: plot.minY + (CGFloat(index) + 0.5) * height),
                anchor: .trailing
            )
        }
        return alpha
    }

    private static let lanes: [SleepStage] = [.awake, .rem, .light, .deep]

    private func drawValueAxis(_ context: inout GraphicsContext) {
        let visible = 1 - drawStageAxis(&context)
        guard visible > 0.02 else { return }
        let range = upper - lower
        let perUnit = Double(plot.height) / range
        var drawn = Set<Int>()
        let steps = ChartMath.niceSteps(for: range)
        guard let finest = steps.last else { return }
        for step in steps {
            let alpha = ChartMath.smoothstep(step * perUnit, 18, 24) * visible
            guard alpha > 0.02 else { break }
            var value = (lower / step).rounded(.up) * step
            while value <= upper {
                defer { value += step }
                guard drawn.insert(Int((value / finest).rounded())).inserted else { continue }
                let position = y(value)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: position))
                path.addLine(to: CGPoint(x: plot.width, y: position))
                context.stroke(path, with: .color(Theme.stroke.opacity(alpha)), lineWidth: 0.6)
                context.draw(
                    Text(content.axisFormat(value))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(Theme.textSecondary.opacity(alpha)),
                    at: CGPoint(x: size.width, y: position),
                    anchor: .trailing
                )
            }
        }
    }

    // MARK: Hintergründe

    private func drawNormalRange(_ context: inout GraphicsContext) {
        guard let range = content.normalRange, let color = content.series.first?.color else { return }
        let top = y(range.upperBound)
        let rect = CGRect(x: 0, y: top, width: plot.width, height: y(range.lowerBound) - top)
        context.fill(Path(rect), with: .color(color.opacity(0.09)))
    }

    private func drawSpans(_ context: inout GraphicsContext) {
        guard !content.spans.isEmpty || !content.shades.isEmpty else { return }
        let alpha = ChartMath.weights([content.spanLimit], span: window.span)[0]
        guard alpha > 0.02 else { return }
        for shade in content.shades where shade.x1 >= window.start && shade.x0 <= window.end {
            let left = x(shade.x0)
            let rect = CGRect(x: left, y: plot.minY, width: max(x(shade.x1) - left, 1), height: plot.height)
            context.fill(Path(rect), with: .color(shade.color.opacity(0.12 * alpha)))
        }
        let lanes = Self.lanes
        let laneHeight = plot.height / CGFloat(lanes.count)
        for span in content.spans where span.x1 >= window.start && span.x0 <= window.end {
            let left = x(span.x0)
            let width = max(x(span.x1) - left, 1)
            if content.spansAsLanes {
                guard let lane = lanes.firstIndex(of: span.stage) else { continue }
                let rect = CGRect(x: left, y: plot.minY + CGFloat(lane) * laneHeight + laneHeight * 0.18, width: width, height: laneHeight * 0.64)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: min(4, width / 2)),
                    with: .color(Theme.stageColor(span.stage).opacity(alpha * reveal))
                )
            } else {
                let rect = CGRect(x: left, y: plot.minY, width: width, height: plot.height)
                context.fill(Path(rect), with: .color(Theme.stageColor(span.stage).opacity(0.12 * alpha)))
            }
        }
    }

    // MARK: Reihen

    private func drawSeries(_ series: ZoomSeries, _ context: inout GraphicsContext) {
        let weights = ChartMath.weights(series.lods.map(\.maxSpan), span: window.span)
        for (lod, weight) in zip(series.lods, weights) where weight > 0.01 {
            let range = lod.visible(from: window.start, to: window.end)
            guard !range.isEmpty else { continue }
            let points = lod.points[range]
            let alpha = weight * series.opacity
            switch series.style {
            case .bars:
                drawBars(series, points, alpha, weight, &context)
            case .line(let area):
                drawLine(series, lod, points, alpha, area: area, dash: [], &context)
            case .dashed:
                drawLine(series, lod, points, alpha, area: false, dash: [4, 4], &context)
            }
        }
    }

    private func drawBars(_ series: ZoomSeries, _ points: ArraySlice<ChartPoint>, _ alpha: Double, _ weight: Double, _ context: inout GraphicsContext) {
        let base = y(max(lower, 0))
        // Aus der Nähe füllt ein Tag die ganze Breite: dann nur noch Hintergrund.
        let alpha = series.lods.first?.unit == .day
            ? alpha * (1 - 0.68 * (1 - ChartMath.smoothstep(log(window.span), log(1.1 * ChartMath.day), log(4 * ChartMath.day))))
            : alpha
        for point in points {
            let left = x(point.x0)
            let right = x(point.x1)
            let slot = right - left
            let gap = min(slot * 0.24, 14)
            // Balken wachsen beim Stufenwechsel leicht mit hinein.
            let grown = (base - y(point.mean)) * CGFloat(0.86 + 0.14 * weight)
            let rect = CGRect(x: left + gap / 2, y: base - grown, width: max(slot - gap, 1), height: max(grown, 1))
            let color = series.colorForValue?(point.mean) ?? series.color
            let radius = min(5, rect.width / 2.4, rect.height / 2)
            context.fill(
                Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: radius, topTrailing: radius)),
                with: .linearGradient(
                    Gradient(colors: [color.opacity(alpha), color.opacity(alpha * 0.62)]),
                    startPoint: CGPoint(x: 0, y: rect.minY),
                    endPoint: CGPoint(x: 0, y: base)
                )
            )
        }
    }

    private func drawLine(
        _ series: ZoomSeries, _ lod: ChartLOD, _ points: ArraySlice<ChartPoint>, _ alpha: Double,
        area: Bool, dash: [CGFloat], _ context: inout GraphicsContext
    ) {
        let smooth = lod.unit.rawValue >= ChartLOD.Unit.hours.rawValue
        var index = points.startIndex
        while index < points.endIndex {
            var end = index
            while end + 1 < points.endIndex, points[end + 1].segment == points[index].segment { end += 1 }
            let part = points[index...end]
            let line = part.map { CGPoint(x: x($0.x), y: y($0.mean, series.ownDomain)) }

            if series.showsRange, part.count > 1, lod.unit != .sample {
                var band = Path()
                band.addLines(part.map { CGPoint(x: x($0.x), y: y($0.hi, series.ownDomain)) }
                    + part.reversed().map { CGPoint(x: x($0.x), y: y($0.lo, series.ownDomain)) })
                band.closeSubpath()
                context.fill(band, with: .color(series.color.opacity(alpha * 0.2)))
            }

            if line.count > 1 {
                let path = smooth ? Self.monotone(line) : Path { $0.addLines(line) }
                if area {
                    var fill = path
                    fill.addLine(to: CGPoint(x: line[line.count - 1].x, y: plot.maxY))
                    fill.addLine(to: CGPoint(x: line[0].x, y: plot.maxY))
                    fill.closeSubpath()
                    context.fill(fill, with: .linearGradient(
                        Gradient(colors: [series.color.opacity(alpha * 0.26), series.color.opacity(0)]),
                        startPoint: CGPoint(x: 0, y: plot.minY),
                        endPoint: CGPoint(x: 0, y: plot.maxY)
                    ))
                }
                context.stroke(path, with: .color(series.color.opacity(alpha)), style: StrokeStyle(lineWidth: series.lineWidth, lineCap: .round, lineJoin: .round, dash: dash))
            }

            // Punkte, sobald Platz ist; Einzelwerte immer, sonst wären sie unsichtbar.
            let spacing = line.count > 1 ? (line[line.count - 1].x - line[0].x) / CGFloat(line.count - 1) : .infinity
            let dots = line.count == 1 ? 1 : (dash.isEmpty && series.ownDomain == nil ? ChartMath.smoothstep(Double(spacing), 9, 18) : 0)
            if dots > 0.02 {
                let radius = 1.6 + 1.6 * ChartMath.smoothstep(Double(min(spacing, 60)), 12, 40)
                for (offset, point) in line.enumerated() where point.x > -6 && point.x < plot.width + 6 {
                    let value = part[part.startIndex + offset].mean
                    let color = series.colorForValue?(value) ?? series.color
                    context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(color.opacity(alpha * dots)))
                }
            }
            index = end + 1
        }
    }

    /// Monotone kubische Kurve (Fritsch–Carlson): glatt, ohne Werte zu erfinden,
    /// die über oder unter den Messpunkten liegen.
    static func monotone(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        let count = points.count
        var slopes = [CGFloat](repeating: 0, count: count - 1)
        for i in 0..<(count - 1) {
            let dx = points[i + 1].x - points[i].x
            slopes[i] = dx > 0 ? (points[i + 1].y - points[i].y) / dx : 0
        }
        var tangents = [CGFloat](repeating: 0, count: count)
        tangents[0] = slopes[0]
        tangents[count - 1] = slopes[count - 2]
        for i in 1..<(count - 1) {
            tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        for i in 0..<(count - 1) where slopes[i] != 0 {
            let a = tangents[i] / slopes[i]
            let b = tangents[i + 1] / slopes[i]
            let length = a * a + b * b
            if length > 9 {
                let t = 3 / length.squareRoot()
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }
        for i in 0..<(count - 1) {
            let dx = (points[i + 1].x - points[i].x) / 3
            path.addCurve(
                to: points[i + 1],
                control1: CGPoint(x: points[i].x + dx, y: points[i].y + tangents[i] * dx),
                control2: CGPoint(x: points[i + 1].x - dx, y: points[i + 1].y - tangents[i + 1] * dx)
            )
        }
        return path
    }

    // MARK: Termine

    /// Dauer der gezeigten Termine als zarte Fläche, aus der Ferne nur ein Strich.
    private func drawEventMarks(_ labels: [ZoomEventLayout.Label], _ context: inout GraphicsContext) {
        let detail = 1 - ChartMath.smoothstep(log(window.span), log(1.6 * ChartMath.day), log(3.2 * ChartMath.day))
        for label in labels {
            let event = label.event
            if detail > 0.02 {
                let left = x(event.x0)
                let rect = CGRect(x: left, y: plot.minY, width: max(x(event.x1) - left, 2), height: plot.height)
                context.fill(Path(rect), with: .linearGradient(
                    Gradient(colors: [event.color.opacity(0.2 * detail), event.color.opacity(0.03 * detail)]),
                    startPoint: CGPoint(x: 0, y: plot.minY),
                    endPoint: CGPoint(x: 0, y: plot.maxY)
                ))
            }
            if detail < 0.98 {
                var line = Path()
                line.move(to: CGPoint(x: label.x, y: label.rect.maxY))
                line.addLine(to: CGPoint(x: label.x, y: plot.maxY))
                context.stroke(line, with: .color(event.color.opacity(0.4 * (1 - detail))), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
    }

    private func drawEventLabels(_ labels: [ZoomEventLayout.Label], _ context: inout GraphicsContext) {
        for label in labels {
            let shape = Path(roundedRect: label.rect, cornerRadius: label.rect.height / 2)
            context.fill(shape, with: .color(label.event.color.opacity(0.16)))
            if marksEvents, label.event.level == .high {
                context.stroke(shape, with: .color(label.event.color), lineWidth: 1)
            }
            context.draw(
                Text(label.event.label).font(Font(ZoomEvent.labelFont)).foregroundColor(label.event.color),
                at: CGPoint(x: label.rect.midX, y: label.rect.midY)
            )
        }
    }

    // MARK: Ablesung

    private func drawSelection(_ context: inout GraphicsContext) {
        guard let selection else { return }
        let first = content.series.first { $0.showsInReadout }
        let snapped = first?.dominant(for: window.span)?.nearest(to: selection, tolerance: max(window.span * 0.02, 600))
        let position = x(snapped.map { $0.x1 - $0.x0 < window.span / 8 ? $0.x : selection } ?? selection)
        var rule = Path()
        rule.move(to: CGPoint(x: position, y: plot.minY))
        rule.addLine(to: CGPoint(x: position, y: plot.maxY))
        context.stroke(rule, with: .color(Theme.textSecondary.opacity(0.55)), lineWidth: 1)
        for series in content.series where series.showsInReadout {
            if case .bars = series.style { continue }
            guard let point = series.dominant(for: window.span)?.nearest(to: selection, tolerance: max(window.span * 0.02, 600)) else { continue }
            let center = CGPoint(x: x(point.x), y: y(point.mean, series.ownDomain))
            context.fill(Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)), with: .color(Theme.card))
            context.fill(Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)), with: .color(series.color))
        }
    }
}

// MARK: - Datumstexte

@MainActor
enum ZoomDates {
    private static var cache: [String: DateFormatter] = [:]

    private static func formatter(_ template: String) -> DateFormatter {
        let key = "\(Fmt.language.localeIdentifier)|\(template)"
        if let hit = cache[key] { return hit }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Fmt.language.localeIdentifier)
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: formatter.locale) ?? template
        cache[key] = formatter
        return formatter
    }

    nonisolated static func label(_ tick: ChartTick, span: Double) -> String {
        MainActor.assumeIsolated {
            let date = Date(timeIntervalSinceReferenceDate: tick.x)
            // Aus der Nähe ist auch der Monatserste ein Tag: „Fr 1." statt „2027".
            switch tick.kind < .week && span < 16 * ChartMath.day ? .day : tick.kind {
            case .year: return formatter("yyyy").string(from: date)
            case .month: return formatter("MMM").string(from: date)
            case .week, .day: return formatter("EEEd").string(from: date).replacingOccurrences(of: ",", with: "")
            case .hour: return Fmt.clock(date)
            }
        }
    }

    /// „23.–29. Dez." bzw. mit Uhrzeit bei kurzen Fenstern.
    static func range(_ window: ChartWindow) -> String {
        let start = Date(timeIntervalSinceReferenceDate: window.start)
        // Mitternacht am Ende gehört noch zum Vortag.
        let end = Date(timeIntervalSinceReferenceDate: window.end - 1)
        if window.span < 2.2 * ChartMath.day {
            let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
            let first = "\(formatter("EEEdMMM").string(from: start)), \(Fmt.clock(start))"
            return "\(first) – \(sameDay ? Fmt.clock(end) : "\(formatter("EEE").string(from: end)) \(Fmt.clock(end))")"
        }
        let sameYear = Calendar.current.isDate(start, equalTo: end, toGranularity: .year)
        let template = sameYear && window.span < 320 * ChartMath.day ? "dMMM" : "dMMMyyyy"
        return "\(formatter(template).string(from: start)) – \(formatter(template).string(from: end))"
    }

    static func moment(_ point: ChartPoint?, at time: Double, unit: ChartLOD.Unit) -> String {
        let date = Date(timeIntervalSinceReferenceDate: point?.x0 ?? time)
        switch unit {
        case .sample, .minutes, .hours:
            return "\(formatter("EEEdMMM").string(from: date)), \(Fmt.clock(Date(timeIntervalSinceReferenceDate: point?.x ?? time)))"
        case .day:
            return formatter("EEEEdMMM").string(from: date)
        case .week:
            let last = Date(timeIntervalSinceReferenceDate: (point?.x1 ?? time) - 1)
            return "\(formatter("dMMM").string(from: date)) – \(formatter("dMMM").string(from: last))"
        case .month:
            return formatter("MMMMyyyy").string(from: date)
        }
    }
}

// MARK: - Ablesezeile

private struct ZoomReadout: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let content: ZoomChartContent
    let viewport: ZoomViewport
    let events: [ZoomEvent]
    var isCompact = false

    var body: some View {
        let window = viewport.settledWindow
        let selection = viewport.selection
        let shown = content.series.filter(\.showsInReadout)

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                ForEach(shown) { series in
                    let value = selection.map { series.value(at: $0, span: window.span) } ?? series.average(in: window)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(value.map(series.format) ?? "–")
                            .font(.system(isCompact ? .subheadline : (shown.count > 1 ? .title3 : .title2), design: .rounded).weight(.bold).monospacedDigit())
                            .foregroundStyle(value.flatMap { series.colorForValue?($0) } ?? series.color)
                            .contentTransition(.numericText())
                        if shown.count > 1 {
                            Text(series.name)
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            Text(caption(window: window, selection: selection, series: shown.first))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .animation(reduceMotion || selection != nil ? nil : .snappy(duration: 0.25), value: window)
        .accessibilityElement(children: .combine)
    }

    private func caption(window: ChartWindow, selection: Double?, series: ZoomSeries?) -> String {
        guard let selection else {
            if series?.isNight(for: window.span) == true { return ZoomDates.range(window) }
            let isSum = series?.isSum(for: window.span) ?? false
            return "\(isSum ? model.loc("Summe", "Total") : model.loc("Ø", "Avg")) · \(ZoomDates.range(window))"
        }
        let lod = series?.dominant(for: window.span)
        let point = lod?.nearest(to: selection, tolerance: max(window.span * 0.02, 600))
        var text = ZoomDates.moment(point, at: selection, unit: lod?.unit ?? .sample)
        if window.span < 3.2 * ChartMath.day, let event = events.first(where: { $0.x0 <= selection && selection <= $0.x1 }) {
            text += " · \(event.title)"
        }
        return text
    }

    static func spoken(content: ZoomChartContent, window: ChartWindow) -> String {
        let values = content.series.filter(\.showsInReadout).map { series in
            "\(series.name) \(series.average(in: window).map(series.format) ?? "–")"
        }
        return ([ZoomDates.range(window)] + values).joined(separator: ", ")
    }
}

// MARK: - Stufenauswahl

/// 12 Stunden oder eine Woche; weiter hinaus geht es mit zwei Fingern. Dann ist
/// nichts markiert, und ein Tipp führt zurück.
struct ZoomLevelPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let viewport: ZoomViewport
    var levels: [ChartLevel] = [.halfDay, .week]
    /// Für Seiten mit mehreren Diagrammen; sonst bewegt sich `viewport`.
    var onShow: ((ChartLevel) -> Void)?
    /// Schmal, für die Titelzeile einer Karte.
    var compact = false
    @Namespace private var namespace

    var body: some View {
        let current = ChartLevel.active(levels, span: viewport.settledWindow.span)
        HStack(spacing: 2) {
            ForEach(levels) { level in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    if let onShow { onShow(level) } else { viewport.show(level) }
                } label: {
                    Text(title(level))
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .foregroundStyle(level == current ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, compact ? 12 : 0)
                        .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 26 : 32)
                        .background {
                            if level == current {
                                Capsule()
                                    .fill(Color(light: 0xFFFFFF, dark: 0x5A5A5A))
                                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "level", in: namespace)
                            }
                        }
                        // Schmal sind nur 26 pt zu sehen, tippen lassen sich 44.
                        .padding(.vertical, compact ? 9 : 0)
                        .contentShape(Rectangle())
                        .padding(.vertical, compact ? -9 : 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken(level))
                .accessibilityAddTraits(level == current ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.cardElevated))
        .fixedSize(horizontal: compact, vertical: false)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: current)
    }

    private func title(_ level: ChartLevel) -> String {
        switch level {
        case .halfDay: return "12 h"
        case .day: return "24 h"
        case .week: return model.loc("Woche", "Week")
        case .month: return model.loc("1 M", "1 M")
        case .quarter: return model.loc("3 M", "3 M")
        case .year: return model.loc("1 J", "1 Y")
        }
    }

    private func spoken(_ level: ChartLevel) -> String {
        switch level {
        case .halfDay: return model.loc("12 Stunden", "12 hours")
        case .day: return model.loc("24 Stunden", "24 hours")
        case .week: return model.loc("Eine Woche", "One week")
        case .month: return model.loc("Ein Monat", "One month")
        case .quarter: return model.loc("Drei Monate", "Three months")
        case .year: return model.loc("Ein Jahr", "One year")
        }
    }
}

/// Für Kennzahlen mit einem Wert pro Tag: Dort sagen 12 Stunden nichts, also
/// gilt die Woche, und nach dem Zoomen führt eine Taste dorthin zurück.
struct DailyRangeBar: View {
    @Environment(AppModel.self) private var model
    let viewport: ZoomViewport

    var body: some View {
        let isWeek = ChartLevel.active([.week], span: viewport.settledWindow.span) != nil
        HStack {
            Text(isWeek
                ? model.loc("Woche · für Monate mit zwei Fingern zusammenziehen", "Week · pinch to see months")
                : ZoomDates.range(viewport.settledWindow))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            if !isWeek {
                Button(model.loc("Zurück zur Woche", "Back to week")) { viewport.show(.week) }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .font(.caption)
        .frame(minHeight: 28)
    }
}
