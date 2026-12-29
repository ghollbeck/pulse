import SwiftUI

/// Alle Vitalwerte mit den Namen aus Garmin Connect bzw. den deutschen Handbüchern.
enum VitalKind: String, CaseIterable, Identifiable {
    case trainingReadiness
    case bodyBattery
    case stress
    case hrvStatus
    case sleepScore
    case recoveryTime
    case trainingStatus
    case acuteLoad
    case intensityMinutes
    case vo2max
    case fitnessAge
    case restingHR
    case respiration
    case pulseOx

    var id: String { rawValue }

    func title(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .trainingReadiness: return de ? "Trainingsbereitschaft" : "Training Readiness"
        case .bodyBattery: return "Body Battery"
        case .stress: return "Stress"
        case .hrvStatus: return de ? "HFV-Status" : "HRV Status"
        case .sleepScore: return "Sleep Score"
        case .recoveryTime: return de ? "Erholungszeit" : "Recovery Time"
        case .trainingStatus: return de ? "Trainingszustand" : "Training Status"
        case .acuteLoad: return de ? "Akute Belastung" : "Acute Load"
        case .intensityMinutes: return de ? "Intensitätsminuten" : "Intensity Minutes"
        case .vo2max: return de ? "VO2max" : "VO2 Max"
        case .fitnessAge: return de ? "Fitnessalter" : "Fitness Age"
        case .restingHR: return de ? "Ruheherzfrequenz" : "Resting Heart Rate"
        case .respiration: return de ? "Atmung" : "Respiration"
        case .pulseOx: return "Pulse Ox"
        }
    }

    var symbol: String {
        switch self {
        case .trainingReadiness: return "gauge.with.dots.needle.67percent"
        case .bodyBattery: return "bolt.fill"
        case .stress: return "brain.head.profile"
        case .hrvStatus: return "waveform.path.ecg"
        case .sleepScore: return "moon.fill"
        case .recoveryTime: return "timer"
        case .trainingStatus: return "chart.line.uptrend.xyaxis"
        case .acuteLoad: return "scalemass.fill"
        case .intensityMinutes: return "stopwatch.fill"
        case .vo2max: return "figure.run"
        case .fitnessAge: return "person.fill"
        case .restingHR: return "heart.fill"
        case .respiration: return "lungs.fill"
        case .pulseOx: return "drop.fill"
        }
    }

    /// Farbe des Verlaufs.
    var color: Color {
        switch self {
        case .trainingReadiness, .hrvStatus, .vo2max: return Theme.teal
        case .bodyBattery, .acuteLoad, .trainingStatus: return Theme.strainBlue
        case .stress, .intensityMinutes, .recoveryTime: return Theme.orange
        case .sleepScore, .fitnessAge, .respiration: return Theme.sleepPurple
        case .restingHR: return Theme.red
        case .pulseOx: return Theme.green
        }
    }

    /// Tageswert für den Verlauf; nil = Lücke.
    func historyValue(_ day: VitalsDay, _ record: DayRecord?) -> Double? {
        let value: Double?
        switch self {
        case .trainingReadiness: value = day.readiness.map { Double($0.score) }
        case .bodyBattery: value = day.bodyBattery.flatMap { $0.calibrating ? nil : $0.high }
        case .stress: value = day.stress?.average
        case .hrvStatus: value = day.hrvStatus?.weekAverage
        case .sleepScore: value = day.sleepScore.map { Double($0.score) }
        case .recoveryTime: value = day.recoveryTime?.hours
        case .trainingStatus: value = day.load?.ratio
        case .acuteLoad: value = day.load?.acute
        case .intensityMinutes: value = day.intensity?.total
        case .vo2max: value = day.vo2max?.value
        case .fitnessAge: value = day.fitnessAge
        case .restingHR: value = record?.restingHR
        case .respiration: value = record?.respiratoryRate
        case .pulseOx: value = record?.spo2Avg
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    func historyCaption(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .bodyBattery: return de ? "Höchststand je Tag" : "Daily high"
        case .stress: return de ? "Tagesmittel" : "Daily average"
        case .hrvStatus: return de ? "7-Tage-Mittel in ms" : "7-day average in ms"
        case .recoveryTime: return de ? "Stunden am Tagesende" : "Hours at the end of the day"
        case .trainingStatus: return de ? "Belastungsverhältnis" : "Load ratio"
        case .acuteLoad: return de ? "7-Tage-Last in Punkten" : "7-day load in points"
        case .intensityMinutes: return de ? "Minuten je Tag, intensive doppelt" : "Minutes per day, vigorous doubled"
        case .vo2max: return "ml/kg/min"
        case .fitnessAge: return de ? "Jahre" : "Years"
        case .restingHR: return de ? "Schläge pro Minute" : "Beats per minute"
        case .respiration: return de ? "Atemzüge pro Minute im Schlaf" : "Breaths per minute during sleep"
        case .pulseOx: return de ? "Mittel im Schlaf in %" : "Average during sleep in %"
        case .trainingReadiness, .sleepScore: return de ? "0 bis 100" : "0 to 100"
        }
    }

    /// Kurze Erklärung: was der Wert sagt und wie Pulse ihn bestimmt.
    func explanation(_ lang: PulseLanguage) -> (what: String, how: String) {
        let de = lang == .de
        switch self {
        case .trainingReadiness:
            return de
                ? ("Ein Gesamtwert dafür, wie bereit du heute für hartes Training bist.",
                   "Gewichtetes Mittel aus Sleep Score (25 %), Erholungszeit (25 %), HFV-Status (15 %), Belastungsverhältnis (15 %), Schlaf und Stress der letzten 3 Tage (je 10 %). Fehlt ein Faktor, zählen die übrigen mehr. Eine schlechte Nacht oder frische Belastung deckelt den Wert.")
                : ("One overall score for how ready you are to train hard today.",
                   "Weighted average of Sleep Score (25%), Recovery Time (25%), HRV Status (15%), load ratio (15%), and sleep and stress over the last 3 days (10% each). If a factor is missing, the others count more. A bad night or fresh load caps the score.")
        case .bodyBattery:
            return de
                ? ("Deine Energiereserve im Tagesverlauf: Schlaf und Ruhe laden, Stress und Training entladen.",
                   "Aus dem Minutenpuls in 5-Minuten-Schritten. Schlaf lädt je nach Ruhe, Schlafphase und nächtlicher HRV; wache Zeit entlädt mit dem Stresswert, Aktivität mit der Intensitätszone. Der Stand läuft über Mitternacht weiter. Die ersten zwei Tage nach einer Lücke kalibrieren.")
                : ("Your energy reserve through the day: sleep and rest charge it, stress and training drain it.",
                   "Built from minute heart rate in 5-minute steps. Sleep charges depending on calm, sleep stage and overnight HRV; waking time drains with the stress level, activity with the intensity zone. The level carries over midnight. The first two days after a gap are calibration.")
        case .stress:
            return de
                ? ("Wie angespannt dein Körper in Ruhe ist, von 0 bis 100.",
                   "Google Health liefert tagsüber keine HRV. Pulse nutzt daher den Puls über deinem Ruhepuls, solange du nicht trainierst, und verschiebt ihn leicht mit der HRV der letzten Nacht. Zeiten mit vielen Schritten zählen als Aktivität. Kaffee, Hitze oder Bewegung ohne Schritte können trotzdem wie Stress aussehen.")
                : ("How tense your body is at rest, from 0 to 100.",
                   "Google Health has no daytime HRV. Pulse therefore uses heart rate above your resting rate while you are not training, shifted slightly by last night\u{2019}s HRV. Times with many steps count as activity. Coffee, heat or movement without steps can still look like stress.")
        case .hrvStatus:
            return de
                ? ("Ob deine nächtliche Herzfrequenzvariabilität in deinem normalen Bereich liegt.",
                   "Mittel der letzten 7 Nächte gegen deinen Normalbereich aus bis zu 60 Nächten. Nach 21 Nächten gibt es einen Status. „Schlecht“ heißt: dein Normalbereich selbst liegt weit unter dem Üblichen für dein Alter.")
                : ("Whether your overnight heart rate variability is within your normal range.",
                   "Average of the last 7 nights against your normal range from up to 60 nights. A status appears after 21 nights. Poor means your normal range itself is far below what is usual for your age.")
        case .sleepScore:
            return de
                ? ("Wie gut die letzte Nacht war, von 0 bis 100.",
                   "Schlafdauer gegen deinen Bedarf (50 %), Anteil Tief- und REM-Schlaf (25 %), Effizienz (15 %) und Ruhe des Pulses in der Nacht (10 %). Nicht gemessene Teile zählen nicht mit.")
                : ("How good last night was, from 0 to 100.",
                   "Sleep time against your need (50%), share of deep and REM sleep (25%), efficiency (15%) and how calm your heart rate was overnight (10%). Parts that were not measured are left out.")
        case .recoveryTime:
            return de
                ? ("Wie lange es dauert, bis du für die nächste harte Einheit erholt bist. Höchstens 4 Tage.",
                   "Jede aufgezeichnete Einheit addiert Stunden nach ihrem Strain (etwa 17 h bei 8, 48 h bei 16), etwas mehr bei roter und etwas weniger bei grüner Recovery. Dann läuft der Countdown. Nicht aufgezeichnetes Training fehlt. Die Stufen sind eine Einteilung von Pulse.")
                : ("How long until you are recovered for the next hard session. 4 days at most.",
                   "Every recorded workout adds hours by its strain (about 17 h at 8, 48 h at 16), slightly more on red and less on green recovery. Then it counts down. Unrecorded training is missing. The levels are Pulse\u{2019}s own.")
        case .trainingStatus:
            return de
                ? ("Ob dein Training der letzten Wochen deine Fitness aufbaut, hält oder kostet.",
                   "Aus dem Belastungsverhältnis, der VO2max der letzten 2 Wochen gegen die 2 davor (ab 1 % Änderung) und dem HFV-Status. Braucht zwei Wochen Pulsdaten und VO2max-Werte.")
                : ("Whether your training of the last weeks is building, holding or costing fitness.",
                   "From the load ratio, VO2 max over the last 2 weeks against the 2 before (from a 1% change) and HRV Status. Needs two weeks of heart rate data and VO2 max values.")
        case .acuteLoad:
            return de
                ? ("Deine Trainingslast der letzten 7 Tage und ihr Verhältnis zur Last aus 4 Wochen.",
                   "Summe der Belastungspunkte aus Zeit in Pulszonen, dieselben wie beim Strain. Akut sind 7 Tage, chronisch bis zu 28 Tage auf eine Woche gerechnet. Nur Tage mit Minutenpuls zählen; das Verhältnis erscheint nach zwei Wochen.")
                : ("Your training load over the last 7 days and its ratio to the last 4 weeks.",
                   "Sum of load points from time in heart rate zones, the same as for strain. Acute is 7 days, chronic is up to 28 days scaled to a week. Only days with minute heart rate count; the ratio appears after two weeks.")
        case .intensityMinutes:
            return de
                ? ("Minuten mit mäßiger oder hoher Anstrengung seit Montag. Ziel nach WHO: 150 pro Woche.",
                   "Mäßig ist ein Puls bei 45–60 % deiner Herzfrequenzreserve, intensiv darüber. Intensive Minuten zählen doppelt. Auch einzelne Minuten zählen, ohne Mindestdauer.")
                : ("Minutes of moderate or vigorous effort since Monday. WHO goal: 150 per week.",
                   "Moderate is a heart rate at 45–60% of your heart rate reserve, vigorous is above. Vigorous minutes count double. Single minutes count too, with no minimum duration.")
        case .vo2max:
            return de
                ? ("Wie viel Sauerstoff du unter Höchstlast aufnimmst: das beste einzelne Maß für Ausdauerfitness.",
                   "Der letzte Wert von Google Health aus 30 Tagen. Fehlt er, schätzt Pulse ihn aus Maximal- und Ruhepuls und zeigt das an. Die Stufen folgen der Tabelle des Cooper Institute für dein Alter und Geschlecht, die auch Garmin abdruckt.")
                : ("How much oxygen you take up at full effort: the best single measure of endurance fitness.",
                   "The latest Google Health value from 30 days. If there is none, Pulse estimates it from maximum and resting heart rate and says so. The ratings follow the Cooper Institute table for your age and sex, which Garmin prints too.")
        case .fitnessAge:
            return de
                ? ("Das Alter, für das deine VO2max typisch wäre.",
                   "Median der VO2max aus 30 Tagen auf der FRIEND-Normkurve für dein Geschlecht. BMI und Aktivität fließen nicht ein. Das „Pulse Alter“ ist ein breiterer Wert mit HRV, Schlaf und Schritten.")
                : ("The age for which your VO2 max would be typical.",
                   "30-day median VO2 max on the FRIEND reference curve for your sex. BMI and activity are not included. Pulse Age is a broader value with HRV, sleep and steps.")
        case .restingHR:
            return de
                ? ("Dein Puls in völliger Ruhe. Steigt er über deinen Normalbereich, steckt oft Stress, Krankheit oder zu wenig Erholung dahinter.",
                   "Gemessen von Google Health. Der Normalbereich ist dein eigenes Mittel aus 30 Nächten ± 1,65 Standardabweichungen.")
                : ("Your heart rate at complete rest. Rising above your normal range often means stress, illness or too little recovery.",
                   "Measured by Google Health. The normal range is your own 30-night average ± 1.65 standard deviations.")
        case .respiration:
            return de
                ? ("Atemzüge pro Minute im Schlaf. Der Wert ist meist sehr stabil; ein Anstieg kann ein frühes Krankheitszeichen sein.",
                   "Gemessen von Google Health in der Nacht. Eine Kurve über den Tag gibt es nicht. Der Normalbereich ist dein Mittel aus 30 Nächten.")
                : ("Breaths per minute during sleep. It is usually very stable; a rise can be an early sign of illness.",
                   "Measured by Google Health overnight. There is no daytime curve. The normal range is your 30-night average.")
        case .pulseOx:
            return de
                ? ("Sauerstoffsättigung im Blut während des Schlafs.",
                   "Gemessen von Google Health am Handgelenk, also ungenauer als ein Fingerclip. Der Normalbereich ist dein eigenes Mittel, nie unter 90 %. Kein medizinischer Wert.")
                : ("Oxygen saturation in your blood during sleep.",
                   "Measured by Google Health at the wrist, so less precise than a finger clip. The normal range is your own average, never below 90%. Not a medical reading.")
        }
    }

    /// Gemessene Werte stammen nicht von Pulse, nur ihre Einordnung.
    func disclaimer(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .restingHR, .respiration, .pulseOx, .vo2max:
            return de
                ? "Die Einordnung stammt von Pulse, nicht von Garmin. Sie kann von Garmin Connect abweichen."
                : "The assessment is Pulse\u{2019}s own, not Garmin\u{2019}s. It can differ from Garmin Connect."
        default:
            return de
                ? "Das ist eine eigene Schätzung von Pulse, nicht Garmins Algorithmus. Die Zahlen können von Garmin Connect abweichen."
                : "This is Pulse\u{2019}s own estimate, not Garmin\u{2019}s algorithm. The numbers can differ from Garmin Connect."
        }
    }
}

// MARK: - Farben der Stufen

extension StressBand {
    /// Grün ist gut: Ruhe und niedriger Stress bleiben beide im grünen Bereich.
    var color: Color { [Theme.green, Theme.lime, Theme.orange, Theme.red][rawValue] }
}

extension BodyBatteryBand {
    var color: Color { [Theme.red, Theme.orange, Theme.teal, Theme.strainBlue][rawValue] }
}

extension HRVStatus {
    var color: Color { [Theme.red, Theme.red, Theme.orange, Theme.green][rawValue] }
}

extension ReadinessBand {
    var color: Color { [Theme.red, Theme.orange, Theme.green, Theme.strainBlue, Theme.sleepPurple][rawValue] }
}

extension LoadRatioBand {
    var color: Color { [Theme.strainBlue, Theme.green, Theme.orange, Theme.red][rawValue] }
}

extension SleepScoreBand {
    var color: Color { [Theme.red, Theme.orange, Theme.green, Theme.strainBlue][rawValue] }
}

extension RecoveryTimeBand {
    var color: Color { [Theme.green, Theme.teal, Theme.orange, Theme.red][rawValue] }
}

extension VO2MaxRating {
    var color: Color { [Theme.red, Theme.orange, Theme.green, Theme.strainBlue, Theme.sleepPurple][rawValue] }
}

extension TrainingStatus {
    var color: Color {
        switch self {
        case .peaking: return Theme.sleepPurple
        case .productive: return Theme.green
        case .maintaining: return Theme.yellow
        case .recovery: return Theme.strainBlue
        case .unproductive, .strained: return Theme.orange
        case .overreaching: return Theme.red
        case .detraining: return Theme.textSecondary
        }
    }

    func meaning(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .peaking: return de ? "Weniger Last, Fitness steigt. Hält nur kurz an." : "Less load, fitness rising. Lasts only a short time."
        case .productive: return de ? "Deine Last baut Fitness auf." : "Your load is building fitness."
        case .maintaining: return de ? "Deine Last hält die Fitness." : "Your load is holding your fitness."
        case .recovery: return de ? "Leichtere Last, dein Körper erholt sich." : "Lighter load, your body is recovering."
        case .unproductive: return de ? "Genug Last, aber die Fitness sinkt. Schlaf und Stress prüfen." : "Enough load, but fitness is falling. Check sleep and stress."
        case .strained: return de ? "Deine HRV ist gedrückt: Erholung kommt zu kurz." : "Your HRV is suppressed: recovery is falling short."
        case .overreaching: return de ? "Viel mehr Last als gewohnt. Leichtere Tage einplanen." : "Far more load than usual. Plan easier days."
        case .detraining: return de ? "Deutlich weniger Training als gewohnt." : "Much less training than usual."
        }
    }
}
