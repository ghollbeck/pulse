import SwiftUI

struct VitalFact: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

struct VitalFactor: Identifiable {
    let label: String
    let detail: String
    let score: Double
    var id: String { label }
}

/// Fertig aufbereiteter Wert für Kachel und Detailseite.
struct VitalReading {
    let kind: VitalKind
    /// nil = keine Daten.
    var value: String?
    var unit = ""
    var status: String
    var color: Color
    var note: String
    var fraction: Double?
    var segments: [VitalSegment] = []
    var activeIndex: Int?
    var facts: [VitalFact] = []
    var factors: [VitalFactor] = []

    var accessibilityValue: String {
        guard let value else { return status }
        return "\(value) \(unit), \(status)"
    }
}

/// Übersetzt die Engine-Ergebnisse eines Tages in Texte, Farben und Skalen.
@MainActor
struct VitalReader {
    let model: AppModel
    let day: VitalsDay?
    let record: DayRecord?
    private let health: [HealthMetricStatus]
    private let lang: PulseLanguage

    init(_ model: AppModel) {
        self.model = model
        day = model.vitals[model.selectedDayKey]
        record = model.selectedRecord
        health = model.healthStatuses
        lang = model.language
    }

    private func loc(_ de: String, _ en: String) -> String { model.loc(de, en) }

    func reading(_ kind: VitalKind) -> VitalReading {
        let result: VitalReading?
        switch kind {
        case .trainingReadiness: result = readiness
        case .bodyBattery: result = bodyBattery
        case .stress: result = stress
        case .hrvStatus: result = hrvStatus
        case .sleepScore: result = sleepScore
        case .recoveryTime: result = recoveryTime
        case .trainingStatus: result = trainingStatus
        case .acuteLoad: result = acuteLoad
        case .intensityMinutes: result = intensity
        case .vo2max: result = vo2max
        case .fitnessAge: result = fitnessAge
        case .restingHR: result = monitored(.restingHR, kind)
        case .respiration: result = monitored(.respiratoryRate, kind)
        case .pulseOx: result = monitored(.spo2, kind)
        }
        return result ?? VitalReading(
            kind: kind, value: nil, status: loc("Keine Daten", "No data"),
            color: Theme.textSecondary, note: missingNote(kind)
        )
    }

    private var calibrating: String { loc("Kalibriert", "Calibrating") }

    private func missingNote(_ kind: VitalKind) -> String {
        switch kind {
        case .trainingReadiness: return loc("Braucht mindestens Schlaf oder HFV-Status und einen weiteren Faktor wie eine aufgezeichnete Einheit.", "Needs at least sleep or HRV Status plus another factor, such as a recorded workout.")
        case .bodyBattery, .stress: return loc("Braucht Minutenpuls und einen Ruhepuls. Der Minutenpuls bleibt 28 Tage gespeichert.", "Needs minute heart rate and a resting heart rate. Minute heart rate is kept for 28 days.")
        case .hrvStatus: return loc("Braucht HRV aus mindestens 4 der letzten 7 Nächte.", "Needs HRV from at least 4 of the last 7 nights.")
        case .sleepScore: return loc("Für diese Nacht ist kein Schlaf erfasst.", "No sleep was recorded for this night.")
        case .recoveryTime: return loc("In den letzten 28 Tagen ist keine Einheit aufgezeichnet.", "No workout was recorded in the last 28 days.")
        case .trainingStatus: return loc("Kein Zustand: Braucht zwei Wochen Pulsdaten und VO2max-Werte aus vier Wochen.", "No status: needs two weeks of heart rate data and VO2 max values from four weeks.")
        case .acuteLoad: return loc("Braucht Minutenpuls von diesem Tag und mindestens 4 der letzten 7 Tage.", "Needs minute heart rate for this day and at least 4 of the last 7 days.")
        case .intensityMinutes: return loc("Für diesen Tag gibt es keine Pulsdaten.", "There is no heart rate data for this day.")
        case .vo2max, .fitnessAge: return loc("Google Health hat noch keine VO2max geliefert, und für eine Schätzung fehlen Ruhepulswerte.", "Google Health has not provided a VO2 max yet, and there are too few resting heart rates for an estimate.")
        case .restingHR, .respiration, .pulseOx: return loc("Für diese Nacht liegt kein Messwert vor.", "There is no reading for this night.")
        }
    }

    // MARK: Gesamtwert

    private var readiness: VitalReading? {
        guard let result = day?.readiness else { return nil }
        let band = result.band
        let notes = [
            loc("Lass deinen Körper sich erholen.", "Let your body recover."),
            loc("Heute langsamer angehen lassen.", "Time to slow down today."),
            loc("Bereit für normales Training.", "Good to go for normal training."),
            loc("Bereit für eine harte Einheit.", "Ready for a hard session."),
            loc("Bestmöglich erholt, ideal für einen Wettkampf.", "Best possible shape, ideal for a race."),
        ]
        return VitalReading(
            kind: .trainingReadiness, value: "\(result.score)", status: band.label(lang), color: band.color,
            note: notes[band.rawValue], fraction: Double(result.score) / 100,
            segments: segments(ReadinessBand.allCases.map { ($0.label(lang), $0.color) }, ends: [24.5, 49.5, 74.5, 94.5, 100], total: 100,
                               ranges: ["1–24", "25–49", "50–74", "75–94", "95–100"]),
            activeIndex: band.rawValue,
            factors: result.factors.map { factor in
                VitalFactor(
                    label: label(factor.kind),
                    detail: loc("Gewicht \(VitalFormat.whole(factor.weight * 100)) %", "Weight \(VitalFormat.whole(factor.weight * 100))%"),
                    score: factor.score
                )
            }
        )
    }

    private func label(_ kind: ReadinessFactor.Kind) -> String {
        switch kind {
        case .sleepScore: return VitalKind.sleepScore.title(lang)
        case .recoveryTime: return VitalKind.recoveryTime.title(lang)
        case .hrvStatus: return VitalKind.hrvStatus.title(lang)
        case .load: return loc("Belastungsverhältnis", "Load ratio")
        case .sleepHistory: return loc("Schlaf, 3 Nächte davor", "Sleep, 3 nights before")
        case .stressHistory: return loc("Stress, 3 Tage davor", "Stress, 3 days before")
        }
    }

    // MARK: Tagesverlauf

    private var bodyBattery: VitalReading? {
        guard let battery = day?.bodyBattery else { return nil }
        let band = BodyBatteryBand(battery.latest)
        let notes = [
            loc("Fast leer. Zeit für Ruhe und einen frühen Abend.", "Nearly empty. Time for rest and an early night."),
            loc("Niedrige Reserve. Nichts Hartes mehr einplanen.", "Low reserve. Avoid anything hard."),
            loc("Genug Energie für den Alltag und lockeres Training.", "Enough energy for daily life and easy training."),
            loc("Volle Reserve, ein guter Zeitpunkt für Belastung.", "Full reserve, a good time for effort."),
        ]
        var facts = [
            VitalFact(label: loc("Geladen", "Charged"), value: "+\(VitalFormat.whole(battery.charged))"),
            VitalFact(label: loc("Entladen", "Drained"), value: "−\(VitalFormat.whole(battery.drained))"),
            VitalFact(label: loc("Höchster Stand", "Highest"), value: VitalFormat.whole(battery.high)),
            VitalFact(label: loc("Niedrigster Stand", "Lowest"), value: VitalFormat.whole(battery.low)),
        ]
        if let wake = battery.atWake {
            facts.append(VitalFact(label: loc("Beim Aufwachen", "At wake-up"), value: VitalFormat.whole(wake)))
        }
        return VitalReading(
            kind: .bodyBattery, value: VitalFormat.whole(battery.latest),
            status: battery.calibrating ? calibrating : band.label(lang),
            color: battery.calibrating ? Theme.textSecondary : band.color,
            note: battery.calibrating
                ? loc("Der Startwert ist noch unbekannt. Nach zwei Tagen mit Messung wird der Stand verlässlich.", "The starting level is still unknown. It becomes reliable after two measured days.")
                : notes[band.rawValue],
            fraction: battery.latest / 100,
            segments: segments(BodyBatteryBand.allCases.map { ($0.label(lang), $0.color) }, ends: [25.5, 50.5, 75.5, 100], total: 100,
                               ranges: ["5–25", "26–50", "51–75", "76–100"]),
            activeIndex: band.rawValue, facts: facts
        )
    }

    private var stress: VitalReading? {
        guard let stress = day?.stress else { return nil }
        let scale = segments(StressBand.allCases.map { ($0.label(lang), $0.color) }, ends: [25.5, 50.5, 75.5, 100], total: 100,
                             ranges: ["0–25", "26–50", "51–75", "76–100"])
        var facts: [VitalFact] = []
        if let latest = stress.latest {
            facts.append(VitalFact(label: loc("Zuletzt", "Latest"), value: VitalFormat.whole(latest)))
        }
        guard let average = stress.average else {
            return VitalReading(
                kind: .stress, value: stress.latest.map(VitalFormat.whole), status: loc("Zu wenig Daten", "Too little data"),
                color: Theme.textSecondary,
                note: loc("Für ein Tagesmittel fehlen noch vier Stunden Messung. Angezeigt wird der letzte Wert.", "A daily average needs four hours of measurement. This is the latest value."),
                fraction: stress.latest.map { $0 / 100 }, segments: scale, facts: facts
            )
        }
        let band = StressBand(average)
        let notes = [
            loc("Ein ruhiger Tag für deinen Körper.", "A calm day for your body."),
            loc("Normale Anspannung im Tagesmittel.", "Normal tension on average."),
            loc("Dein Körper war länger angespannt. Pausen helfen.", "Your body was tense for longer. Breaks help."),
            loc("Sehr hohe Anspannung. Gönn dir bewusst Ruhe.", "Very high tension. Make time to rest."),
        ]
        facts.insert(VitalFact(label: loc("Tagesmittel", "Daily average"), value: VitalFormat.whole(average)), at: 0)
        return VitalReading(
            kind: .stress, value: VitalFormat.whole(average), status: band.label(lang), color: band.color,
            note: notes[band.rawValue], fraction: average / 100, segments: scale, activeIndex: band.rawValue, facts: facts
        )
    }

    // MARK: Nacht

    private var hrvStatus: VitalReading? {
        guard let hrv = day?.hrvStatus else { return nil }
        var facts = [VitalFact(label: loc("7-Tage-Mittel", "7-day average"), value: "\(VitalFormat.whole(hrv.weekAverage)) ms")]
        if let last = hrv.lastNight {
            facts.append(VitalFact(label: loc("Letzte Nacht", "Last night"), value: "\(VitalFormat.whole(last)) ms"))
        }
        if let range = hrv.range {
            facts.append(VitalFact(label: loc("Normalbereich", "Normal range"), value: rangeText(range) + " ms"))
        }
        facts.append(VitalFact(label: loc("Nächte in der Baseline", "Nights in baseline"), value: "\(hrv.nights)"))

        guard let status = hrv.status else {
            return VitalReading(
                kind: .hrvStatus, value: VitalFormat.whole(hrv.weekAverage), unit: "ms", status: calibrating, color: Theme.textSecondary,
                note: loc("Nacht \(hrv.nights) von \(HRVStatusResult.nightsNeeded). Danach kennt Pulse deinen Normalbereich.", "Night \(hrv.nights) of \(HRVStatusResult.nightsNeeded). After that Pulse knows your normal range."),
                facts: facts
            )
        }
        var reading = VitalReading(
            kind: .hrvStatus, value: VitalFormat.whole(hrv.weekAverage), unit: "ms", status: status.label(lang), color: status.color,
            note: "", facts: facts
        )
        switch status {
        case .balanced: reading.note = loc("Dein 7-Tage-Mittel liegt in deinem Normalbereich.", "Your 7-day average is within your normal range.")
        case .unbalanced:
            reading.note = hrv.range.map { hrv.weekAverage > $0.upperBound } == true
                ? loc("Dein 7-Tage-Mittel liegt über deinem Normalbereich.", "Your 7-day average is above your normal range.")
                : loc("Dein 7-Tage-Mittel liegt unter deinem Normalbereich. Achte auf Erholung.", "Your 7-day average is below your normal range. Look after recovery.")
        case .low: reading.note = loc("Dein 7-Tage-Mittel liegt deutlich unter deinem Normalbereich.", "Your 7-day average is well below your normal range.")
        case .poor: reading.note = loc("Deine Werte liegen weit unter dem Üblichen für dein Alter.", "Your values are far below what is usual for your age.")
        }
        if let range = hrv.range {
            // Bandkanten wie in der Engine: „niedrig“ beginnt eine halbe Bandbreite tiefer.
            let ratio = (range.upperBound / range.lowerBound).squareRoot()
            let lowEdge = range.lowerBound / ratio
            let start = lowEdge / ratio
            let end = range.upperBound * ratio
            let edges = [lowEdge, range.lowerBound, range.upperBound, end]
            reading.segments = segments(
                [(HRVStatus.low.label(lang), HRVStatus.low.color), (HRVStatus.unbalanced.label(lang), HRVStatus.unbalanced.color),
                 (HRVStatus.balanced.label(lang), HRVStatus.balanced.color), (HRVStatus.unbalanced.label(lang), HRVStatus.unbalanced.color)],
                ends: edges.map { $0 - start }, total: end - start,
                ranges: ["< \(VitalFormat.whole(lowEdge))", rangeText(lowEdge...range.lowerBound), rangeText(range), "> \(VitalFormat.whole(range.upperBound))"]
            )
            reading.fraction = Stats.clamp((hrv.weekAverage - start) / (end - start), 0, 1)
            switch status {
            case .low, .poor: reading.activeIndex = 0
            case .balanced: reading.activeIndex = 2
            case .unbalanced: reading.activeIndex = hrv.weekAverage > range.upperBound ? 3 : 1
            }
        }
        return reading
    }

    private var sleepScore: VitalReading? {
        guard let sleep = day?.sleepScore else { return nil }
        let band = sleep.band
        let notes = [
            loc("Eine schwache Nacht. Heute früher ins Bett.", "A weak night. Go to bed earlier today."),
            loc("Ausreichend, mit Luft nach oben.", "Fair, with room to improve."),
            loc("Eine gute Nacht.", "A good night."),
            loc("Eine ausgezeichnete Nacht.", "An excellent night."),
        ]
        let analysis = model.sleep(for: model.selectedDayKey)
        return VitalReading(
            kind: .sleepScore, value: "\(sleep.score)", status: band.label(lang), color: band.color,
            note: notes[band.rawValue], fraction: Double(sleep.score) / 100,
            segments: segments(SleepScoreBand.allCases.map { ($0.label(lang), $0.color) }, ends: [59.5, 79.5, 89.5, 100], total: 100,
                               ranges: ["0–59", "60–79", "80–89", "90–100"]),
            activeIndex: band.rawValue,
            factors: sleep.parts.map { part, score in
                switch part {
                case .duration:
                    return VitalFactor(label: loc("Dauer", "Duration"), detail: analysis.map { loc("\(Fmt.hm($0.sleptMinutes)) von \(Fmt.hm($0.needMinutes)) h", "\(Fmt.hm($0.sleptMinutes)) of \(Fmt.hm($0.needMinutes)) h") } ?? "", score: score)
                case .restorative:
                    return VitalFactor(label: loc("Tief- und REM-Schlaf", "Deep and REM sleep"), detail: analysis.map { "\(Fmt.hm($0.restorativeMinutes)) h" } ?? "", score: score)
                case .efficiency:
                    return VitalFactor(label: loc("Effizienz", "Efficiency"), detail: analysis?.efficiency.map { "\(VitalFormat.whole($0)) %" } ?? "", score: score)
                case .calm:
                    return VitalFactor(label: loc("Ruhe in der Nacht", "Overnight calm"), detail: loc("aus dem Puls", "from heart rate"), score: score)
                }
            }
        )
    }

    // MARK: Training

    private var recoveryTime: VitalReading? {
        guard let time = day?.recoveryTime else { return nil }
        // Heute läuft der Countdown weiter, auch ohne neue Berechnung.
        let isToday = model.selectedDayKey == DayKey.today()
        let hours = isToday ? time.hours(at: Date()) : time.hours
        let band = RecoveryTimeBand(hours: hours)
        let notes = [
            loc("Du bist bereit für die nächste harte Einheit.", "You are ready for the next hard session."),
            loc("Lockeres Training passt, hartes morgen wieder.", "Easy training is fine, hard again tomorrow."),
            loc("Halte es locker, bis die Zeit abgelaufen ist.", "Keep it easy until the time is up."),
            loc("Plane Ruhe oder sehr lockere Bewegung ein.", "Plan rest or very easy movement."),
        ]
        var facts = [
            VitalFact(label: loc("Letzte Einheit", "Last workout"), value: time.lastWorkout.name),
            VitalFact(label: loc("Beendet", "Finished"), value: "\(Fmt.dayShort(DayKey.string(from: time.lastWorkout.end))) \(Fmt.clock(time.lastWorkout.end))"),
        ]
        if let strain = time.lastWorkout.strain {
            facts.append(VitalFact(label: "Strain", value: VitalFormat.decimal(strain)))
        }
        if hours > 0 {
            facts.append(VitalFact(label: loc("Erholt ab", "Recovered at"), value: "\(Fmt.dayShort(DayKey.string(from: time.readyAt))) \(Fmt.clock(time.readyAt))"))
        }
        return VitalReading(
            kind: .recoveryTime, value: VitalFormat.whole(hours.rounded(.up)), unit: "h", status: band.label(lang), color: band.color,
            note: notes[band.rawValue], fraction: hours / RecoveryTimeResult.maximumHours,
            segments: segments(RecoveryTimeBand.allCases.map { ($0.label(lang), $0.color) }, ends: [3, 24, 48, 96], total: 96,
                               ranges: ["0 h", "< 24 h", "24–48 h", "> 48 h"]),
            activeIndex: band.rawValue, facts: facts
        )
    }

    private var trainingStatus: VitalReading? {
        guard let result = day?.trainingStatus else { return nil }
        let change = (result.vo2Change >= 0 ? "+" : "−") + VitalFormat.decimal(abs(result.vo2Change)) + " %"
        var facts = [
            VitalFact(label: loc("Belastungsverhältnis", "Load ratio"), value: VitalFormat.decimal(result.ratio)),
            VitalFact(label: loc("VO2max, 2 gegen 2 Wochen", "VO2 max, 2 vs 2 weeks"), value: change),
        ]
        if let hrv = day?.hrvStatus?.status {
            facts.append(VitalFact(label: VitalKind.hrvStatus.title(lang), value: hrv.label(lang)))
        }
        return VitalReading(
            kind: .trainingStatus, value: result.status.label(lang), status: loc("Verhältnis \(VitalFormat.decimal(result.ratio))", "Ratio \(VitalFormat.decimal(result.ratio))"),
            color: result.status.color, note: result.status.meaning(lang), facts: facts
        )
    }

    private var acuteLoad: VitalReading? {
        guard let load = day?.load else { return nil }
        var facts = [VitalFact(label: loc("Akut, 7 Tage", "Acute, 7 days"), value: VitalFormat.whole(load.acute))]
        if let chronic = load.chronic {
            facts.append(VitalFact(label: loc("Chronisch, je Woche", "Chronic, per week"), value: VitalFormat.whole(chronic)))
        }
        guard let ratio = load.ratio, let band = load.band else {
            return VitalReading(
                kind: .acuteLoad, value: VitalFormat.whole(load.acute), status: calibrating, color: Theme.textSecondary,
                note: load.chronic == nil
                    ? loc("Das Verhältnis erscheint nach zwei Wochen mit Pulsdaten.", "The ratio appears after two weeks of heart rate data.")
                    : loc("Deine Grundlast ist zu klein für ein sinnvolles Verhältnis.", "Your base load is too small for a meaningful ratio."),
                facts: facts
            )
        }
        facts.append(VitalFact(label: loc("Belastungsverhältnis", "Load ratio"), value: VitalFormat.decimal(ratio)))
        if let range = load.optimalRange {
            facts.append(VitalFact(label: loc("Optimaler Bereich", "Optimal range"), value: rangeText(range)))
        }
        let notes = [
            loc("Weniger Last als gewohnt.", "Less load than usual."),
            loc("Akute und langfristige Last passen zusammen.", "Short-term and long-term load are in balance."),
            loc("Mehr Last als gewohnt. Behalte die Erholung im Blick.", "More load than usual. Keep an eye on recovery."),
            loc("Viel mehr Last als gewohnt. Plane leichtere Tage ein.", "Far more load than usual. Plan easier days."),
        ]
        return VitalReading(
            kind: .acuteLoad, value: VitalFormat.whole(load.acute), status: band.label(lang), color: band.color,
            note: notes[band.rawValue], fraction: min(ratio / 2.5, 1),
            segments: segments(LoadRatioBand.allCases.map { ($0.label(lang), $0.color) }, ends: [0.75, 1.45, 1.95, 2.5], total: 2.5,
                               ranges: [VitalFormat.decimal(0.8), VitalFormat.decimal(1.4), VitalFormat.decimal(1.9), VitalFormat.decimal(2)].enumerated().map { index, text in
                                   switch index {
                                   case 0: return "< \(text)"
                                   case 1: return "\(VitalFormat.decimal(0.8))–\(text)"
                                   case 2: return "\(VitalFormat.decimal(1.5))–\(text)"
                                   default: return "≥ \(text)"
                                   }
                               }),
            activeIndex: band.rawValue, facts: facts
        )
    }

    private var intensity: VitalReading? {
        guard let minutes = day?.intensity else { return nil }
        let goal = IntensityMinutes.weeklyGoal
        let reached = minutes.weekTotal >= goal
        return VitalReading(
            kind: .intensityMinutes, value: VitalFormat.whole(minutes.weekTotal), unit: "min",
            status: reached ? loc("Ziel erreicht", "Goal reached") : loc("\(VitalFormat.whole(minutes.weekTotal / goal * 100)) % vom Ziel", "\(VitalFormat.whole(minutes.weekTotal / goal * 100))% of goal"),
            color: reached ? Theme.green : Theme.orange,
            note: reached
                ? loc("Du hast das Wochenziel von 150 Minuten geschafft.", "You have reached the weekly goal of 150 minutes.")
                : loc("Noch \(VitalFormat.whole(goal - minutes.weekTotal)) Minuten bis zum Wochenziel.", "\(VitalFormat.whole(goal - minutes.weekTotal)) minutes to go this week."),
            fraction: min(minutes.weekTotal / (goal * 2), 1),
            segments: segments([(loc("Unter dem Ziel", "Below goal"), Theme.orange), (loc("Ziel erreicht", "Goal reached"), Theme.green)],
                               ends: [goal, goal * 2], total: goal * 2, ranges: ["0–149", "≥ 150"]),
            activeIndex: reached ? 1 : 0,
            facts: [
                VitalFact(label: loc("Mäßig an diesem Tag", "Moderate this day"), value: "\(VitalFormat.whole(minutes.moderate)) min"),
                VitalFact(label: loc("Intensiv an diesem Tag", "Vigorous this day"), value: "\(VitalFormat.whole(minutes.vigorous)) min × 2"),
                VitalFact(label: loc("Seit Montag", "Since Monday"), value: "\(VitalFormat.whole(minutes.weekTotal)) min"),
                VitalFact(label: loc("Wochenziel", "Weekly goal"), value: "\(VitalFormat.whole(goal)) min"),
            ]
        )
    }

    private var vo2max: VitalReading? {
        guard let vo2 = day?.vo2max else { return nil }
        let limits = VO2MaxRating.thresholds(age: model.age, sex: model.sex)
        let start = limits[0] - 10
        let end = limits[3] + 8
        let d = { (value: Double) in VitalFormat.decimal(value) }
        return VitalReading(
            kind: .vo2max, value: d(vo2.value), unit: "ml/kg/min",
            status: vo2.rating.label(lang), color: vo2.rating.color,
            note: vo2.estimated
                ? loc("Aus Maximal- und Ruhepuls geschätzt, nicht gemessen.", "Estimated from maximum and resting heart rate, not measured.")
                : loc("Im Vergleich zu Menschen deiner Altersgruppe.", "Compared with people in your age group."),
            fraction: Stats.clamp((vo2.value - start) / (end - start), 0, 1),
            segments: segments(VO2MaxRating.allCases.map { ($0.label(lang), $0.color) }, ends: limits.map { $0 - start } + [end - start], total: end - start,
                               ranges: ["< \(d(limits[0]))", "\(d(limits[0]))–\(d(limits[1]))", "\(d(limits[1]))–\(d(limits[2]))", "\(d(limits[2]))–\(d(limits[3]))", "≥ \(d(limits[3]))"]),
            activeIndex: vo2.rating.rawValue,
            facts: [
                VitalFact(label: loc("Herkunft", "Source"), value: vo2.estimated ? loc("geschätzt", "estimated") : "Google Health"),
                VitalFact(label: loc("Alter im Profil", "Age in profile"), value: "\(model.age)"),
            ]
        )
    }

    private var fitnessAge: VitalReading? {
        guard let value = day?.fitnessAge else { return nil }
        let delta = value - Double(model.age)
        let index = delta <= -1 ? 0 : (delta >= 1 ? 2 : 1)
        let labels = [loc("Jünger", "Younger"), loc("Wie dein Alter", "Your age"), loc("Älter", "Older")]
        let colors = [Theme.green, Theme.teal, Theme.orange]
        let years = VitalFormat.whole(abs(delta))
        return VitalReading(
            kind: .fitnessAge, value: VitalFormat.whole(value), unit: loc("Jahre", "years"), status: labels[index], color: colors[index],
            note: [
                loc("Deine Ausdauer entspricht der eines \(years) Jahre jüngeren Menschen.", "Your endurance matches someone \(years) years younger."),
                loc("Deine Ausdauer passt zu deinem Alter.", "Your endurance matches your age."),
                loc("Deine Ausdauer entspricht der eines \(years) Jahre älteren Menschen.", "Your endurance matches someone \(years) years older."),
            ][index],
            fraction: Stats.clamp((delta + 20) / 40, 0, 1),
            segments: segments(Array(zip(labels, colors)), ends: [19, 21, 40], total: 40,
                               ranges: ["< \(model.age)", "\(model.age)", "> \(model.age)"]),
            activeIndex: index,
            facts: [
                VitalFact(label: loc("Dein Alter", "Your age"), value: "\(model.age)"),
                VitalFact(label: loc("VO2max", "VO2 max"), value: day?.vo2max.map { VitalFormat.decimal($0.value) } ?? "–"),
            ]
        )
    }

    // MARK: Gemessene Nachtwerte

    private func monitored(_ metric: HealthMetricKind, _ kind: VitalKind) -> VitalReading? {
        guard let status = health.first(where: { $0.kind == metric }), let value = status.value, value.isFinite else { return nil }
        let unit = metric.unit(lang)
        var facts: [VitalFact] = []
        let week = model.trend(7) { kind.historyValue(VitalsDay(dateKey: $0.date), $0) }.map(\.value)
        if week.count >= 4 {
            facts.append(VitalFact(label: loc("7-Tage-Mittel", "7-day average"), value: "\(metric.formatted(Stats.mean(week))) \(unit)"))
        }
        if let baseline = status.baseline {
            facts.append(VitalFact(label: loc("30-Tage-Mittel", "30-day average"), value: "\(metric.formatted(baseline.mean)) \(unit)"))
        }
        if metric == .spo2, let low = record?.spo2Min, low.isFinite {
            facts.append(VitalFact(label: loc("Niedrigster Wert", "Lowest"), value: "\(metric.formatted(low)) %"))
        }

        var reading = VitalReading(
            kind: kind, value: metric.formatted(value), unit: unit, status: "", color: Theme.textSecondary, note: "", facts: facts
        )
        switch status.state {
        case .calibrating, .noData:
            reading.status = calibrating
            reading.note = loc("Nach 5 Nächten kennt Pulse deinen Normalbereich.", "Pulse knows your normal range after 5 nights.")
        case .inRange:
            reading.status = loc("Im Normalbereich", "In normal range")
            reading.note = loc("Alles wie gewohnt.", "Everything as usual.")
        case .above:
            reading.status = loc("Erhöht", "Elevated")
            reading.note = loc("Höher als sonst bei dir.", "Higher than usual for you.")
        case .below:
            reading.status = loc("Niedrig", "Low")
            reading.note = loc("Niedriger als sonst bei dir.", "Lower than usual for you.")
        }
        guard let lower = status.lowerBound else { return reading }
        // Ein niedriger Ruhepuls ist kein Warnzeichen, ein niedriger Sauerstoffwert schon.
        let lowColor = metric == .spo2 ? Theme.orange : Theme.strainBlue
        reading.color = status.state == .below ? lowColor : Theme.bandColor(status.state)

        let below = (loc("Niedrig", "Low"), lowColor)
        let normal = (loc("Normalbereich", "Normal range"), Theme.green)
        if let upper = status.upperBound, upper > lower {
            let margin = (upper - lower) / 2
            let start = lower - margin
            let total = upper - lower + 2 * margin
            reading.segments = segments([below, normal, (loc("Erhöht", "Elevated"), Theme.orange)], ends: [margin, total - margin, total], total: total,
                                        ranges: ["< \(metric.formatted(lower))", "\(metric.formatted(lower))–\(metric.formatted(upper))", "> \(metric.formatted(upper))"])
            reading.fraction = Stats.clamp((value - start) / total, 0, 1)
            reading.activeIndex = status.state == .below ? 0 : (status.state == .above ? 2 : 1)
        } else {
            // Sättigung: nach oben ist bei 100 % Schluss.
            let start = min(lower - 5, 88)
            let total = max(100 - start, 1)
            reading.segments = segments([below, normal], ends: [lower - start, total], total: total,
                                        ranges: ["< \(metric.formatted(lower))", "≥ \(metric.formatted(lower))"])
            reading.fraction = Stats.clamp((value - start) / total, 0, 1)
            reading.activeIndex = status.state == .below ? 0 : 1
        }
        return reading
    }

    // MARK: Helfer

    private func rangeText(_ range: ClosedRange<Double>) -> String {
        "\(VitalFormat.whole(range.lowerBound))–\(VitalFormat.whole(range.upperBound))"
    }

    private func segments(_ bands: [(String, Color)], ends: [Double], total: Double, ranges: [String]) -> [VitalSegment] {
        bands.indices.map { i in
            VitalSegment(id: i, label: bands[i].0, range: ranges[i], color: bands[i].1, upper: Stats.clamp(ends[i] / total, 0, 1))
        }
    }
}
