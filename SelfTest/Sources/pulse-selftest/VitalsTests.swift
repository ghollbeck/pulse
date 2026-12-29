import Foundation
import PulseCore

/// Vitalwerte (Body Battery, Stress, HRV-Status …) und Wochenüberblick.
/// Nur generierte Daten, keine echten Messwerte.
func runVitalsTests() {
    bandTests()
    demoTests()
    stressTests()
    batteryTests()
    invalidDataTests()
    scoreTests()
    weeklyTests()
}

// MARK: - Aufbau

private let rhr = 50.0
private let maxHR = 190.0

private struct Fixture {
    var days: [String: DayRecord] = [:]
    var now = Date()
    let today: String

    init(count: Int, build: (inout DayRecord, Date, Int) -> Void) {
        // Fester Mittag, damit der laufende Tag nicht von der Uhrzeit des Laufs abhängt.
        today = DayKey.today()
        now = DayKey.date(from: today)!.addingTimeInterval(20 * 3600)
        for offset in stride(from: count - 1, through: 0, by: -1) {
            let key = DayKey.addDays(today, -offset)
            var record = DayRecord(date: key)
            build(&record, DayKey.date(from: key)!, offset)
            record.hrSamples.removeAll { $0.t > now }
            days[key] = record
        }
    }

    func compute() -> [String: VitalsDay] {
        let config = StrainConfig(age: 30, maxHROverride: maxHR)
        var strain: [String: StrainResult] = [:]
        for (key, record) in days {
            strain[key] = StrainEngine.dayStrain(record: record, restingHR: record.restingHR, config: config)
        }
        var records = days
        for (key, record) in days {
            for i in record.workouts.indices {
                records[key]!.workouts[i].strain = StrainEngine.workoutStrain(
                    workout: record.workouts[i], daySamples: record.hrSamples, restingHR: record.restingHR, config: config
                )
            }
        }
        let sleep = SleepEngine.analyze(days: records, strainByDay: strain.mapValues(\.strain))
        return VitalsEngine.compute(VitalsInputs(
            days: records, sleep: sleep, strain: strain, recovery: [:], ages: [:],
            maxHR: maxHR, age: 30, sex: .unspecified, now: now
        ))
    }
}

/// Ruhiger Tag: Schlaf 0–8 Uhr, danach gleichmäßiger Puls.
private func fill(_ record: inout DayRecord, _ start: Date, dayHR: Double, nightHR: Double = 52) {
    record.restingHR = rhr
    record.sleepSessions = [SleepSession(
        id: "s-\(record.date)", start: start, end: start.addingTimeInterval(8 * 3600),
        minutesAsleep: 460, minutesAwake: 20
    )]
    record.hrSamples = (0..<1440).map { minute in
        HRSample(t: start.addingTimeInterval(Double(minute) * 60), bpm: minute < 480 ? nightHR : dayHR)
    }
}

private func setHR(_ record: inout DayRecord, _ start: Date, hours: Range<Double>, bpm: Double) {
    for i in record.hrSamples.indices {
        let hour = record.hrSamples[i].t.timeIntervalSince(start) / 3600
        if hours.contains(hour) { record.hrSamples[i].bpm = bpm }
    }
}

// MARK: - Tests

private func bandTests() {
    section("Vitalwerte – Stufen")
    check([0, 25, 26, 50, 51, 75, 76, 100].map { StressBand($0) } == [.rest, .rest, .low, .low, .medium, .medium, .high, .high], "Stress 25/50/75 wie bei Garmin")
    check([5, 25, 26, 51, 76].map { BodyBatteryBand($0) } == [.veryLow, .veryLow, .low, .medium, .high], "Body Battery 25/50/75")
    check([24, 25, 50, 75, 95].map { ReadinessBand(score: $0) } == [.poor, .low, .moderate, .high, .prime], "Trainingsbereitschaft 25/50/75/95")
    check([0.79, 0.74, 1.44, 1.46, 1.9, 2.0].map { LoadRatioBand($0) } == [.optimal, .low, .optimal, .high, .high, .veryHigh], "Belastungsverhältnis, auf eine Stelle gerundet")
    check([59, 60, 80, 90].map { SleepScoreBand(score: $0) } == [.poor, .fair, .good, .excellent], "Sleep Score 60/80/90")
    check(VO2MaxRating(48.3, age: 34, sex: .male) == .excellent && VO2MaxRating(37.7, age: 34, sex: .female) == .fair, "VO2max-Stufen nach Alter und Geschlecht")
    check(VO2MaxRating(60, age: 5, sex: .male) == .superior && VO2MaxRating(10, age: 120, sex: .unspecified) == .poor, "VO2max-Stufen außerhalb der Altersgruppen")
}

private func demoTests() {
    section("Vitalwerte – Demo-Datensatz")
    let days = DemoData.generate(daysBack: 120, seed: 42)
    let config = StrainConfig(age: 30)
    var strain: [String: StrainResult] = [:]
    var records = days
    for (key, record) in days {
        strain[key] = StrainEngine.dayStrain(record: record, restingHR: record.restingHR, config: config)
        for i in record.workouts.indices {
            records[key]!.workouts[i].strain = StrainEngine.workoutStrain(
                workout: record.workouts[i], daySamples: record.hrSamples, restingHR: record.restingHR, config: config)
        }
    }
    let sleep = SleepEngine.analyze(days: records, strainByDay: strain.mapValues(\.strain))
    let input = VitalsInputs(days: records, sleep: sleep, strain: strain, recovery: [:], ages: [:],
                             maxHR: config.maxHR, age: 30, sex: .unspecified)
    let clock = Date()
    let vitals = VitalsEngine.compute(input)
    let elapsed = Date().timeIntervalSince(clock)
    print("    Laufzeit \(String(format: "%.0f", elapsed * 1000)) ms (Debug, 120 Tage, 28 mit Puls)")
    check(elapsed < 2, "Berechnung bleibt schnell")

    let recent = vitals.values.filter { !$0.curve.isEmpty }.sorted { $0.dateKey < $1.dateKey }
    check(recent.count >= 27, "Kurven für die Tage mit Minutenpuls")
    check(recent.allSatisfy { $0.curve.allSatisfy { (5...100).contains($0.battery) && ($0.stress.map { (0...100).contains($0) } ?? true) } }, "Alle Kurvenwerte im gültigen Bereich")
    for day in recent.suffix(8).dropLast() {
        let battery = day.bodyBattery
        print("    \(day.dateKey) BB \(Int(battery?.low ?? -1))–\(Int(battery?.high ?? -1)) wach \(Int(battery?.atWake ?? -1)) Stress \(Int(day.stress?.average ?? -1)) Sleep \(day.sleepScore?.score ?? -1) TR \(day.readiness?.score ?? -1) Ratio \(String(format: "%.2f", day.load?.ratio ?? -1)) Erholung \(Int(day.recoveryTime?.hours ?? -1)) h HRV \(day.hrvStatus?.status?.label(.en) ?? "–") Status \(day.trainingStatus?.status.label(.en) ?? "–") IM \(Int(day.intensity?.total ?? -1))")
    }
    let settled = recent.dropFirst(3).dropLast()
    check(settled.allSatisfy { ($0.bodyBattery?.high ?? 0) - ($0.bodyBattery?.low ?? 0) > 20 }, "Body Battery hat einen erkennbaren Tagesgang")
    check(settled.allSatisfy { ($0.bodyBattery?.atWake ?? 0) > ($0.bodyBattery?.latest ?? 100) }, "Morgens voller als abends")
    check(vitals.values.filter { $0.curve.isEmpty }.allSatisfy { $0.bodyBattery == nil && $0.stress == nil && $0.load == nil }, "Ohne Minutenpuls keine Body Battery, kein Stress, keine akute Belastung")
    check(recent.first?.bodyBattery?.calibrating == true && settled.last?.bodyBattery?.calibrating == false, "Kalibrierung nur am Anfang")

    var jump = 0.0
    for (a, b) in zip(recent, recent.dropFirst()) {
        guard let end = a.curve.last, let start = b.curve.first else { continue }
        jump = max(jump, abs(end.battery - start.battery))
    }
    check(jump < 5, "Der Ladestand läuft über Mitternacht weiter")
}

private func stressTests() {
    section("Vitalwerte – Stress")
    check(BodyBatteryEngine.stress(reserveFraction: .nan) == nil && BodyBatteryEngine.stress(reserveFraction: .infinity) == nil, "NaN und ∞ ergeben keinen Stresswert")
    check((BodyBatteryEngine.stress(reserveFraction: 0.1, hrvZ: -2) ?? 0) > (BodyBatteryEngine.stress(reserveFraction: 0.1, hrvZ: 2) ?? 100), "Niedrige HRV in der Nacht hebt den Stress")

    let calm = Fixture(count: 4) { record, start, _ in fill(&record, start, dayHR: 58) }
    let tense = Fixture(count: 4) { record, start, _ in fill(&record, start, dayHR: 82) }
    let calmStress = calm.compute()[calm.today]?.stress?.average ?? 100
    let tenseStress = tense.compute()[tense.today]?.stress?.average ?? 0
    check(tenseStress > calmStress + 20, "Höherer Puls in Ruhe ergibt mehr Stress")

    let workout = Fixture(count: 3) { record, start, _ in
        fill(&record, start, dayHR: 60)
        record.workouts = [Workout(id: "w", name: "Laufen", start: start.addingTimeInterval(10 * 3600), end: start.addingTimeInterval(11 * 3600))]
        setHR(&record, start, hours: 10..<11, bpm: 155)
    }
    let day = workout.compute()[workout.today]
    let during = day?.curve.filter { $0.state == .active } ?? []
    check(during.count >= 12 && during.allSatisfy { $0.stress == nil }, "Workout zählt als Aktivität, nicht als Stress")
    check(day?.stress?.bandMinutes[StressBand.high.rawValue] == 0, "Kein hoher Stress durch Sport")

    func walking(_ steps: Double?, bpm: Double) -> VitalsDay? {
        let fixture = Fixture(count: 3) { record, start, _ in
            fill(&record, start, dayHR: 60)
            setHR(&record, start, hours: 10..<11, bpm: bpm)
            if let steps {
                record.stepSamples = (0..<12).map { StepSample(t: start.addingTimeInterval(36_000 + Double($0) * 300), count: steps) }
            }
        }
        return fixture.compute()[fixture.today]
    }
    let highMinutes = { (day: VitalsDay?) in day?.stress?.bandMinutes[StressBand.high.rawValue] ?? -1 }
    check(highMinutes(walking(400, bpm: 92)) == 0 && highMinutes(walking(0, bpm: 92)) == 60, "Gehen erklärt den Puls, Sitzen nicht")
    check(highMinutes(walking(0, bpm: 105)) == 60 && highMinutes(walking(nil, bpm: 105)) == 0, "Mit Schrittdaten bleibt hoher Puls im Sitzen Stress")
    let scale = stride(from: 0.0, through: 0.6, by: 0.01).compactMap { BodyBatteryEngine.stress(reserveFraction: $0) }
    check(zip(scale, scale.dropFirst()).allSatisfy { $0 <= $1 } && scale.first == 0 && scale.last == 100, "Stress steigt gleichmäßig von 0 bis 100")

    section("Schritte im Tagesverlauf")
    let base = DayKey.date(from: "2026-05-05")!
    let buckets = StepSample.buckets([
        SamplePoint(time: base.addingTimeInterval(240), value: 100, end: base.addingTimeInterval(360)),
        SamplePoint(time: base.addingTimeInterval(600), value: 30),
        SamplePoint(time: base.addingTimeInterval(1200), value: 9000, end: base.addingTimeInterval(9000)),
        SamplePoint(time: base, value: .nan),
    ])["2026-05-05"] ?? []
    check(buckets.map(\.count) == [50, 50, 30], "Intervalle auf 5 Minuten verteilt, lange verworfen (\(buckets.map(\.count)))")
    check((try? JSONDecoder().decode(DayRecord.self, from: Data(#"{"date":"2026-01-01","sleepSessions":[],"workouts":[],"hrSamples":[]}"#.utf8)))?.stepSamples == nil, "Alte Datei ohne Schrittverlauf lesbar")

    let short = Fixture(count: 1) { record, start, _ in
        fill(&record, start, dayHR: 60)
        record.hrSamples = Array(record.hrSamples.suffix(from: 600).prefix(90))
        record.sleepSessions = []
    }
    let shortDay = short.compute()[short.today]
    check(shortDay?.stress != nil && shortDay?.stress?.average == nil, "Unter vier Stunden kein Tagesmittel")
}

private func batteryTests() {
    section("Vitalwerte – Body Battery")
    func latest(_ change: @escaping (inout DayRecord, Date) -> Void) -> Double {
        let fixture = Fixture(count: 5) { record, start, _ in
            fill(&record, start, dayHR: 66)
            change(&record, start)
        }
        return fixture.compute()[fixture.today]?.bodyBattery?.latest ?? -1
    }
    let normal = latest { _, _ in }
    let stressed = latest { record, start in setHR(&record, start, hours: 8..<24, bpm: 85) }
    let trained = latest { record, start in setHR(&record, start, hours: 10..<11.5, bpm: 160) }
    let restless = latest { record, start in setHR(&record, start, hours: 0..<8, bpm: 70) }
    check(normal > 5 && normal < 100, "Normaler Tag liegt zwischen den Grenzen (\(Int(normal)))")
    check(stressed < normal, "Stress entlädt")
    check(trained < normal, "Training entlädt")
    check(restless < normal, "Unruhiger Schlaf lädt weniger")

    let gap = Fixture(count: 6) { record, start, offset in
        fill(&record, start, dayHR: 66)
        if offset == 2 || offset == 3 { record.hrSamples = []; record.sleepSessions = [] }
    }
    let result = gap.compute()
    check(result[DayKey.addDays(gap.today, -2)]?.bodyBattery == nil, "Tag ohne Messung bleibt leer")
    check(result[DayKey.addDays(gap.today, -1)]?.bodyBattery?.calibrating == true, "Nach langer Lücke wird neu kalibriert")

    let noRHR = Fixture(count: 3) { record, start, _ in
        fill(&record, start, dayHR: 66)
        record.restingHR = nil
    }
    check(noRHR.compute().values.allSatisfy { $0.bodyBattery == nil && $0.stress == nil }, "Ohne Ruhepuls kein erfundener Wert")
}

private func invalidDataTests() {
    section("Vitalwerte – ungültige Messwerte")
    check(VitalsEngine.compute(VitalsInputs(days: [:], sleep: [:], strain: [:], recovery: [:], ages: [:], maxHR: 190, age: 30, sex: .male)).isEmpty, "Leerer Datensatz")

    let broken = Fixture(count: 40) { record, start, offset in
        fill(&record, start, dayHR: 66)
        let bad: [Double] = [.nan, .infinity, -.infinity, 0, -5]
        record.hrvRmssd = bad[offset % bad.count]
        record.restingHR = offset % 3 == 0 ? rhr : bad[offset % bad.count]
        record.vo2max = bad[offset % bad.count]
        for i in record.hrSamples.indices where i % 7 == 0 { record.hrSamples[i].bpm = bad[i % bad.count] }
        record.workouts = [Workout(id: "x", name: "?", start: start.addingTimeInterval(3600), end: start, averageHR: .nan)]
        // Umgekehrte und leere Schlafspannen kommen in echten Daten vor.
        record.sleepSessions.append(SleepSession(id: "r", start: start.addingTimeInterval(7200), end: start.addingTimeInterval(3600), minutesAsleep: 0, minutesAwake: 0, isMainSleep: false))
    }
    let days = broken.compute()
    check(days.count == 40, "Alle Tage berechnet, kein Absturz")
    let finite = days.values.allSatisfy { day in
        day.curve.allSatisfy { $0.battery.isFinite && ($0.stress?.isFinite ?? true) }
            && (day.stress?.average?.isFinite ?? true)
            && (day.load.map { $0.acute.isFinite && ($0.ratio?.isFinite ?? true) } ?? true)
            && (day.readiness.map { (1...100).contains($0.score) } ?? true)
    }
    check(finite, "Alle Ergebnisse sind endlich")
    check(days.values.allSatisfy { $0.hrvStatus == nil && $0.vo2max == nil && $0.recoveryTime == nil }, "Nur ungültige HRV, VO2max und Workouts: keine Werte")
}

private func scoreTests() {
    section("Vitalwerte – Status und Scores")
    func hrv(last: Double, count: Int = 40, base: Double = 60) -> HRVStatusResult? {
        let fixture = Fixture(count: count) { record, _, offset in
            record.hrvRmssd = offset < 7 ? last : base + (offset % 2 == 0 ? 4 : -4)
        }
        return fixture.compute()[fixture.today]?.hrvStatus
    }
    check(hrv(last: 60)?.status == .balanced, "7-Tage-Mittel im Bereich: ausbalanciert")
    check(hrv(last: 52)?.status == .unbalanced, "Knapp darunter: unausgewogen")
    check(hrv(last: 78)?.status == .unbalanced, "Darüber: unausgewogen")
    check(hrv(last: 38)?.status == .low, "Deutlich darunter: niedrig")
    check(hrv(last: 15, base: 15)?.status == .poor, "Weit unter der Altersnorm: schlecht")
    let early = hrv(last: 60, count: 10)
    check(early != nil && early?.status == nil && early?.range == nil, "Unter drei Wochen: kalibriert, ohne Status")
    check(hrv(last: 60, count: 3) == nil, "Unter vier Nächten kein Mittel")

    // Zwei ruhige Wochen, dann eine Woche mit täglich langem hartem Training.
    func load(_ hard: Int, vo2: @escaping (Int) -> Double?) -> VitalsDay? {
        let fixture = Fixture(count: 28) { record, start, offset in
            fill(&record, start, dayHR: 66)
            setHR(&record, start, hours: 9..<9.5, bpm: 130)
            if offset < hard { setHR(&record, start, hours: 10..<12, bpm: 170) }
            record.vo2max = vo2(offset)
        }
        return fixture.compute()[fixture.today]
    }
    let steady = load(0) { _ in 45 }
    check(steady?.load?.band == .optimal && abs((steady?.load?.ratio ?? 0) - 1) < 0.1, "Gleiche Last: Verhältnis um 1, optimal")
    check(steady?.trainingStatus?.status == .maintaining, "Gleiche Last, gleiche VO2max: Formerhalt")
    check(load(0) { $0 < 14 ? 47 : 45 }?.trainingStatus?.status == .productive, "Steigende VO2max: Formaufbau")
    check(load(0) { $0 < 14 ? 43 : 45 }?.trainingStatus?.status == .unproductive, "Fallende VO2max: unproduktiv")
    let spike = load(6) { _ in 45 }
    check(spike?.load?.band == .veryHigh && spike?.trainingStatus?.status == .overreaching, "Lastsprung: sehr hoch, Überbelastung")
    check(load(0) { _ in nil }?.trainingStatus == nil, "Ohne VO2max kein Trainingszustand")

    let few = Fixture(count: 6) { record, start, _ in fill(&record, start, dayHR: 66) }.compute()
    check(few.values.allSatisfy { $0.load?.ratio == nil }, "Unter zwei Wochen kein Belastungsverhältnis")

    func withWorkout(bpm: Double) -> Fixture {
        Fixture(count: 3) { record, start, offset in
            fill(&record, start, dayHR: 66)
            guard offset == 0 else { return }
            record.workouts = [Workout(id: "w", name: "Laufen", start: start.addingTimeInterval(17 * 3600), end: start.addingTimeInterval(19 * 3600))]
            setHR(&record, start, hours: 17..<19, bpm: bpm)
        }
    }
    let trained = withWorkout(bpm: 165)
    let result = trained.compute()
    let time = result[trained.today]?.recoveryTime
    check((time?.hours ?? 0) > 24 && (time?.hours ?? 0) <= 96, "Hartes Training: über ein Tag Erholungszeit")
    check(abs((time?.hours ?? 0) - (time?.hours(at: trained.now.addingTimeInterval(3600)) ?? 0) - 1) < 0.01, "Erholungszeit läuft als Countdown ab")
    check(time?.hours(at: trained.now.addingTimeInterval(400 * 3600)) == 0, "Countdown endet bei 0")
    check(result[DayKey.addDays(trained.today, -1)]?.recoveryTime == nil, "Ohne aufgezeichnete Einheit keine Erholungszeit")

    let readiness = result[trained.today]?.readiness
    check(readiness.map { abs($0.factors.reduce(0) { $0 + $1.weight } - 1) < 0.001 } == true, "Gewichte der Trainingsbereitschaft ergeben 1")
    let easy = withWorkout(bpm: 85)
    check((readiness?.score ?? 100) < (easy.compute()[easy.today]?.readiness?.score ?? 0), "Frische Belastung senkt die Trainingsbereitschaft")

    let minutes = result[trained.today]?.intensity
    check(minutes.map { $0.total == $0.moderate + 2 * $0.vigorous && $0.vigorous >= 115 } == true, "Intensive Minuten zählen doppelt")
}

private func weeklyTests() {
    section("Wochenüberblick")
    func summary(count: Int = 15, _ build: @escaping (inout DayRecord, Date, Int) -> Void) -> WeeklySummary {
        let fixture = Fixture(count: count, build: build)
        let sleep = SleepEngine.analyze(days: fixture.days)
        return WeeklySummaryEngine.compute(
            selectedKey: fixture.today, today: fixture.today, days: fixture.days,
            sleep: sleep, strain: [:], recovery: [:], vitals: fixture.compute()
        )
    }
    let steady = summary { record, start, _ in fill(&record, start, dayHR: 66); record.steps = 8000 }
    check(steady.takeaway == .steady, "Zwei gleiche Wochen: stabil")
    check(steady.lastKey == DayKey.addDays(DayKey.today(), -1), "Der laufende Tag zählt nicht mit")
    check(steady.row(.steps)?.delta == 0, "Schritte unverändert")

    let short = summary { record, start, offset in
        fill(&record, start, dayHR: 66)
        if offset <= 7 { record.sleepSessions[0].minutesAsleep = 380 }
    }
    check(short.takeaway == .shortSleep(minutes: 80), "Kürzerer Schlaf wird genannt")
    check(short.row(.sleep)?.improved == false, "Weniger Schlaf gilt als schlechter")

    let single = summary(count: 6) { record, start, _ in fill(&record, start, dayHR: 66); record.steps = 5000 }
    check(single.takeaway == .noComparison && single.row(.steps)?.current == 5000, "Erste Woche: Werte ohne Vergleich")
    check(summary(count: 2) { _, _, _ in }.takeaway == .notEnoughData, "Zu wenig Daten")
}
