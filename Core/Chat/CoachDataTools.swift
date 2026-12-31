import Foundation

// Werkzeuge, die gespeicherte Daten nachschlagen. Ergebnisse sind kompakt
// (Spalten + Zeilen, gerundet), fehlende Werte sind `null` und nie 0.

/// Datums- und Zeittexte für Werkzeuge und Aktivitätszeilen.
enum CoachFormat {
    static func local(_ date: Date?) -> JSONValue {
        date.map { .string(format($0, "yyyy-MM-dd'T'HH:mm")) } ?? .null
    }

    static func clock(_ date: Date?) -> JSONValue {
        date.map { .string(format($0, "HH:mm")) } ?? .null
    }

    static func format(_ date: Date, _ pattern: String, _ locale: String = "en_US_POSIX") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    static func day(_ key: String?, _ language: PulseLanguage) -> String {
        guard let key, let date = DayKey.date(from: key) else { return "" }
        return format(date, language == .de ? "d. MMM" : "MMM d", language.localeIdentifier)
    }

    static func span(_ arguments: CoachArguments, _ language: PulseLanguage,
                     _ from: String = "start_date", _ to: String = "end_date") -> String {
        let start = day(arguments.string(from), language), end = day(arguments.string(to), language)
        return start == end || end.isEmpty ? start : "\(start) – \(end)"
    }

    /// „Schlaf ansehen, 20. Dez. – 28. Dez.“
    static func activity(_ text: String, _ detail: String) -> String {
        detail.isEmpty ? text : "\(text), \(detail)"
    }
}

struct DailySummaryTool: CoachTool {
    let name = "get_daily_summaries"
    let description = "Daily scores and metrics for a date range: recovery, strain, sleep, HRV, resting heart rate, respiratory rate, SpO2, skin temperature, VO2max, steps, stress, Energy Reserve, Training Readiness, Sleep Score, load ratio, intensity minutes, workout count. Use granularity week for ranges over 92 days. null means not measured. strain_estimated marks days whose strain was estimated from workouts and steps because there is no minute heart rate for them; do not compare those with measured days."
    let parameters: [CoachParameter] = [
        .startDate, .endDate,
        CoachParameter("granularity", .oneOf(["day", "week"]), "day: one row per day (max 92 days). week: averages per week starting Monday (max 400 days). null = day.", optional: true),
    ]

    private static let metrics: [CoachMetric] = [
        .recovery, .strain, .sleepHours, .sleepPerformance, .sleepDebt, .hrv, .restingHR,
        .respiratoryRate, .spo2, .skinTemperature, .vo2max, .steps,
        .stress, .bodyBatteryHigh, .bodyBatteryLow, .trainingReadiness, .sleepScore, .loadRatio, .intensityMinutes,
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Tageswerte ansehen" : "Looking at your daily metrics", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let weekly = arguments.string("granularity") == "week"
        let range = try arguments.range(maxDays: weekly ? 400 : 92)
        return weekly ? Self.weeks(range, snapshot) : Self.days(DayKey.keys(from: range.start, to: range.end), snapshot)
    }

    static func days(_ keys: [String], _ snapshot: CoachSnapshot) -> JSONValue {
        let rows: [JSONValue] = keys.filter { snapshot.days[$0] != nil }.map { key in
            let sleep = snapshot.sleep[key]
            return .array([.string(key)]
                + metrics.map { .rounded(snapshot.value($0, on: key), $0.digits) }
                + [
                    CoachFormat.clock(sleep?.bedTime), CoachFormat.clock(sleep?.wakeTime),
                    .number(Double(snapshot.days[key]?.workouts.count ?? 0)),
                    .bool(snapshot.strainIsEstimated(key)),
                ])
        }
        return [
            "columns": .array((["date"] + metrics.map(\.rawValue) + ["bed_time", "wake_time", "workouts", "strain_estimated"]).map(JSONValue.string)),
            "rows": .array(rows),
            "days_without_any_data": .number(Double(keys.count - rows.count)),
        ]
    }

    private static func weeks(_ range: (start: String, end: String), _ snapshot: CoachSnapshot) -> JSONValue {
        let series = metrics.map { metric in
            Dictionary(TrendMath.weeklyMean(snapshot.series(metric, from: range.start, to: range.end)).map { ($0.key, $0.value) },
                       uniquingKeysWith: { a, _ in a })
        }
        let weeks = Set(series.flatMap(\.keys)).sorted()
        return [
            "columns": .array((["week_starting"] + metrics.map(\.rawValue)).map(JSONValue.string)),
            "rows": .array(weeks.map { week in
                .array([.string(week)] + zip(metrics, series).map { .rounded($1[week], $0.digits + 1) })
            }),
            "note": "Averages of the days that have data.",
        ]
    }
}

struct SleepNightTool: CoachTool {
    let name = "get_sleep_night"
    let description = "Everything about one night: times, stages with a timeline, efficiency, need, performance, debt, consistency, naps and overnight vitals."
    let parameters: [CoachParameter] = [.date]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Schlaf ansehen" : "Looking at your sleep", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let key = try arguments.day("date")
        guard let record = snapshot.days[key], let main = record.mainSleep, let analysis = snapshot.sleep[key] else {
            return ["date": .string(key), "error": "No sleep recorded for this night."]
        }
        let stages = main.stageMinutes
        let hasStages = main.stages.contains { $0.stage.isAsleep }
        // Kurze Wechsel unter 3 min machen die Zeitleiste nur lang.
        let timeline = main.stages.sorted { $0.start < $1.start }.filter { $0.minutes >= 3 }.prefix(120)
        return [
            "date": .string(key),
            "total_minutes_asleep_with_naps": .rounded(analysis.sleptMinutes),
            "night_parts": .array(record.nightSleep.map { [
                "from": CoachFormat.local($0.start), "to": CoachFormat.local($0.end), "minutes_asleep": .rounded($0.minutesAsleep),
            ] }),
            "asleep_from": CoachFormat.local(main.start),
            "awake_at": CoachFormat.local(main.end),
            "minutes_asleep": .rounded(main.minutesAsleep),
            "minutes_awake": .rounded(main.minutesAwake),
            "efficiency_pct": .rounded(analysis.efficiency),
            "stage_minutes": hasStages ? .object(Dictionary(uniqueKeysWithValues: stages.map { ($0.key.rawValue, .rounded($0.value)) })) : .null,
            "timeline": .array(timeline.map { [CoachFormat.clock($0.start), .string($0.stage.rawValue), .rounded($0.minutes)] }),
            "sleep_need_min": .rounded(analysis.needMinutes),
            "performance_pct": .rounded(analysis.performance),
            "sleep_debt_after_min": .rounded(analysis.debtAfterMinutes),
            "consistency_pct": .rounded(analysis.consistency),
            "naps": .array(record.naps.map { [
                "from": CoachFormat.local($0.start), "to": CoachFormat.local($0.end), "minutes_asleep": .rounded($0.minutesAsleep),
            ] }),
            "overnight": [
                "hrv_ms": .rounded(record.hrvRmssd), "resting_hr": .rounded(record.restingHR),
                "respiratory_rate": .rounded(record.respiratoryRate, 1),
                "spo2_avg": .rounded(record.spo2Avg, 1), "spo2_min": .rounded(record.spo2Min, 1),
                "skin_temp_c": .rounded(record.bodyTemp, 2),
            ],
            "recovery_next_morning": .rounded(snapshot.value(.recovery, on: key)),
        ]
    }
}

struct HeartRateTool: CoachTool {
    let name = "get_heart_rate"
    let description = "Intraday heart rate for a time window of up to 48 hours, averaged into at most 96 buckets, with minutes per intensity zone. Only days with the watch worn have samples."
    let parameters = [
        CoachParameter("start_time", .string, "Local start time, YYYY-MM-DDTHH:MM."),
        CoachParameter("end_time", .string, "Local end time, YYYY-MM-DDTHH:MM."),
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        var detail = ""
        if let start = try? arguments.time("start_time"), let end = try? arguments.time("end_time") {
            detail = CoachFormat.day(DayKey.string(from: start), language)
                + " " + CoachFormat.format(start, "HH:mm") + "–" + CoachFormat.format(end, "HH:mm")
        }
        return CoachFormat.activity(language == .de ? "Puls ansehen" : "Looking at your heart rate", detail)
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let start = try arguments.time("start_time"), end = try arguments.time("end_time")
        guard start < end else { throw CoachToolError("start_time must be before end_time.") }
        guard end.timeIntervalSince(start) <= 48 * 3600 else { throw CoachToolError("The window is limited to 48 hours.") }
        let samples = IntradaySeries.heartRate(days: snapshot.days, in: DateInterval(start: start, end: end))
        guard let summary = SeriesSummary(samples.map(\.bpm)) else {
            return ["error": "No heart rate samples in this window."]
        }
        let minutes = max(1, (end.timeIntervalSince(start) / 60 / 96).rounded(.up))
        let buckets = Dictionary(grouping: samples) { Int($0.t.timeIntervalSince(start) / 60 / minutes) }
        let resting = snapshot.days[DayKey.string(from: start)]?.restingHR
        let load = StrainEngine.accumulate(samples: samples, restingHR: resting ?? 62, maxHR: snapshot.strainConfig.maxHR)
        return [
            "min_bpm": .rounded(summary.min), "max_bpm": .rounded(summary.max), "mean_bpm": .rounded(summary.mean),
            "bucket_minutes": .number(minutes),
            "columns": ["local_time", "mean_bpm", "max_bpm"],
            "rows": .array(buckets.keys.sorted().map { index in
                let values = buckets[index]!.map(\.bpm)
                let time = start.addingTimeInterval(Double(index) * minutes * 60)
                return [CoachFormat.local(time), .rounded(Stats.mean(values)), .rounded(values.max())]
            }),
            "minutes_with_data": .rounded(load.restMin + load.zones.reduce(0, +)),
            "zone_minutes": zoneMinutes(load.zones),
        ]
    }
}

/// Minuten je Zone, mit englischen Namen.
func zoneMinutes(_ zones: [Double]) -> JSONValue {
    .object(Dictionary(uniqueKeysWithValues: zip(StrainEngine.zoneLabels(.en), zones).map { ($0, .rounded($1)) }))
}

struct OvernightHRVTool: CoachTool {
    let name = "get_overnight_hrv"
    let description = "All 5-minute HRV (RMSSD) readings of one night, with the night's average and the personal 30-day baseline. Kept for 90 days."
    let parameters: [CoachParameter] = [.date]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "HRV der Nacht ansehen" : "Looking at your overnight HRV", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let key = try arguments.day("date")
        guard let record = snapshot.days[key], record.hrvRmssd != nil || record.hrvSamples != nil else {
            return ["date": .string(key), "error": "No HRV recorded for this night."]
        }
        let samples = IntradaySeries.nightHRV(record).prefix(200)
        let baseline = snapshot.recovery[key]?.hrvBaseline // logarithmiert
        return [
            "date": .string(key),
            "average_ms": .rounded(record.hrvRmssd),
            "baseline_ms": .rounded(baseline.map { exp($0.mean) }),
            "baseline_typical_range_ms": baseline.map { [.rounded(exp($0.mean - $0.sd)), .rounded(exp($0.mean + $0.sd))] } ?? .null,
            "columns": ["local_time", "rmssd_ms"],
            "rows": .array(samples.map { [CoachFormat.clock($0.t), .rounded($0.rmssd)] }),
        ]
    }
}

struct WorkoutsTool: CoachTool {
    let name = "get_workouts"
    let description = "Workouts recorded by the watch in a date range (max 200 days) with type, start, duration, average and peak heart rate, calories, workout strain (0-21) and zone minutes where heart rate samples exist."
    let parameters: [CoachParameter] = [.startDate, .endDate]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Workouts ansehen" : "Looking at your workouts", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let range = try arguments.range(maxDays: 200)
        let all = DayKey.keys(from: range.start, to: range.end).compactMap { snapshot.days[$0] }
            .flatMap { day in day.workouts.map { (day, $0) } }
            .sorted { $0.1.start < $1.1.start }
        return [
            "total": .number(Double(all.count)),
            // Bei sehr vielen Einheiten zählen die jüngsten.
            "workouts": .array(all.suffix(120).map { Self.json($0.1, day: $0.0, snapshot) }),
        ]
    }

    static func json(_ workout: Workout, day: DayRecord, _ snapshot: CoachSnapshot) -> JSONValue {
        let samples = day.hrSamples.filter { $0.t >= workout.start && $0.t <= workout.end }
        var fields: [String: JSONValue] = [
            "name": .string(String(workout.name.prefix(80))),
            "start": CoachFormat.local(workout.start),
            "minutes": .rounded(workout.durationMinutes),
            "avg_hr": .rounded(workout.averageHR),
            "kcal": .rounded(workout.calories),
            "strain": .rounded(workout.strain, 1),
        ]
        if samples.count >= 3 {
            let load = StrainEngine.accumulate(samples: samples, restingHR: day.restingHR ?? 62, maxHR: snapshot.strainConfig.maxHR)
            fields["peak_hr"] = .rounded(load.peakHR)
            fields["zone_minutes"] = zoneMinutes(load.zones)
        }
        return .object(fields)
    }
}

struct HealthStatusTool: CoachTool {
    let name = "get_health_status"
    let description = "Health monitor for one day: resting heart rate, HRV, respiratory rate, SpO2 and skin temperature against the personal baseline band, plus the app's alert if several values are off."
    let parameters: [CoachParameter] = [.date]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Gesundheitswerte mit Baseline vergleichen" : "Checking your vitals against baseline", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        Self.json(try arguments.day("date"), snapshot)
    }

    static func json(_ key: String, _ snapshot: CoachSnapshot) -> JSONValue {
        guard let record = snapshot.days[key] else { return ["date": .string(key), "error": "No data for this day."] }
        func records(_ from: Int, _ to: Int) -> [DayRecord] {
            DayKey.keys(from: DayKey.addDays(key, from), to: DayKey.addDays(key, to)).compactMap { snapshot.days[$0] }
        }
        let alert = HealthMonitor.alert(records: records(-9, 0), language: .en)
        return [
            "date": .string(key),
            "metrics": .array(HealthMonitor.evaluate(today: record, history: records(-45, -1)).map { [
                "metric": .string($0.kind.label(.en)), "unit": .string($0.kind.unit(.en)),
                "value": .rounded($0.value, 2),
                "baseline_mean": .rounded($0.baseline?.mean, 2), "baseline_nights": .number(Double($0.baseline?.count ?? 0)),
                "normal_from": .rounded($0.lowerBound, 2), "normal_to": .rounded($0.upperBound, 2),
                "state": .string($0.state.rawValue),
            ] }),
            "alert": .optional(alert?.message),
        ]
    }
}

struct JournalTool: CoachTool {
    let name = "get_journal"
    let description = "Behaviours the user ticked per day (alcohol, late caffeine, late meal, stress, sick, screen before bed, sex, training as cardio, gym or basketball), nicotine (few, mid, lots), how well they ate (bad, mid, good), and how each relates to next-day recovery. Only days with an entry are listed; a missing day means nothing was logged, not that nothing happened."
    let parameters: [CoachParameter] = [.startDate, .endDate]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Journal ansehen" : "Looking at your journal", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let range = try arguments.range(maxDays: 366)
        let entries = snapshot.journal.values
            .filter { $0.date >= range.start && $0.date <= range.end }.sorted { $0.date < $1.date }
        return [
            "days": .array(entries.map { [.string($0.date), .array($0.tokens.map(JSONValue.string))] }),
            "effect_on_next_day_recovery": Self.insights(snapshot),
            "note": "Effects use all logged days, not only this range. They are correlations, not proof.",
        ]
    }

    static func insights(_ snapshot: CoachSnapshot) -> JSONValue {
        .array(snapshot.insights.map { [
            "factor": .string($0.factor.rawValue),
            "avg_recovery_with": .rounded($0.avgWith), "avg_recovery_without": .rounded($0.avgWithout),
            "difference": .rounded($0.delta, 1), "standard_error": .rounded($0.standardError, 1),
            "days_with": .number(Double($0.daysWith)), "days_without": .number(Double($0.daysWithout)),
            "confidence": .string($0.confidence.rawValue),
        ] })
    }
}

struct ProfileTool: CoachTool {
    let name = "get_profile"
    let description = "The user's profile: age, sex, height, weight, maximum heart rate, heart rate zones in bpm, sleep need, Pulse Age with its components, and which dates have data."
    let parameters: [CoachParameter] = []

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        language == .de ? "Profil ansehen" : "Looking at your profile"
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let profile = snapshot.profile
        let resting = snapshot.series(.restingHR, from: DayKey.addDays(snapshot.today, -13), to: snapshot.today).map(\.value)
        let rhr = resting.isEmpty ? 62 : Stats.mean(resting)
        let latestAge = snapshot.ages.keys.max().flatMap { snapshot.ages[$0] }
        return [
            "age": .number(Double(profile.age)), "sex": .string(profile.sex.rawValue),
            "height_cm": .rounded(profile.heightCm), "weight_kg": .rounded(profile.weightKg, 1),
            "max_hr": .rounded(profile.maxHR),
            "max_hr_source": profile.maxHRIsManual ? "set by the user" : "Tanaka formula, an estimate",
            "zones_start_at_bpm": .object(Dictionary(uniqueKeysWithValues: zip(StrainEngine.zoneLabels(.en), StrainEngine.zoneLowerBounds).map {
                ($0, .rounded(rhr + $1 * (profile.maxHR - rhr)))
            })),
            "base_sleep_need_min": .rounded(profile.baseSleepNeedMinutes),
            "pulse_age": latestAge.map { age in [
                "value": .rounded(age.pulseAge, 1), "calibrating": .bool(age.calibrating),
                "vo2max": .rounded(age.vo2max, 1), "vo2max_estimated": .bool(age.vo2maxEstimated),
                "components": .array(age.components.map { ["key": .string($0.key), "delta_years": .rounded($0.deltaYears, 1)] }),
            ] } ?? .null,
            "first_day_with_data": .optional(snapshot.days.keys.min()),
            "last_day_with_data": .optional(snapshot.days.keys.max()),
        ]
    }
}
