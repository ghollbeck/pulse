import Foundation

// Werkzeuge, die etwas zeigen. Sie prüfen, was das Modell schickt, bevor die
// App es zeichnet: Grenzen, Bezüge zwischen Knoten, endliche Zahlen.

private let tones = CardTone.allCases.map(\.rawValue)
private let toneParameter = CoachParameter("tone", .oneOf(tones), "Colour by meaning: good, caution, bad for judgement; blue strain, purple sleep, teal and orange for other data; neutral if it carries no meaning.")
private let titleParameter = CoachParameter("title", .string, "Short title in the user's language, under 50 characters.")
private let noteParameter = CoachParameter("note", .string, "One short line below, or null.", optional: true)
private let shown: JSONValue = ["shown": true]

private protocol VisualTool: CoachTool {
    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard
}

extension VisualTool {
    var namespace: CoachNamespace { .visuals }
    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String { "" }
    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { shown }
    func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        CoachToolOutput(shown, card: try card(arguments, snapshot))
    }
}

struct MetricChartTool: VisualTool {
    let name = "show_metric_chart"
    let description = "Show one to three daily metrics over time as a chart. The app fills in the user's values. Combine metrics only if they share a unit and similar size."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("metrics", .strings(oneOf: CoachMetric.allCases.map(\.rawValue)), "One to three metrics."),
        .startDate, .endDate,
        CoachParameter("style", .oneOf(["line", "bar", "area"]), "bar for amounts per day such as steps or sleep, line for levels such as HRV."),
        CoachParameter("average_line", .boolean, "Draw the mean as a dashed line. Only with a single metric."),
        noteParameter,
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        let metrics = (arguments.values["metrics"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(CoachMetric.init(rawValue:)) }
        guard (1...3).contains(metrics.count), Set(metrics).count == metrics.count else { throw CoachToolError("metrics must have one to three different entries.") }
        let range = try arguments.range(maxDays: 400)
        let palette: [CardTone] = [.teal, .purple, .orange]
        let series = metrics.enumerated().compactMap { index, metric -> ChartCard.Series? in
            let values = snapshot.series(metric, from: range.start, to: range.end)
            guard values.count >= 2 else { return nil }
            return ChartCard.Series(name: metric.label(snapshot.language), tone: palette[index], points: values.map { .init(x: $0.key, y: $0.value) })
        }
        guard !series.isEmpty else { throw CoachToolError("There are too few days with this metric in the range. Tell the user, or choose another range.") }
        let mean = series.count == 1 && arguments.values["average_line"] == .bool(true) ? Stats.mean(series[0].points.map(\.y)) : nil
        return .chart(ChartCard(
            title: try arguments.required("title", limit: 80), unit: Self.unit(metrics[0]),
            style: arguments.value("style", default: .line), series: series,
            reference: mean.map { .init(label: snapshot.language == .de ? "Mittel" : "Average", value: $0) },
            note: arguments.text("note")
        ))
    }

    /// Die Einheit für das Modell trägt Zusätze, die im Diagramm stören.
    private static func unit(_ metric: CoachMetric) -> String {
        switch metric {
        case .recovery: return "%"
        case .strain, .stress, .bodyBatteryHigh, .bodyBatteryLow, .trainingReadiness, .sleepScore, .loadRatio, .acuteLoad, .steps: return ""
        case .hrv: return "ms"
        case .intensityMinutes: return "min"
        default: return metric.unit
        }
    }
}

struct ChartTool: VisualTool {
    let name = "show_chart"
    let description = "Show a chart from values you provide, e.g. training volume per week or 1RM over time. For daily health metrics use show_metric_chart."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("unit", .string, "Unit of the y axis, or an empty string."),
        CoachParameter("style", .oneOf(ChartCard.Style.allCases.map(\.rawValue)), "Chart type."),
        CoachParameter("series", .list([
            CoachParameter("name", .string, "Name for the legend."), toneParameter,
            CoachParameter("points", .list([
                CoachParameter("x", .string, "Day as YYYY-MM-DD, a number, or a short label. The same kind for all points."),
                CoachParameter("y", .number, "Value."),
            ]), "1 to 200 points in order."),
        ]), "1 to 4 series."),
        CoachParameter("reference_label", .string, "Label of a dashed reference line, or null.", optional: true),
        CoachParameter("reference_value", .number, "Its value, or null.", optional: true),
        noteParameter,
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        let series = try arguments.list("series", 1...4).map { item in
            ChartCard.Series(
                name: try item.required("name", limit: 40), tone: item.value("tone", default: .teal),
                points: try item.list("points", 1...200).map { point in
                    guard let y = point.number("y"), y.isFinite else { throw CoachToolError("y must be a number.") }
                    return .init(x: try point.required("x", limit: 24), y: y)
                }
            )
        }
        guard Set(series.map(\.name)).count == series.count else { throw CoachToolError("Series names must be different.") }
        let reference = arguments.number("reference_value").map { ChartCard.Reference(label: arguments.text("reference_label", limit: 30) ?? "", value: $0) }
        return .chart(ChartCard(
            title: try arguments.required("title", limit: 80), unit: arguments.text("unit", limit: 16) ?? "",
            style: arguments.value("style", default: .line), series: series, reference: reference, note: arguments.text("note")
        ))
    }
}

struct FlowchartTool: VisualTool {
    let name = "show_flowchart"
    let description = "Show a flowchart that is laid out from top to bottom, e.g. how a score is calculated or a decision about today's training. Best with 4 to 9 nodes and at most 3 side by side."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("nodes", .list([
            CoachParameter("id", .string, "Short unique id."),
            CoachParameter("label", .string, "2 to 5 words."),
            CoachParameter("detail", .string, "Optional second line such as a value, under 40 characters, or null.", optional: true),
            CoachParameter("shape", .oneOf(FlowCard.Shape.allCases.map(\.rawValue)), "start, step, decision (a question) or result."), toneParameter,
        ]), "2 to 14 nodes."),
        CoachParameter("edges", .list([
            CoachParameter("from", .string, "Node id."), CoachParameter("to", .string, "Node id."),
            CoachParameter("label", .string, "Short label such as yes, no or 40 %, or null.", optional: true),
        ]), "1 to 24 connections."),
        noteParameter,
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        let nodes = try arguments.list("nodes", 2...14).map { item in
            FlowCard.Node(id: try item.required("id", limit: 40), label: try item.required("label", limit: 60), detail: item.text("detail", limit: 80),
                          shape: item.value("shape", default: .step), tone: item.value("tone", default: .neutral))
        }
        let ids = Set(nodes.map(\.id))
        guard ids.count == nodes.count else { throw CoachToolError("Node ids must be unique.") }
        let edges = try arguments.list("edges", 1...24).map { item in
            FlowCard.Edge(from: try item.required("from", limit: 40), to: try item.required("to", limit: 40), label: item.text("label", limit: 16))
        }
        if let wrong = edges.first(where: { !ids.contains($0.from) || !ids.contains($0.to) || $0.from == $0.to }) {
            throw CoachToolError("The edge \(wrong.from) -> \(wrong.to) must connect two different existing nodes.")
        }
        return .flow(FlowCard(title: try arguments.required("title", limit: 80), nodes: nodes, edges: edges, note: arguments.text("note")))
    }
}

struct BreakdownTool: VisualTool {
    let name = "show_breakdown"
    let description = "Show what a whole consists of, as a ring with a legend, e.g. the weights in the recovery score or time per zone."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("unit", .string, "Unit of the values such as % or min."),
        CoachParameter("parts", .list([
            CoachParameter("label", .string, "Name."), CoachParameter("value", .number, "Share, above 0."),
            CoachParameter("detail", .string, "Short explanation or the user's value, or null.", optional: true), toneParameter,
        ]), "2 to 8 parts."),
        noteParameter,
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        let parts = try arguments.list("parts", 2...8).map { item in
            guard let value = item.number("value"), value > 0, value.isFinite else { throw CoachToolError("value must be above 0.") }
            return BreakdownCard.Part(label: try item.required("label", limit: 40), value: value, detail: item.text("detail", limit: 80), tone: item.value("tone", default: .neutral))
        }
        return .breakdown(BreakdownCard(title: try arguments.required("title", limit: 80), unit: arguments.text("unit", limit: 12) ?? "", parts: parts, note: arguments.text("note")))
    }
}

struct ScaleTool: VisualTool {
    let name = "show_scale"
    let description = "Show where one or more values lie on a scale with named zones, e.g. today's recovery between red, yellow and green, or HRV against the personal normal range."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("unit", .string, "Unit, or an empty string."),
        CoachParameter("zones", .list([
            CoachParameter("label", .string, "Name."), CoachParameter("from", .number, "Lower limit."), CoachParameter("to", .number, "Upper limit."), toneParameter,
        ]), "1 to 6 zones, ascending and without gaps."),
        CoachParameter("markers", .list([
            CoachParameter("label", .string, "e.g. Today."), CoachParameter("value", .number, "Value."),
        ]), "1 to 4 values."),
        noteParameter,
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        let zones = try arguments.list("zones", 1...6).map { item in
            guard let from = item.number("from"), let to = item.number("to"), from.isFinite, to.isFinite, from < to else {
                throw CoachToolError("Each zone needs from below to.")
            }
            return ScaleCard.Zone(label: try item.required("label", limit: 24), from: from, to: to, tone: item.value("tone", default: .neutral))
        }
        guard zip(zones, zones.dropFirst()).allSatisfy({ $0.to <= $1.from }) else { throw CoachToolError("Zones must be ascending and must not overlap.") }
        let markers = try arguments.list("markers", 1...4).map { item in
            guard let value = item.number("value"), value.isFinite else { throw CoachToolError("value must be a number.") }
            return ScaleCard.Marker(label: try item.required("label", limit: 24), value: value)
        }
        return .scale(ScaleCard(title: try arguments.required("title", limit: 80), unit: arguments.text("unit", limit: 16) ?? "", zones: zones, markers: markers, note: arguments.text("note")))
    }
}

struct StatsTool: VisualTool {
    let name = "show_stats"
    let description = "Show two to six key figures as tiles."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("stats", .list([
            CoachParameter("label", .string, "Name."), CoachParameter("value", .string, "Formatted value with unit, under 12 characters."),
            CoachParameter("detail", .string, "Comparison such as +4 vs. last week, or null.", optional: true), toneParameter,
        ]), "2 to 6 figures."),
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        .stats(StatsCard(title: try arguments.required("title", limit: 80), stats: try arguments.list("stats", 2...6).map { item in
            StatsCard.Stat(label: try item.required("label", limit: 40), value: try item.required("value", limit: 20), detail: item.text("detail", limit: 60), tone: item.value("tone", default: .neutral))
        }))
    }
}

struct StepsTool: VisualTool {
    let name = "show_steps"
    let description = "Show a plan or sequence as a timeline, e.g. a training week, a session or an evening routine."
    let parameters: [CoachParameter] = [
        titleParameter,
        CoachParameter("steps", .list([
            CoachParameter("when", .string, "Day, time or duration such as Mon or 10 min, or null.", optional: true),
            CoachParameter("title", .string, "What to do, under 40 characters."),
            CoachParameter("detail", .string, "One short sentence, or null.", optional: true), toneParameter,
        ]), "2 to 12 steps."),
    ]

    func card(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> CoachCard {
        .steps(StepsCardData(title: try arguments.required("title", limit: 80), steps: try arguments.list("steps", 2...12).map { item in
            StepsCardData.Step(when: item.text("when", limit: 20), title: try item.required("title", limit: 60), detail: item.text("detail", limit: 160), tone: item.value("tone", default: .neutral))
        }))
    }
}
