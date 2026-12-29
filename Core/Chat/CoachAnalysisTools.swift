import Foundation

// Werkzeuge, die rechnen. Statistik gehört aufs Gerät: ein Sprachmodell
// verrechnet sich bei 90 Werten, und die Rohdaten bleiben so hier.

private let metricNames = CoachMetric.allCases.map(\.rawValue)

struct TrendTool: CoachTool {
    let namespace = CoachNamespace.analysis
    let name = "analyze_trend"
    let description = "Trend of one metric over a date range (max 400 days): mean, spread, extremes with dates, change per week from a linear fit with R2, and weekly averages."
    let parameters: [CoachParameter] = [
        CoachParameter("metric", .oneOf(metricNames), "Metric to analyse."), .startDate, .endDate,
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        let metric = (try? arguments.metric("metric"))?.label(language) ?? ""
        return CoachFormat.activity(language == .de ? "Trend berechnen: \(metric)" : "Calculating trend: \(metric)", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let metric = try arguments.metric("metric")
        let range = try arguments.range(maxDays: 400)
        let series = snapshot.series(metric, from: range.start, to: range.end)
        guard series.count >= 5 else {
            return ["error": .string("Only \(series.count) days with \(metric.rawValue) in this range, too few for a trend.")]
        }
        let values = series.map(\.value)
        let x = series.map { Double(DayKey.distance(from: range.start, to: $0.key) ?? 0) }
        let low = series.min { $0.value < $1.value }!, high = series.max { $0.value < $1.value }!
        let r = CoachStats.pearson(x, values)
        let slope = r.map { $0 * Stats.standardDeviation(values) / Stats.standardDeviation(x) } ?? 0
        let digits = metric.digits + 1
        var result: [String: JSONValue] = [
            "metric": .string(metric.rawValue), "unit": .string(metric.unit), "days_with_data": .number(Double(series.count)),
            "mean": .rounded(Stats.mean(values), digits), "sd": .rounded(Stats.standardDeviation(values), digits),
            "lowest": [.string(low.key), .rounded(low.value, digits)], "highest": [.string(high.key), .rounded(high.value, digits)],
            "change_per_week": .rounded(slope * 7, digits + 1), "r_squared": .rounded(r.map { $0 * $0 }, 2),
            "weekly_means": .array(TrendMath.weeklyMean(series).map { [.string($0.key), .rounded($0.value, digits)] }),
        ]
        result["warning"] = CoachStats.strainWarning(metric, series.map(\.key), snapshot)
        return .object(result)
    }
}

struct CompareTool: CoachTool {
    let namespace = CoachNamespace.analysis
    let name = "compare_periods"
    let description = "Compare the averages of all daily metrics between two periods (max 200 days each), e.g. this week against the previous four. clear_difference is true when the gap exceeds twice its standard error."
    let parameters: [CoachParameter] = [
        CoachParameter("a_start", .string, "First day of period A, YYYY-MM-DD."),
        CoachParameter("a_end", .string, "Last day of period A, YYYY-MM-DD."),
        CoachParameter("b_start", .string, "First day of period B, YYYY-MM-DD."),
        CoachParameter("b_end", .string, "Last day of period B, YYYY-MM-DD."),
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        let a = CoachFormat.span(arguments, language, "a_start", "a_end")
        let b = CoachFormat.span(arguments, language, "b_start", "b_end")
        return CoachFormat.activity(language == .de ? "Zeiträume vergleichen" : "Comparing periods", "\(a) / \(b)")
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let a = try arguments.range("a_start", "a_end", maxDays: 200)
        let b = try arguments.range("b_start", "b_end", maxDays: 200)
        let rows: [JSONValue] = CoachMetric.allCases.compactMap { metric in
            let seriesA = snapshot.series(metric, from: a.start, to: a.end), seriesB = snapshot.series(metric, from: b.start, to: b.end)
            guard !seriesA.isEmpty, !seriesB.isEmpty else { return nil }
            let va = seriesA.map(\.value), vb = seriesB.map(\.value)
            let difference = Stats.mean(va) - Stats.mean(vb)
            let error = sqrt(pow(Stats.standardDeviation(va), 2) / Double(va.count) + pow(Stats.standardDeviation(vb), 2) / Double(vb.count))
            let digits = metric.digits + 1
            var row: [String: JSONValue] = [
                "metric": .string(metric.rawValue), "unit": .string(metric.unit),
                "mean_a": .rounded(Stats.mean(va), digits), "days_a": .number(Double(va.count)),
                "mean_b": .rounded(Stats.mean(vb), digits), "days_b": .number(Double(vb.count)),
                "a_minus_b": .rounded(difference, digits),
                "clear_difference": va.count >= 5 && vb.count >= 5 ? .bool(abs(difference) > 2 * error) : .null,
            ]
            row["warning"] = CoachStats.strainWarning(metric, (seriesA + seriesB).map(\.key), snapshot)
            return .object(row)
        }
        return ["metrics": .array(rows)]
    }
}

struct CorrelationTool: CoachTool {
    let namespace = CoachNamespace.analysis
    let name = "correlate_metrics"
    let description = "Pearson correlation between two daily metrics over a range (max 400 days). lag_days shifts metric_b later: 1 compares metric_a with metric_b on the next day, e.g. strain with next-day recovery."
    let parameters: [CoachParameter] = [
        CoachParameter("metric_a", .oneOf(metricNames), "First metric."),
        CoachParameter("metric_b", .oneOf(metricNames), "Second metric."),
        CoachParameter("lag_days", .integer, "0 to 7. null = 0.", optional: true), .startDate, .endDate,
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        let names = ["metric_a", "metric_b"].compactMap { (try? arguments.metric($0))?.label(language) }.joined(separator: " / ")
        return CoachFormat.activity(language == .de ? "Zusammenhang prüfen" : "Checking a link", names)
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let a = try arguments.metric("metric_a"), b = try arguments.metric("metric_b")
        let lag = try arguments.integer("lag_days", in: 0...7, default: 0)
        let range = try arguments.range(maxDays: 400)
        let pairs = snapshot.series(a, from: range.start, to: range.end).compactMap { point in
            snapshot.value(b, on: DayKey.addDays(point.key, lag)).map { (point.key, point.value, $0) }
        }
        guard pairs.count >= 10 else {
            return ["error": .string("Only \(pairs.count) usable day pairs, at least 10 are needed.")]
        }
        guard let r = CoachStats.pearson(pairs.map(\.1), pairs.map(\.2)) else {
            return ["error": "One of the metrics does not vary in this range."]
        }
        var result: [String: JSONValue] = [
            "r": .rounded(r, 2), "pairs": .number(Double(pairs.count)),
            // Fisher-Näherung: |r| über etwa 2/√n ist unwahrscheinlich Zufall.
            "clear_link": .bool(abs(r) > 2 / Double(pairs.count).squareRoot()),
            "note": "Correlation, not causation. Recovery is itself computed from HRV, resting heart rate, sleep performance and respiratory rate.",
        ]
        result["warning"] = CoachStats.strainWarning(a == .strain ? a : b, pairs.map(\.0), snapshot)
        return .object(result)
    }
}

enum CoachStats {
    static func pearson(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count == y.count, x.count > 2 else { return nil }
        let mx = Stats.mean(x), my = Stats.mean(y)
        let covariance = zip(x, y).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / Double(x.count - 1)
        let spread = Stats.standardDeviation(x) * Stats.standardDeviation(y)
        return spread > 0 ? covariance / spread : nil
    }

    static func strainWarning(_ metric: CoachMetric, _ keys: [String], _ snapshot: CoachSnapshot) -> JSONValue? {
        guard metric == .strain else { return nil }
        let estimated = keys.filter(snapshot.strainIsEstimated).count
        guard estimated > 0, estimated < keys.count else { return nil }
        return .string("\(estimated) of \(keys.count) days have strain estimated without heart rate samples. The two kinds are not comparable.")
    }
}
