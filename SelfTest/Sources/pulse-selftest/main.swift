import Foundation
import PulseCore

// Self-Test-Runner: verifiziert die Core-Logik ohne Xcode/iOS-SDK.

var failures: [String] = []

func check(_ condition: Bool, _ message: String) {
    if condition {
        print("  ✓ \(message)")
    } else {
        print("  ✗ FEHLER: \(message)")
        failures.append(message)
    }
}

func section(_ name: String) {
    print("\n— \(name)")
}

func jsonDict(_ raw: String) -> [String: Any] {
    guard let data = raw.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          let dict = object as? [String: Any] else {
        failures.append("Fixture nicht parsebar")
        return [:]
    }
    return dict
}

// MARK: PKCE (RFC-7636-Testvektor)

section("PKCE")
let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
check(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "SHA256-Challenge entspricht RFC-7636-Vektor")
let freshPKCE = PKCE()
check(freshPKCE.verifier.count >= 43, "Zufälliger Verifier hat ausreichende Länge")
check(freshPKCE.verifier != PKCE().verifier, "Verifier sind zufällig")

// MARK: OAuth-Konfiguration

section("OAuth-Konfiguration")
let config = GoogleOAuthConfig(clientID: "407408718192-abc123.apps.googleusercontent.com")
check(config.reversedClientScheme == "com.googleusercontent.apps.407408718192-abc123", "Reversed-Client-Schema korrekt")
check(config.redirectURI == "com.googleusercontent.apps.407408718192-abc123:/oauth2redirect", "Redirect-URI korrekt")
check(!GoogleOAuthConfig(clientID: "kaputt").isValid, "Ungültige Client-ID wird erkannt")

let auth = GoogleAuth(usesKeychain: false)
if let url = auth.authorizationURL(config: config, pkce: pkce, state: "test-state") {
    let absolute = url.absoluteString
    check(absolute.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth"), "Auth-URL zeigt auf Google")
    check(absolute.contains("code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"), "Auth-URL enthält PKCE-Challenge")
    check(absolute.contains("googlehealth.sleep.readonly"), "Auth-URL enthält Health-Scopes")
    check(!absolute.contains("prompt="), "Kein prompt=consent (Google-Health-Empfehlung)")
} else {
    check(false, "Auth-URL konnte nicht gebaut werden")
}
let callback = URL(string: "com.googleusercontent.apps.x:/oauth2redirect?state=test-state&code=4/abc")!
check(GoogleAuth.extractCode(from: callback, expectedState: "test-state") == "4/abc", "Code-Extraktion aus Callback")
check(GoogleAuth.extractCode(from: callback, expectedState: "falsch") == nil, "State-Mismatch wird abgelehnt")
check(GoogleAuth.formEncode(["a": "b c", "x": "y+z"]) == "a=b%20c&x=y%2Bz", "Form-Encoding percent-encodiert korrekt")

// MARK: JSON-Extraktion (Google-Health-Formate)

section("JSON-Extraktion")
check(JSONExtract.snakeCase("heartRateVariability") == "heart_rate_variability", "camelCase → snake_case")

let hrPoint = jsonDict(#"""
{
  "dataSource": { "device": { "displayName": "Fitbit Air" }, "platform": "FITBIT", "recordingMethod": "DERIVED" },
  "heartRate": { "sampleTime": { "physicalTime": "2026-05-12T15:59:07Z" }, "beatsPerMinute": 72 }
}
"""#)
let hrPayload = (hrPoint["heartRate"] as? [String: Any]) ?? [:]
check(JSONExtract.firstDouble(in: hrPayload, keys: ["beatsPerMinute", "bpm"]) == 72, "Herzfrequenz-Wert extrahiert")
check(JSONExtract.firstDate(in: hrPayload, keys: ["physicalTime"]) != nil, "Sample-Zeit extrahiert (verschachtelt)")

let civil = JSONExtract.civilDateString(from: ["year": 2026, "month": 7, "day": 5])
check(civil == "2026-07-05", "CivilDate-Objekt → yyyy-MM-dd")

let sleepPoint = jsonDict(#"""
{
  "name": "users/me/dataTypes/sleep/dataPoints/abc",
  "sleep": {
    "type": "STAGES",
    "interval": { "startTime": "2026-07-16T22:45:00Z", "endTime": "2026-07-17T06:30:00Z" },
    "stages": [
      { "type": "LIGHT", "startTime": "2026-07-16T22:45:00Z", "endTime": "2026-07-17T00:10:00Z" },
      { "type": "DEEP", "startTime": "2026-07-17T00:10:00Z", "endTime": "2026-07-17T01:20:00Z" },
      { "type": "REM", "startTime": "2026-07-17T01:20:00Z", "endTime": "2026-07-17T02:00:00Z" },
      { "type": "AWAKE", "startTime": "2026-07-17T02:00:00Z", "endTime": "2026-07-17T02:08:00Z" },
      { "type": "LIGHT", "startTime": "2026-07-17T02:08:00Z", "endTime": "2026-07-17T06:30:00Z" }
    ],
    "summary": { "minutesAsleep": 457, "minutesAwake": 8, "stagesSummary": [ { "type": "DEEP", "minutes": 70 } ] }
  }
}
"""#)
if let session = HealthAPIClient.parseSleep(sleepPoint) {
    check(session.stages.count == 5, "5 Schlafphasen dekodiert")
    check(session.minutesAsleep == 457, "minutesAsleep aus Summary übernommen")
    check(session.stages[1].stage == .deep, "DEEP → .deep gemappt")
    check(abs(session.minutesInBed - 465) < 0.01, "Zeit im Bett = 465 min")
} else {
    check(false, "Schlaf-Fixture konnte nicht dekodiert werden")
}
check(HealthAPIClient.parseSleep(["sleep": ["interval": [:]]]) == nil, "Unvollständige Schlafdaten → nil statt Absturz")

// Exercise: Google nennt das Zeitintervall "interval" (Filter interval.civil_start_time).
let exercisePoint = jsonDict(#"""
{
  "name": "users/me/dataTypes/exercise/dataPoints/xyz",
  "exercise": {
    "exerciseType": "RUNNING",
    "activityName": "Laufen",
    "interval": { "startTime": "2026-07-17T17:30:00Z", "endTime": "2026-07-17T18:15:00Z" },
    "averageHeartRate": 148,
    "calories": 430
  }
}
"""#)
if let workout = HealthAPIClient.parseExercise(exercisePoint) {
    check(workout.name == "Laufen", "Workout-Name aus activityName")
    check(abs(workout.durationMinutes - 45) < 0.01, "Workout-Dauer aus interval = 45 min")
    check(workout.averageHR == 148, "Ø-Puls des Workouts dekodiert")
} else {
    check(false, "Exercise-Fixture mit interval konnte nicht dekodiert werden")
}
// Ältere/alternative Struktur "sessionTimeInterval" bleibt als Fallback lesbar.
let exerciseAlt = jsonDict(#"""
{ "exercise": { "activityName": "Rad", "sessionTimeInterval": { "startTime": "2026-07-17T08:00:00Z", "endTime": "2026-07-17T08:30:00Z" } } }
"""#)
check(HealthAPIClient.parseExercise(exerciseAlt)?.name == "Rad", "Fallback sessionTimeInterval bleibt lesbar")
check(HealthAPIClient.parseExercise(["exercise": ["interval": [:]]]) == nil, "Unvollständiges Workout → nil statt Absturz")

// MARK: DayKey

section("DayKey")
check(DayKey.addDays("2026-07-18", -1) == "2026-07-17", "addDays über Tagesgrenze")
check(DayKey.keys(from: "2026-02-27", to: "2026-03-02").count == 4, "Schaltjahr-Bereich (2026 kein Schaltjahr): 27.2.–2.3. = 4 Tage")
check(DayKey.distance(from: "2026-07-01", to: "2026-07-18") == 17, "Distanz zwischen Keys")
if let lateEvening = DayKey.date(from: "2026-07-17")?.addingTimeInterval(23 * 3600) {
    check(DayKey.nightKey(for: lateEvening) == "2026-07-18", "23-Uhr-Sample zählt zur Nacht des Folgetags")
}
if let earlyMorning = DayKey.date(from: "2026-07-18")?.addingTimeInterval(5 * 3600) {
    check(DayKey.nightKey(for: earlyMorning) == "2026-07-18", "5-Uhr-Sample zählt zum selben Tag")
}

// MARK: Statistik

section("Statistik")
check(Stats.percentile([1, 2, 3, 4, 5], 0.5) == 3, "Median")
check(Stats.percentile([10], 0.05) == 10, "Perzentil mit einem Wert")
check(abs(Stats.logistic(0) - 0.5) < 1e-9, "Logistic(0) = 0.5")
if let baseline = Stats.baseline([60, 62, 64, 66, 68]) {
    check(abs(baseline.mean - 64) < 1e-9, "Baseline-Mittelwert")
    check(baseline.isReliable, "5 Werte gelten als belastbar")
    check(abs(baseline.z(64)) < 1e-9, "z-Score am Mittelwert = 0")
} else {
    check(false, "Baseline nil trotz 5 Werten")
}
check(Stats.baseline([1, 2]) == nil, "Baseline braucht mindestens 3 Werte")

// MARK: Erscheinungsbild

section("Erscheinungsbild")
check(PulseAppearance(stored: nil) == .dark, "Ohne gespeicherten Wert bleibt die App dunkel")
check(PulseAppearance(stored: "sepia") == .dark, "Unbekannter Wert fällt auf Dunkel zurück")
check(PulseAppearance.allCases.allSatisfy { PulseAppearance(stored: $0.rawValue) == $0 }, "Jede Auswahl übersteht Speichern und Laden")
// Das Widget liest genau diese Rohwerte aus der App Group.
check(PulseAppearance.allCases.map(\.rawValue) == ["system", "light", "dark"], "Rohwerte passen zum Widget")
check(PulseAppearance.light.label(.de) == "Hell" && PulseAppearance.light.label(.en) == "Light", "Erscheinungsbild zweisprachig")

// MARK: Sprachen

section("Sprachen (DE/EN)")
check(JournalFactor.alcohol.label(.de) == "Alkohol" && JournalFactor.alcohol.label(.en) == "Alcohol", "JournalFactor zweisprachig")
check(BiologicalSex.male.label(.en) == "Male", "BiologicalSex englisch")
check(UserProfile(json: ["name": "users/1/profile", "age": 41]).age == 41, "Alter aus dem Google-Profil")
check(UserProfile(json: ["age": 0]).age == nil && UserProfile(json: [:]).age == nil, "Fehlendes Alter bleibt leer")
check(HealthMetricKind.restingHR.label(.en) == "Resting HR" && HealthMetricKind.restingHR.unit(.en) == "bpm", "HealthMetricKind englisch inkl. Einheit")
check(StrainEngine.zoneLabels(.en).count == StrainEngine.zoneLabels.count, "Zonen-Labels: EN-Liste vollständig")
// Eigene lokale Inputs — fitInputs/healthRecord sind hier noch nicht initialisiert
// (main.swift-Top-Level läuft sequenziell; Vorwärts-Zugriff wäre ein Segfault).
let langInputs = AgeInputs(
    chronoAge: 30, sex: .male,
    vo2maxValues: [52, 51, 53, 52, 54],
    rmssdValues: Array(repeating: 57, count: 10),
    restingHRValues: Array(repeating: 51, count: 10),
    sleepPerformances: [88, 90, 87, 91],
    stepsValues: [12000, 11500, 12500],
    validDayCount: 30
)
let deAge = AgeEngine.compute(dateKey: "2026-07-18", inputs: langInputs, language: .de)
let enAge = AgeEngine.compute(dateKey: "2026-07-18", inputs: langInputs, language: .en)
check(enAge.components.contains { $0.label == "Resting HR" || $0.label == "Sleep" || $0.label == "Activity" }, "AgeEngine-Komponenten auf Englisch")
check(enAge.pulseAge == deAge.pulseAge, "Sprache ändert nur Texte, nie Werte")
func langHealthRecord(_ key: String, rhr: Double, resp: Double) -> DayRecord {
    var r = DayRecord(date: key)
    r.restingHR = rhr; r.respiratoryRate = resp; r.hrvRmssd = 60; r.spo2Avg = 97; r.bodyTemp = 34
    return r
}
var langAlertRecords = (0..<8).map { langHealthRecord(DayKey.addDays("2026-06-01", $0), rhr: 55, resp: 14) }
langAlertRecords.append(langHealthRecord(DayKey.addDays("2026-06-01", 8), rhr: 70, resp: 18))
if let enAlert = HealthMonitor.alert(records: langAlertRecords, language: .en) {
    check(enAlert.message.contains("outside your baseline"), "Health-Alert englisch formuliert")
} else {
    check(false, "EN-Health-Alert fehlt")
}

// MARK: Trend-Aggregation

section("Trend-Aggregation")
let maPairs: [(key: String, value: Double)] = (0..<10).map { (DayKey.addDays("2026-06-01", $0), Double($0)) }
let ma3 = TrendMath.movingAverage(maPairs, window: 3)
check(ma3.count == 10, "Gleitender Mittelwert behält die Punktzahl")
check(abs(ma3[0].value - 0) < 1e-9, "Erster Punkt: Mittel aus sich selbst")
check(abs(ma3[2].value - 1) < 1e-9, "Fenster 3 über 0,1,2 → 1")
check(abs(ma3[9].value - 8) < 1e-9, "Fenster 3 über 7,8,9 → 8")
// Lücken: fehlende Tage werden übersprungen, nicht als 0 gezählt.
let gapPairs: [(key: String, value: Double)] = [("2026-06-01", 10), ("2026-06-03", 30)]
let maGap = TrendMath.movingAverage(gapPairs, window: 3)
check(abs(maGap[1].value - 20) < 1e-9, "Lücke im Fenster → Mittel nur über vorhandene Werte")

// 2026-07-19 war ein Sonntag, 2026-07-20 ein Montag.
let weekPairs: [(key: String, value: Double)] = [
    ("2026-07-17", 60), ("2026-07-18", 70), ("2026-07-19", 80), // Woche ab Mo 13.07.
    ("2026-07-20", 40), ("2026-07-21", 60),                     // Woche ab Mo 20.07.
]
let weekly = TrendMath.weeklyMean(weekPairs)
check(weekly.count == 2, "Zwei Kalenderwochen → zwei Punkte")
check(weekly[0].key == "2026-07-13" && abs(weekly[0].value - 70) < 1e-9, "Woche 1: Montag-Key + Mittel 70")
check(weekly[1].key == "2026-07-20" && abs(weekly[1].value - 50) < 1e-9, "Woche 2: Montag-Key + Mittel 50")

// MARK: Strain-Engine

section("Strain-Engine")
check(StrainEngine.strain(fromRaw: 0) == 0, "Kein Load → Strain 0")
let s60 = StrainEngine.strain(fromRaw: 60)
let s300 = StrainEngine.strain(fromRaw: 300)
let s900 = StrainEngine.strain(fromRaw: 900)
let s5000 = StrainEngine.strain(fromRaw: 5000)
check(s60 > 2 && s60 < 4, "Lockerer Tag ≈ 2–4 (ist \(String(format: "%.1f", s60)))")
check(s300 > 9 && s300 < 12, "Solides Training ≈ 9–12 (ist \(String(format: "%.1f", s300)))")
check(s900 > 16 && s900 < 19, "Harter Tag ≈ 16–19 (ist \(String(format: "%.1f", s900)))")
check(s5000 < 21, "Skala bleibt unter 21 (ist \(String(format: "%.2f", s5000)))")
check(s60 < s300 && s300 < s900 && s900 < s5000, "Strain wächst monoton mit Load")
// Strain-Ziel aus Recovery (Whoop-Bereiche: Training 14–18, locker 10–14).
let t90 = StrainEngine.targetStrain(forRecovery: 90)
let t67 = StrainEngine.targetStrain(forRecovery: 67)
let t34 = StrainEngine.targetStrain(forRecovery: 34)
check(t90 >= 17 && t90 <= 18.5, "Recovery 90 → Trainings-Ziel (\(String(format: "%.1f", t90)))")
check(t67 >= 13 && t67 <= 14, "Recovery 67 → moderates Ziel (\(String(format: "%.1f", t67)))")
check(t34 >= 6 && t34 <= 8, "Recovery 34 → Erholungs-Ziel (\(String(format: "%.1f", t34)))")
check(StrainEngine.targetStrain(forRecovery: 5) >= 3, "Ziel-Untergrenze 3")
check(StrainEngine.targetStrain(forRecovery: 99) <= 18.5, "Ziel-Obergrenze 18,5 (nie All-out)")
check(t90 > t67 && t67 > t34, "Ziel wächst monoton mit Recovery")

check(StrainEngine.zoneIndex(for: 0.1) == nil, "Unter Zone 0 → kein Load")
check(StrainEngine.zoneIndex(for: 0.5) == 2, "50 % HRR → Zone 3 (Index 2)")
check(StrainEngine.zoneIndex(for: 0.99) == 5, "99 % HRR → Maximal-Zone")

// Ruhezeit: Samples nahe Ruhepuls erzeugen keine aktive Zonenzeit, aber restMin.
let strainBase = DayKey.date(from: "2026-07-17")!
let restSamples = (0..<10).map { HRSample(t: strainBase.addingTimeInterval(Double($0) * 60), bpm: 60) }
let restAcc = StrainEngine.accumulate(samples: restSamples, restingHR: 58, maxHR: 190)
check(restAcc.zones.reduce(0, +) == 0, "Ruhepuls-nahe Samples → keine aktive Zonenzeit")
check(restAcc.restMin >= 9, "Ruhezeit wird erfasst (\(Int(restAcc.restMin)) min)")
let restResult = StrainEngine.dayStrain(
    record: { var r = DayRecord(date: "2026-07-17"); r.hrSamples = restSamples; return r }(),
    restingHR: 58,
    config: StrainConfig(age: 30)
)
check(restResult.strain < 1, "Reiner Ruhetag → Strain nahe 0")
check(restResult.trackedMinutes >= 9, "Aufgezeichnete Zeit (Ruhe+aktiv) sichtbar")

// MARK: Demo-Daten + Engines Ende-zu-Ende

section("Demo-Daten & Engines")
let demoDays = DemoData.generate(daysBack: 120, seed: 42)
check(demoDays.count == 120, "120 Demo-Tage erzeugt")
let sortedKeys = demoDays.keys.sorted()

let strainConfig = StrainConfig(age: 30)
var strainByDay: [String: Double] = [:]
for (key, record) in demoDays {
    let result = StrainEngine.dayStrain(record: record, restingHR: record.restingHR, config: strainConfig)
    strainByDay[key] = result.strain
    if result.strain < 0 || result.strain > 21 {
        check(false, "Strain außerhalb 0–21 an \(key): \(result.strain)")
    }
}
check(strainByDay.values.allSatisfy { $0 >= 0 && $0 <= 21 }, "Alle Tages-Strains in 0–21")
let maxStrain = strainByDay.values.max() ?? 0
let avgStrain = strainByDay.values.reduce(0, +) / Double(strainByDay.count)
check(maxStrain > 10, "Harte Tage erreichen Strain > 10 (max \(String(format: "%.1f", maxStrain)))")
check(avgStrain > 3 && avgStrain < 16, "Durchschnitts-Strain plausibel (\(String(format: "%.1f", avgStrain)))")

let sleepConfig = SleepEngineConfig()
let sleepAnalyses = SleepEngine.analyze(days: demoDays, config: sleepConfig, strainByDay: strainByDay)
check(sleepAnalyses.count == 120, "Schlafanalyse für alle Tage")
for (key, analysis) in sleepAnalyses {
    if analysis.needMinutes < 300 || analysis.needMinutes > 620 {
        check(false, "Schlafbedarf außerhalb Plausibilität an \(key): \(analysis.needMinutes)")
    }
    if analysis.debtAfterMinutes < 0 || analysis.debtAfterMinutes > sleepConfig.maxDebtMinutes {
        check(false, "Schlafschuld außerhalb Grenzen an \(key)")
    }
    if let consistency = analysis.consistency, consistency < 0 || consistency > 100 {
        check(false, "Konsistenz außerhalb 0–100 an \(key)")
    }
    if analysis.performance < 0 || analysis.performance > 100 {
        check(false, "Schlafperformance außerhalb 0–100 an \(key)")
    }
}
check(true, "Bedarf/Schuld/Konsistenz/Performance in gültigen Bereichen")
let withStages = sleepAnalyses.values.filter { !$0.stageMinutes.isEmpty }
check(withStages.count == 120, "Alle Nächte haben Phasen-Minuten")

var recoveryScores: [Int] = []
for key in sortedKeys.suffix(60) {
    guard let record = demoDays[key] else { continue }
    let history = sortedKeys.filter { $0 < key }.compactMap { demoDays[$0] }
    let result = RecoveryEngine.compute(
        dateKey: key,
        today: record,
        history: history,
        sleepPerformance: sleepAnalyses[key]?.performance
    )
    if let result {
        recoveryScores.append(result.score)
        if result.score < 1 || result.score > 99 {
            check(false, "Recovery außerhalb 1–99 an \(key): \(result.score)")
        }
        let expectedZone: RecoveryZone = result.score >= 67 ? .green : (result.score >= 34 ? .yellow : .red)
        if result.zone != expectedZone {
            check(false, "Zonen-Mapping falsch an \(key)")
        }
        let weightSum = result.components.reduce(0) { $0 + $1.weight }
        if abs(weightSum - 1) > 0.001 {
            check(false, "Komponenten-Gewichte summieren nicht auf 1 an \(key)")
        }
    } else {
        check(false, "Recovery nil trotz Daten an \(key)")
    }
}
check(recoveryScores.count == 60, "Recovery für die letzten 60 Tage berechnet")
let recoveryRange = (recoveryScores.min() ?? 0)...(recoveryScores.max() ?? 0)
check(recoveryRange.upperBound - recoveryRange.lowerBound >= 20, "Recovery streut realistisch (\(recoveryRange))")

if let lastKey = sortedKeys.last, let lastRecord = demoDays[lastKey] {
    let history = sortedKeys.dropLast().compactMap { demoDays[$0] }
    let statuses = HealthMonitor.evaluate(today: lastRecord, history: Array(history))
    check(statuses.count == HealthMetricKind.allCases.count, "Health-Monitor liefert alle Metriken")
    check(statuses.allSatisfy { $0.state != .noData }, "Demo-Daten: keine Metrik ohne Daten")
    let rhrStatus = statuses.first { $0.kind == .restingHR }
    check(rhrStatus?.lowerBound != nil && rhrStatus?.upperBound != nil, "Ruhepuls hat Baseline-Band")
}

// MARK: Workout-Strain

section("Workout-Strain")
var workoutStrainChecked = false
for key in sortedKeys.suffix(28) {
    guard let record = demoDays[key], let workout = record.workouts.first else { continue }
    if let strain = StrainEngine.workoutStrain(workout: workout, daySamples: record.hrSamples, restingHR: record.restingHR, config: strainConfig) {
        check(strain > 0 && strain <= 21, "Workout-Strain (\(workout.name), \(key)) in 0–21: \(String(format: "%.1f", strain))")
        workoutStrainChecked = true
        break
    }
}
check(workoutStrainChecked, "Mindestens ein Workout-Strain berechnet")

// MARK: Alters-Engine (Pulse Alter)

section("Alters-Normen")
// Inversion trifft die Stützstellen wieder.
check(abs(AgeNorms.fitnessAge(vo2max: 48.0, sex: .male) - 25) < 1.0, "VO₂max 48 (m) → Fitness-Alter ≈ 25")
check(abs(AgeNorms.fitnessAge(vo2max: 40.3, sex: .male) - 45) < 1.0, "VO₂max 40,3 (m) → Fitness-Alter ≈ 45")
check(abs(AgeNorms.fitnessAge(vo2max: 30.9, sex: .female) - 45) < 1.0, "VO₂max 30,9 (w) → Fitness-Alter ≈ 45")
// Monotonie: fitter ⇒ jünger.
check(AgeNorms.fitnessAge(vo2max: 55, sex: .male) < AgeNorms.fitnessAge(vo2max: 35, sex: .male), "Höherer VO₂max ⇒ jüngeres Fitness-Alter")
let fitVeryHigh = AgeNorms.fitnessAge(vo2max: 65, sex: .male)
check(fitVeryHigh >= 20 && fitVeryHigh <= 25, "Sehr hoher VO₂max wird auf ≥20 geklemmt (\(String(format: "%.0f", fitVeryHigh)))")
check(abs(AgeNorms.hrvAge(rmssd: 46) - 35) < 1.5, "RMSSD 46 → HRV-Alter ≈ 35")
check(AgeNorms.hrvAge(rmssd: 60) < AgeNorms.hrvAge(rmssd: 25), "Höhere HRV ⇒ jüngeres HRV-Alter")
// Geschlecht verschiebt die Kurve.
check(AgeNorms.vo2max(age: 40, sex: .male) > AgeNorms.vo2max(age: 40, sex: .female), "VO₂max-Norm: Männer > Frauen bei gleichem Alter")

section("Alters-Engine")
let fitInputs = AgeInputs(
    chronoAge: 30, sex: .male,
    vo2maxValues: [52, 51, 53, 52, 54],
    rmssdValues: Array(repeating: 57, count: 10),
    restingHRValues: Array(repeating: 51, count: 10),
    sleepPerformances: [88, 90, 87, 91],
    stepsValues: [12000, 11500, 12500],
    validDayCount: 30
)
let fitResult = AgeEngine.compute(dateKey: "2026-07-18", inputs: fitInputs)
if let pulseAge = fitResult.pulseAge, let delta = fitResult.deltaYears {
    check(pulseAge >= 15 && pulseAge <= 95, "Fitter 30-Jähriger: Pulse-Alter in Grenzen (\(String(format: "%.0f", pulseAge)))")
    check(delta < 0, "Fitter Mensch ist biologisch jünger (Δ \(String(format: "%.0f", delta)))")
    check(!fitResult.vo2maxEstimated, "Gemessener VO₂max wird bevorzugt (nicht geschätzt)")
} else {
    check(false, "Pulse-Alter trotz voller Daten nil")
}

let unfitInputs = AgeInputs(
    chronoAge: 30, sex: .male,
    vo2maxValues: Array(repeating: 30, count: 5),
    rmssdValues: Array(repeating: 25, count: 10),
    restingHRValues: Array(repeating: 72, count: 10),
    sleepPerformances: [60, 63, 58],
    stepsValues: [3000, 2800, 3200],
    validDayCount: 30
)
let unfitResult = AgeEngine.compute(dateKey: "2026-07-18", inputs: unfitInputs)
check((unfitResult.deltaYears ?? 0) > 0, "Unfitter Mensch ist biologisch älter (Δ \(String(format: "%.0f", unfitResult.deltaYears ?? 0)))")
check((fitResult.pulseAge ?? 0) < (unfitResult.pulseAge ?? 0), "Fit < Unfit im Pulse-Alter")

// Kalibrierungs-Gate: zu wenig Tage ⇒ kein Wert.
let earlyInputs = AgeInputs(
    chronoAge: 30, sex: .male,
    vo2maxValues: [50, 51, 52],
    rmssdValues: Array(repeating: 55, count: 8),
    restingHRValues: Array(repeating: 52, count: 8),
    validDayCount: 10
)
let earlyResult = AgeEngine.compute(dateKey: "2026-07-18", inputs: earlyInputs)
check(earlyResult.pulseAge == nil, "Unter 14 gültigen Tagen: noch kein Pulse-Alter")
check(earlyResult.calibrating, "Frühe Phase ist als kalibrierend markiert")
check(earlyResult.calibrationHave == 10, "Kalibrierungsfortschritt zählt gültige Tage")

// Doppelzählungs-Schutz: ohne gemessenen VO₂max wird geschätzt UND der
// Ruhepuls fließt dann NICHT zusätzlich als Korrektur ein.
let estimatedInputs = AgeInputs(
    chronoAge: 40, sex: .male,
    vo2maxValues: [],
    rmssdValues: Array(repeating: 40, count: 10),
    restingHRValues: Array(repeating: 58, count: 12),
    observedMaxHR: 185,
    sleepPerformances: [80, 82],
    stepsValues: [9000, 8500],
    validDayCount: 30
)
let estimatedResult = AgeEngine.compute(dateKey: "2026-07-18", inputs: estimatedInputs)
check(estimatedResult.vo2maxEstimated, "Ohne Messwert: VO₂max wird über HF-Ratio geschätzt")
check(estimatedResult.vo2max != nil, "Geschätzter VO₂max ist vorhanden")
check(!estimatedResult.components.contains { $0.key == "rhr" }, "Bei geschätztem VO₂max keine separate Ruhepuls-Korrektur (kein Doppelzählen)")
check(estimatedResult.components.contains { $0.key == "fitness" }, "Fitness-Komponente auch im Schätz-Pfad vorhanden")

// Ende-zu-Ende auf Demo-Daten (gemessener VO₂max ~50).
let ageWindow = sortedKeys.suffix(30).compactMap { demoDays[$0] }
let ageSleepPerf = sortedKeys.suffix(30).compactMap { key -> Double? in
    guard let a = sleepAnalyses[key], a.hasData else { return nil }
    return a.performance
}
let demoAgeInputs = AgeInputs(
    chronoAge: 30, sex: .male,
    vo2maxValues: ageWindow.compactMap { $0.vo2max },
    rmssdValues: ageWindow.compactMap { $0.hrvRmssd },
    restingHRValues: ageWindow.compactMap { $0.restingHR },
    sleepPerformances: ageSleepPerf,
    stepsValues: ageWindow.compactMap { $0.steps.map(Double.init) },
    validDayCount: ageWindow.filter { $0.hrvRmssd != nil || $0.restingHR != nil }.count
)
let demoAgeResult = AgeEngine.compute(dateKey: sortedKeys.last!, inputs: demoAgeInputs)
check(demoAgeResult.vo2max != nil, "Demo: VO₂max vorhanden")
if let demoPulseAge = demoAgeResult.pulseAge {
    check(demoPulseAge >= 15 && demoPulseAge <= 45, "Demo: Pulse-Alter plausibel (\(String(format: "%.0f", demoPulseAge)))")
} else {
    check(false, "Demo: Pulse-Alter trotz 30 Tagen nil")
}

// MARK: Journal & Korrelation

section("Journal & Korrelation")
var journalEntries: [String: JournalEntry] = [:]
var journalRecovery: [String: Int] = [:]
for i in 0..<12 {
    let day = DayKey.addDays("2026-06-01", i)
    let alcohol = i % 2 == 0
    let factors: Set<JournalFactor> = alcohol ? [.alcohol] : []
    journalEntries[day] = JournalEntry(date: day, factors: factors)
    journalRecovery[DayKey.addDays("2026-06-01", i + 1)] = alcohol ? 45 : 75
}
let insights = JournalEngine.insights(entries: journalEntries, recoveryByDay: journalRecovery)
if let alc = insights.first(where: { $0.factor == .alcohol }) {
    check(alc.delta < -15, "Alkohol senkt Folge-Recovery deutlich (Δ \(Int(alc.delta)))")
    check(alc.daysWith >= 5 && alc.daysWithout >= 5, "Beide Gruppen über Whoop-Mindestfallzahl (5/5)")
    check(alc.confidence == .solid, "Klarer, konsistenter Effekt → belastbar")
} else {
    check(false, "Alkohol-Insight fehlt trotz Daten")
}
check(!insights.contains { $0.factor == .sick }, "Faktor ohne Einträge liefert kein Insight")
check(JournalFactor.allCases.contains(.sex), "Sex ist als Journal-Faktor vorhanden")

// Verrauschter Mini-Effekt → nur Tendenz, nicht belastbar.
var noisyEntries: [String: JournalEntry] = [:]
var noisyRecovery: [String: Int] = [:]
// Gruppen-Mittel fast gleich (~68), aber hohe Streuung → kein echter Effekt.
let noisyScores = [55, 58, 80, 77, 60, 63, 75, 74, 65, 70, 72, 68]
for i in 0..<12 {
    let day = DayKey.addDays("2026-05-01", i)
    noisyEntries[day] = JournalEntry(date: day, factors: i % 2 == 0 ? [.lateMeal] : [])
    noisyRecovery[DayKey.addDays("2026-05-01", i + 1)] = noisyScores[i]
}
if let noisy = JournalEngine.insights(entries: noisyEntries, recoveryByDay: noisyRecovery).first(where: { $0.factor == .lateMeal }) {
    check(noisy.confidence == .emerging, "Kleiner Effekt in starkem Rauschen → nur Tendenz (Δ \(String(format: "%.1f", noisy.delta)), SE \(String(format: "%.1f", noisy.standardError)))")
} else {
    check(false, "Rausch-Insight fehlt trotz 6/6 Tagen")
}

check(!JournalEngine.assessmentReady(recoveryByDay: journalRecovery), "Unter 28 Recovery-Tagen: Monats-Auswertung noch nicht bereit")
var manyRecoveries: [String: Int] = [:]
for i in 0..<30 { manyRecoveries[DayKey.addDays("2026-05-01", i)] = 70 }
check(JournalEngine.assessmentReady(recoveryByDay: manyRecoveries), "Ab 28 Recovery-Tagen: Monats-Auswertung bereit")

let tmpJournal = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-journal-\(UUID().uuidString)")
let jStore = JournalStore(directory: tmpJournal)
jStore.toggle(.alcohol, on: "2026-07-18")
check(jStore.isSet(.alcohol, on: "2026-07-18"), "Toggle setzt Faktor")
check(jStore.save(), "Journal speichern erfolgreich")
let jReload = JournalStore(directory: tmpJournal)
check(jReload.isSet(.alcohol, on: "2026-07-18"), "Journal übersteht Roundtrip")
try? FileManager.default.removeItem(at: tmpJournal)

do {
    let old = try? JSONDecoder().decode(JournalEntry.self, from: Data(#"{"date":"2026-01-01","factors":["exercised"]}"#.utf8))
    check(old?.nicotine == nil && old?.applies(.exercised) == true, "Altes Journal lesbar")
    let store = JournalStore(directory: tmpJournal)
    store.toggle(NicotineLevel.lots, on: "2026-01-02")
    store.toggle(EatingQuality.bad, on: "2026-01-02")
    store.toggle(JournalFactor.basketball, on: "2026-01-02")
    store.save()
    let entry = JournalStore(directory: tmpJournal).entry(for: "2026-01-02")
    check(entry.tokens == ["basketball", "eating=bad", "nicotine=lots"], "Stufen überstehen Roundtrip")
    check(entry.applies(.heavyNicotine) == true && entry.applies(.exercised) == true && entry.applies(.goodEating) == false, "Stufen zählen als Faktoren")
    check(JournalEntry(date: "x").applies(.badEating) == nil && JournalEntry(date: "x").isEmpty, "Essen ohne Angabe sagt nichts aus")
    store.toggle(NicotineLevel.lots, on: "2026-01-02")
    check(store.entry(for: "2026-01-02").nicotine == nil, "Zweites Tippen nimmt die Stufe zurück")
    try? FileManager.default.removeItem(at: tmpJournal)
}

// MARK: Unterbrochene Nacht & Nickerchen

section("Unterbrochene Nacht & Nickerchen")
do {
    let midnight = DayKey.date(from: "2026-03-10")!
    func session(_ id: String, _ from: Double, _ to: Double, main: Bool = false, stage: SleepStage = .deep) -> SleepSession {
        let start = midnight.addingTimeInterval(from * 3600), end = midnight.addingTimeInterval(to * 3600)
        return SleepSession(id: id, start: start, end: end, minutesAsleep: (to - from) * 54, minutesAwake: (to - from) * 6,
                            stages: [StageSpan(stage: stage, start: start, end: end)], isMainSleep: main)
    }
    var day = DayRecord(date: "2026-03-10")
    day.sleepSessions = [session("a", 1, 6), session("b", 7, 10), session("c", 14, 15, stage: .light)]
    check(day.nightSleep.map(\.id) == ["a", "b"] && day.naps.map(\.id) == ["c"], "1–6 und 7–10 Uhr sind eine Nacht, 14 Uhr ein Nickerchen")
    let night = SleepEngine.analyze(days: [day.date: day])[day.date]!
    check(night.sleptMinutes == 9 * 54 && night.napMinutes == 54, "Alles zählt zur Schlafdauer")
    check(night.bedTime == midnight.addingTimeInterval(3600) && night.wakeTime == midnight.addingTimeInterval(36000), "Nacht reicht von 1 bis 10 Uhr")
    check(abs((night.efficiency ?? 0) - 90) < 0.01, "Wachzeit zwischen den Teilen senkt die Effizienz nicht")
    check(night.stageMinutes[.deep] == 480, "Phasen aus beiden Teilen")
    day.sleepSessions = [session("a", 1, 4, main: false), session("b", 5.5, 10, main: true)]
    check(day.mainSleep?.start == midnight.addingTimeInterval(3600), "Auch der kürzere erste Teil gehört zur Nacht")
    day.sleepSessions = [session("a", 1, 9), session("copy", 1.2, 8.8), session("n", 13, 14)]
    check(day.totalSleepMinutes == 9 * 54 && day.naps.count == 1, "Doppelte Quelle zählt einmal")
    check(DayRecord(date: "x").mainSleep == nil && DayRecord(date: "x").naps.isEmpty, "Ohne Schlaf keine Nacht")
}

// MARK: Schlafschuld (kein Zinseszins, Kappung pro Nacht)

section("Schlafschuld")
func debtNight(_ key: String, minutes: Double) -> DayRecord {
    var r = DayRecord(date: key)
    guard let dayStart = DayKey.date(from: key) else { return r }
    let wake = dayStart.addingTimeInterval(7 * 3600)
    let bed = wake.addingTimeInterval(-minutes * 60)
    r.sleepSessions = [SleepSession(id: "debt-\(key)", start: bed, end: wake, minutesAsleep: minutes, minutesAwake: 0)]
    return r
}
// Basis 456, kein Strain: 1. Nacht Katastrophe (60 min), dann exakt Basis, dann Basis+60.
let debtDays: [String: DayRecord] = [
    "2026-06-01": debtNight("2026-06-01", minutes: 60),
    "2026-06-02": debtNight("2026-06-02", minutes: 456),
    "2026-06-03": debtNight("2026-06-03", minutes: 516),
]
let debtAnalyses = SleepEngine.analyze(days: debtDays, config: SleepEngineConfig())
check(abs((debtAnalyses["2026-06-01"]?.debtAfterMinutes ?? -1) - 180) < 0.01, "Katastrophen-Nacht: Zuwachs pro Nacht auf 180 min gekappt (nicht sofort Maximum)")
check(abs((debtAnalyses["2026-06-02"]?.debtAfterMinutes ?? -1) - 180) < 0.01, "Exakt Basis geschlafen → Schuld bleibt konstant (kein Zinseszins)")
check(abs((debtAnalyses["2026-06-03"]?.debtAfterMinutes ?? -1) - 120) < 0.01, "60 min Überschlafen → Schuld sinkt um 60")
check((debtAnalyses["2026-06-02"]?.needMinutes ?? 0) > 456, "Angezeigter Bedarf enthält weiterhin die Schuld-Rückzahlung")

// MARK: Recovery-Kalibrierung ohne HRV

section("Recovery-Kalibrierung")
func rhrOnly(_ key: String, rhr: Double) -> DayRecord {
    var r = DayRecord(date: key)
    r.restingHR = rhr
    return r
}
let rhrHistory = (0..<10).map { rhrOnly(DayKey.addDays("2026-06-01", $0), rhr: 54 + Double($0 % 3)) }
let noHrvResult = RecoveryEngine.compute(
    dateKey: "2026-06-11",
    today: rhrOnly("2026-06-11", rhr: 55),
    history: rhrHistory,
    sleepPerformance: 85
)
check(noHrvResult != nil, "Recovery ohne HRV berechenbar")
check(noHrvResult?.calibrating == false, "Fehlendes HRV blockiert die Kalibrierung nicht (10 RHR-Nächte reichen)")
let shortHistory = Array(rhrHistory.prefix(3))
let earlyNoHrv = RecoveryEngine.compute(
    dateKey: "2026-06-05",
    today: rhrOnly("2026-06-05", rhr: 55),
    history: shortHistory,
    sleepPerformance: 85
)
check(earlyNoHrv?.calibrating == true, "Unter 5 RHR-Nächten kalibriert weiterhin")

// MARK: Ungültige Messwerte

section("Ungültige Messwerte")
func nightRecord(_ key: String, hrv: Double?, rhr: Double = 55) -> DayRecord {
    var r = rhrOnly(key, rhr: rhr)
    r.hrvRmssd = hrv
    return r
}
func nightHistory(badNight: Double?) -> [DayRecord] {
    (0..<10).map { nightRecord(DayKey.addDays("2026-06-01", $0), hrv: $0 == 4 ? badNight : 45 + Double($0 % 4)) }
}
func nightScore(today: Double?, history: [DayRecord], sleep: Double? = 85) -> RecoveryResult? {
    RecoveryEngine.compute(
        dateKey: "2026-06-11", today: nightRecord("2026-06-11", hrv: today), history: history, sleepPerformance: sleep
    )
}
let cleanHistory = nightHistory(badNight: 46)
var historyWithoutNight = cleanHistory
historyWithoutNight.remove(at: 4)
let scoreWithoutNight = nightScore(today: 47, history: historyWithoutNight)?.score
check(scoreWithoutNight != nil, "Vergleichswert ohne die Nacht berechenbar")
for bad in [0, -5, Double.nan, .infinity] {
    let past = nightScore(today: 47, history: nightHistory(badNight: bad))
    check(past?.score == scoreWithoutNight, "HRV \(bad) in der Historie zählt wie eine fehlende Nacht")
    let current = nightScore(today: bad, history: cleanHistory)
    check(current != nil && current?.hrvValue == nil, "HRV \(bad) heute: Score ohne HRV")
}
let nanSleep = nightScore(today: 47, history: cleanHistory, sleep: .nan)
check(nanSleep.map { (1...99).contains($0.score) } ?? true, "Schlafperformance NaN stürzt nicht ab")

check(JSONExtract.double(from: "NaN") == nil && JSONExtract.double(from: "inf") == nil, "JSONExtract verwirft NaN und inf")
check(JSONExtract.double(from: "42.5") == 42.5 && JSONExtract.double(from: 0) == 0, "JSONExtract behält 42.5 und 0")

let windowStartTime = DayKey.date(from: "2026-07-17")!.addingTimeInterval(2 * 3600)
let mixedWindows = [40.0, 0, 50].enumerated().map {
    SamplePoint(time: windowStartTime.addingTimeInterval(Double($0.offset) * 300), value: $0.element)
}
check(SyncEngine.hrvByNight(mixedWindows)["2026-07-17"]?.map(\.rmssd) == [40, 50], "hrvByNight überspringt ein Messfenster mit 0")

let badDir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-invalid-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
let badJSON = #"{"2026-07-16":{"date":"2026-07-16","hrvRmssd":0,"restingHR":55,"sleepSessions":[],"workouts":[],"hrSamples":[]},"2026-07-17":{"date":"2026-07-17","hrvRmssd":30,"hrvSamples":[{"t":"2026-07-17T01:00:00Z","rmssd":40},{"t":"2026-07-17T01:05:00Z","rmssd":0},{"t":"2026-07-17T01:10:00Z","rmssd":50}],"restingHR":56,"bodyTemp":-0.4,"sleepSessions":[],"workouts":[],"hrSamples":[]}}"#
try? Data(badJSON.utf8).write(to: badDir.appendingPathComponent("days.json"))
let badStore = MetricsStore(directory: badDir)
let zeroDay = badStore.days["2026-07-16"]
check(zeroDay != nil && zeroDay?.hrvRmssd == nil && zeroDay?.restingHR == 55, "Gespeicherte HRV 0 wird beim Laden verworfen, Ruhepuls bleibt")
let mixedDay = badStore.days["2026-07-17"]
check(mixedDay?.hrvRmssd == 45 && mixedDay?.hrvSamples?.count == 2, "Mittelwert wird ohne ungültige Messfenster neu gebildet")
check(mixedDay?.bodyTemp == -0.4, "Negative Temperaturabweichung bleibt erhalten")
badStore.replaceAll(["2026-07-18": nightRecord("2026-07-18", hrv: .nan, rhr: 57)])
check(badStore.days["2026-07-18"]?.hrvRmssd == nil && badStore.days["2026-07-18"]?.restingHR == 57, "replaceAll bereinigt neue Daten")
check(badStore.save(), "Bereinigte Daten sind speicherbar")
try? FileManager.default.removeItem(at: badDir)

// MARK: Zubettgeh-Empfehlung

section("Zubettgeh-Empfehlung")
var wakeComps = DateComponents()
wakeComps.year = 2026; wakeComps.month = 6; wakeComps.day = 10; wakeComps.hour = 6; wakeComps.minute = 45
let wake645 = Calendar.current.date(from: wakeComps)!
let bedRec = SleepEngine.bedtimeRecommendation(
    currentDebtMinutes: 0, strainToday: 3, recentWakeTimes: [wake645, wake645, wake645]
)
check(abs(bedRec.projectedNeedMinutes - 456) < 5, "Ohne Schuld/Strain ≈ Basisbedarf (\(Int(bedRec.projectedNeedMinutes)))")
if let bed = bedRec.recommendedBedtimeMinutes {
    check(abs(bed - 1389) < 3, "Zubettgehzeit = Aufwachzeit − Bedarf (\(Int(bed)/60):\(String(format: "%02d", Int(bed)%60)))")
} else {
    check(false, "Keine Bedtime trotz Aufwachzeiten")
}
let bedRecHard = SleepEngine.bedtimeRecommendation(currentDebtMinutes: 120, strainToday: 16, recentWakeTimes: [wake645])
check(bedRecHard.projectedNeedMinutes > bedRec.projectedNeedMinutes, "Schuld + harter Tag erhöhen den Bedarf")

// MARK: Health-Warnung

section("Health-Warnung")
func healthRecord(_ key: String, rhr: Double, resp: Double) -> DayRecord {
    var r = DayRecord(date: key)
    r.restingHR = rhr; r.respiratoryRate = resp; r.hrvRmssd = 60; r.spo2Avg = 97; r.bodyTemp = 34
    return r
}
var stableRecords = (0..<8).map { healthRecord(DayKey.addDays("2026-06-01", $0), rhr: 55, resp: 14) }
check(HealthMonitor.alert(records: stableRecords) == nil, "Stabile Werte → keine Warnung")
stableRecords.append(healthRecord(DayKey.addDays("2026-06-01", 8), rhr: 70, resp: 18))
if let multi = HealthMonitor.alert(records: stableRecords) {
    check(multi.kinds.count >= 2, "Mehrere auffällige Werte → Warnung mit ≥2 Metriken")
} else {
    check(false, "Warnung fehlt trotz zwei auffälliger Werte")
}
var streakRecords = (0..<7).map { healthRecord(DayKey.addDays("2026-07-01", $0), rhr: 55, resp: 14) }
streakRecords.append(healthRecord(DayKey.addDays("2026-07-01", 7), rhr: 68, resp: 14))
streakRecords.append(healthRecord(DayKey.addDays("2026-07-01", 8), rhr: 69, resp: 14))
if let streak = HealthMonitor.alert(records: streakRecords) {
    check(streak.kinds == [.restingHR], "Einzelne Metrik über 2 Tage → Streak-Warnung")
} else {
    check(false, "Streak-Warnung fehlt")
}

// MARK: Sync-Helfer

section("Sync-Helfer")
let base = DayKey.date(from: "2026-07-17")!
let rawSamples = (0..<120).map { i in
    SamplePoint(time: base.addingTimeInterval(Double(i) * 5), value: 60 + Double(i % 10))
}
let downsampled = SyncEngine.downsampleToMinutes(rawSamples)
check(downsampled.count == 10, "600 s in 5-s-Auflösung → 10 Minuten-Buckets")
check(downsampled.allSatisfy { $0.bpm >= 60 && $0.bpm <= 70 }, "Downsampling mittelt korrekt")

let nightSamples = [
    SamplePoint(time: DayKey.date(from: "2026-07-16")!.addingTimeInterval(23.5 * 3600), value: 55),
    SamplePoint(time: DayKey.date(from: "2026-07-17")!.addingTimeInterval(3 * 3600), value: 65),
]
let grouped = SyncEngine.groupByNight(nightSamples)
check(grouped["2026-07-17"]?.count == 2, "Nacht-Gruppierung fasst Abend + Morgen zusammen")

// HRV: echte Feldnamen der Google-Health-Referenz, volle 5-min-Auflösung.
let hrvPoint = jsonDict(#"""
{ "heartRateVariability": { "sampleTime": { "physicalTime": "2026-07-17T01:05:00Z", "utcOffset": "7200s" },
  "rootMeanSquareOfSuccessiveDifferencesMilliseconds": 44.2, "standardDeviationMilliseconds": 51.0 } }
"""#)
check(JSONExtract.firstDouble(in: hrvPoint, keys: SyncEngine.hrvSampleKeys) == 44.2, "HRV-Sample: RMSSD-Feld dekodiert")
let hrvDailyPoint = jsonDict(#"""
{ "dailyHeartRateVariability": { "date": { "year": 2026, "month": 7, "day": 17 },
  "averageHeartRateVariabilityMilliseconds": 47.5, "entropy": 2.1 } }
"""#)
check(JSONExtract.firstDouble(in: hrvDailyPoint, keys: SyncEngine.hrvDailyKeys) == 47.5, "HRV-Tageswert dekodiert")
let hrvNightStart = DayKey.date(from: "2026-07-16")!.addingTimeInterval(23 * 3600)
let hrvRaw = (0..<96).map { SamplePoint(time: hrvNightStart.addingTimeInterval(Double($0) * 300), value: 40 + Double($0 % 7)) }
let hrvNights = SyncEngine.hrvByNight(hrvRaw.reversed())
check(hrvNights["2026-07-17"]?.count == 96, "Alle 96 HRV-Fenster der Nacht bleiben erhalten")
check(hrvNights["2026-07-17"]?.first?.t == hrvNightStart, "HRV-Fenster chronologisch sortiert")

// Rate-Limit-Backoff (Google: 300 Requests/min/Nutzer).
check(HealthAPIClient.retryDelay(attempt: 0, retryAfterHeader: "7") == 7, "Retry-After-Header wird respektiert")
check(HealthAPIClient.retryDelay(attempt: 0, retryAfterHeader: nil) == 2, "Ohne Header: exponentiell ab 2 s")
check(HealthAPIClient.retryDelay(attempt: 2, retryAfterHeader: nil) == 8, "Exponentieller Anstieg (Versuch 3 → 8 s)")
check(HealthAPIClient.retryDelay(attempt: 9, retryAfterHeader: nil) == 60, "Backoff bei 60 s gekappt")
check(HealthAPIClient.retryDelay(attempt: 0, retryAfterHeader: "120") == 60, "Retry-After bei 60 s gekappt")

// Inkrementeller HF-Sync: geprüfte Vergangenheitstage werden übersprungen.
let oldKey = DayKey.addDays(DayKey.today(), -3)
var oldFull = DayRecord(date: oldKey)
oldFull.hrSamples = [HRSample(t: DayKey.date(from: oldKey)!, bpm: 60)]
oldFull.hrVersion = DayRecord.currentHRVersion
oldFull.hrSyncedAt = Date() // nach Tagesende geprüft
check(SyncEngine.isIntradayComplete(oldFull, dayKey: oldKey), "Alter Tag mit Daten, nach Tagesende geprüft → übersprungen")
var oldEmpty = DayRecord(date: oldKey)
oldEmpty.hrVersion = DayRecord.currentHRVersion
oldEmpty.hrSyncedAt = Date() // leer, aber geprüft
check(SyncEngine.isIntradayComplete(oldEmpty, dayKey: oldKey), "Alter LEERER Tag, einmal geprüft → wird NICHT erneut geladen")
let yesterdayKey = DayKey.addDays(DayKey.today(), -1)
var yest = DayRecord(date: yesterdayKey)
yest.hrSamples = [HRSample(t: DayKey.date(from: yesterdayKey)!, bpm: 60)]
yest.hrSyncedAt = Date()
check(!SyncEngine.isIntradayComplete(yest, dayKey: yesterdayKey), "Gestern wird immer neu geladen (verspätete Uhr-Daten)")
var todayDay = DayRecord(date: DayKey.today())
todayDay.hrSamples = [HRSample(t: Date(), bpm: 60)]
todayDay.hrSyncedAt = Date()
check(!SyncEngine.isIntradayComplete(todayDay, dayKey: DayKey.today()), "Heute gilt nie als vollständig")
var oldUnstamped = DayRecord(date: oldKey)
oldUnstamped.hrSamples = [HRSample(t: DayKey.date(from: oldKey)!, bpm: 60)]
check(!SyncEngine.isIntradayComplete(oldUnstamped, dayKey: oldKey), "Ohne hrSyncedAt-Stempel wird geladen")
check(!SyncEngine.isIntradayComplete(nil, dayKey: oldKey), "Fehlender Tag wird geladen")

// Spike-Filter: isolierte Artefakt-Spitze wird geglättet, Rampe bleibt.
let spikeSamples = [60.0, 62, 175, 61, 63].enumerated().map {
    HRSample(t: base.addingTimeInterval(Double($0.offset) * 60), bpm: $0.element)
}
let deSpiked = SyncEngine.removeSpikes(spikeSamples)
check(deSpiked[2].bpm < 100, "Isolierte HF-Spitze (175) wird geglättet → \(Int(deSpiked[2].bpm))")
let rampSamples = [60.0, 105, 150, 175].enumerated().map {
    HRSample(t: base.addingTimeInterval(Double($0.offset) * 60), bpm: $0.element)
}
check(SyncEngine.removeSpikes(rampSamples).map(\.bpm) == rampSamples.map(\.bpm), "Monotoner Anstieg bleibt unangetastet")

// MARK: Verlaufsreihen

section("Verlaufsreihen (12/24 h, Nacht-HRV)")
let seriesDay = "2026-07-17"
let seriesStart = DayKey.date(from: seriesDay)!
let seriesNow = seriesStart.addingTimeInterval(9 * 3600)
var seriesDays: [String: DayRecord] = [:]
for key in ["2026-07-16", seriesDay] {
    var record = DayRecord(date: key)
    let start = DayKey.date(from: key)!
    record.hrSamples = (0..<1440).map { HRSample(t: start.addingTimeInterval(Double($0) * 60), bpm: 60) }
        .filter { $0.t <= seriesNow }
    seriesDays[key] = record
}
let window12 = IntradaySeries.window(dayKey: seriesDay, hours: 12, now: seriesNow)!
let window24 = IntradaySeries.window(dayKey: seriesDay, hours: 24, now: seriesNow)!
check(window12.end == seriesNow && window12.duration == 12 * 3600, "12-h-Fenster endet heute bei jetzt")
check(IntradaySeries.heartRate(days: seriesDays, in: window12).count == 721, "12 h über Mitternacht: jede Minute vorhanden")
check(IntradaySeries.heartRate(days: seriesDays, in: window24).count == 1441, "24 h über Mitternacht: jede Minute vorhanden")
let pastWindow = IntradaySeries.window(dayKey: "2026-07-16", hours: 24, now: seriesNow)!
check(pastWindow.end == seriesStart, "Vergangener Tag: Fenster endet um Mitternacht")
check(IntradaySeries.window(dayKey: "2026-07-18", hours: 24, now: seriesNow) == nil, "Zukünftiger Tag → kein Fenster")

let gapPoints = IntradaySeries.points(
    [0.0, 300, 600, 2400, 2700].map { (t: seriesStart.addingTimeInterval($0), value: 50) }, maxGap: 660)
check(gapPoints.map(\.segment) == [0, 0, 0, 1, 1], "Lücke trennt die Linie in Abschnitte")
check(IntradaySeries.nearest(gapPoints, to: seriesStart.addingTimeInterval(1500), within: 300) == nil, "In der Lücke wird kein Wert abgelesen")
check(IntradaySeries.nearest(gapPoints, to: seriesStart.addingTimeInterval(650), within: 300)?.t == seriesStart.addingTimeInterval(600), "Nächster Messwert wird abgelesen")

var hrvRecord = DayRecord(date: seriesDay)
hrvRecord.hrvSamples = hrvNights[seriesDay]
check(IntradaySeries.nightHRV(hrvRecord).count == 96, "Ohne Schlaf-Session: alle HRV-Werte der Nacht")
hrvRecord.sleepSessions = [SleepSession(id: "s", start: hrvNightStart, end: hrvNightStart.addingTimeInterval(4 * 3600), minutesAsleep: 230, minutesAwake: 10)]
check(IntradaySeries.nightHRV(hrvRecord).count == 49, "HRV auf den Hauptschlaf begrenzt")
if let demoRecord = demoDays[sortedKeys.last!], let nightly = demoRecord.hrvRmssd {
    let night = IntradaySeries.nightHRV(demoRecord)
    check(night.count > 40, "Demo: HRV-Verlauf über die ganze Nacht (\(night.count) Werte)")
    check(abs(Stats.mean(night.map(\.rmssd)) - nightly) < 1, "Demo: HRV-Verlauf passt zum Nachtwert")
}

// Alte Dateien ohne hrvSamples müssen lesbar bleiben, sonst wäre der Verlauf weg.
let legacyJSON = Data(#"{"date":"2026-07-17","hrvRmssd":50,"sleepSessions":[],"workouts":[],"hrSamples":[]}"#.utf8)
let legacyRecord = try? JSONDecoder().decode(DayRecord.self, from: legacyJSON)
check(legacyRecord?.hrvRmssd == 50 && legacyRecord?.hrvSamples == nil, "Alte Tagesdaten ohne hrvSamples bleiben lesbar")

// MARK: GPS-Karte (nur erfundene Koordinaten)

section("GPS: TrackStore")
let trackDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("pulse-tracktest-\(UUID().uuidString)")
let trackStore = TrackStore(directory: trackDir)
let trackKey = "2026-03-10"
let trackDay0 = DayKey.date(from: trackKey)!
let trackFile = trackDir.appendingPathComponent("Tracks/\(trackKey).track")

/// Punkt `north`/`east` Meter neben einem erfundenen Ursprung im Meer.
func gps(_ seconds: Double, _ north: Double, _ east: Double, speed: Double? = nil, accuracy: Double = 6) -> TrackPoint {
    TrackPoint(
        t: trackDay0.addingTimeInterval(seconds),
        lat: 10 + north / 111_194.9266,
        lon: -30 + east / (111_194.9266 * cos(10 * Double.pi / 180)),
        accuracy: accuracy,
        speed: speed
    )
}
/// Gerade Strecke nach Norden mit festem Tempo, etwa alle 10 m (höchstens 1 Hz).
func leg(from start: Double, seconds: Double, north: Double, speed: Double, measured: Bool = true) -> [TrackPoint] {
    let step = max(1, (10 / speed).rounded())
    return stride(from: 0, through: seconds, by: step).map {
        gps(start + $0, north + $0 * speed, 0, speed: measured ? speed : nil)
    }
}

check(trackStore.dayKeys.isEmpty && trackStore.points(for: trackKey).isEmpty, "Neuer Speicher ist leer")
trackStore.savePulse([HRSample(t: trackDay0, bpm: 60)], for: trackKey)
check(trackStore.pulse(for: trackKey).isEmpty, "Puls ohne Spur wird nicht gespeichert")
let precise = TrackPoint(t: trackDay0.addingTimeInterval(3600.5), lat: -0.000012, lon: 13.1, accuracy: 7, speed: 1.05)
let speedless = TrackPoint(t: trackDay0.addingTimeInterval(3610), lat: 10.123456, lon: -179.999999, accuracy: 65)
check(trackStore.append([speedless, precise, precise]), "Anhängen meldet Erfolg")
check(trackStore.points(for: trackKey) == [precise, speedless], "Roundtrip exakt, sortiert, ohne Duplikate")
check(trackStore.append([TrackPoint(t: trackDay0, lat: .nan, lon: 0, accuracy: 5)]) && trackStore.points(for: trackKey).count == 2, "Ungültige Punkte werden ignoriert")

for torn in ["1773100000.5,10.12", "177310", "1773100000,10,-30,5,1."] {
    let handle = try! FileHandle(forWritingTo: trackFile)
    try! handle.seekToEnd()
    try! handle.write(contentsOf: Data(torn.utf8))
    try! handle.close()
    check(TrackStore(directory: trackDir).points(for: trackKey).count == 2, "Abgerissene Zeile „\(torn)“ wird übersprungen")
    check(trackStore.append([speedless]) && trackStore.points(for: trackKey) == [precise, speedless], "Nächste Zeile bleibt danach heil")
}
let tornText = (try? String(contentsOf: trackFile, encoding: .utf8)) ?? ""
check(tornText.split(separator: "\n").allSatisfy { $0.filter { $0 == "," }.count == 4 }, "Datei enthält nur vollständige Zeilen")
try! Data((tornText + "Müll,1,2\n\n1.2.3,1,1,1,1\n99999999999999999999,1,1,1,\n").utf8).write(to: trackFile)
check(trackStore.points(for: trackKey) == [precise, speedless], "Kaputte Zeilen mitten in der Datei stören nicht")
try! Data("nur Müll ohne Zeilenende".utf8).write(to: trackFile)
check(trackStore.append([precise]) && trackStore.points(for: trackKey) == [precise], "Datei ganz ohne gültige Zeile wird repariert")

let nextKey = DayKey.addDays(trackKey, 1)
let trackMidnight = DayKey.date(from: nextKey)!
let aroundMidnight = [-20.0, -0.1, 0, 15].map {
    TrackPoint(t: trackMidnight.addingTimeInterval($0), lat: 1, lon: 2, accuracy: 5)
}
trackStore.append(aroundMidnight)
check(trackStore.points(for: nextKey) == Array(aroundMidnight[2...]) && trackStore.points(for: trackKey).count == 3, "Mitternacht trennt die Tage")
check(trackStore.dayKeys == [trackKey, nextKey] && TrackStore(directory: trackDir).dayKeys == [trackKey, nextKey], "dayKeys sortiert, auch nach Neustart")

trackStore.savePulse([HRSample(t: trackDay0.addingTimeInterval(60), bpm: 71.25), HRSample(t: trackDay0, bpm: 60)], for: trackKey)
trackStore.savePulse([HRSample(t: trackDay0.addingTimeInterval(60), bpm: 80)], for: trackKey)
trackStore.savePulse([], for: trackKey)
check(trackStore.pulse(for: trackKey) == [HRSample(t: trackDay0, bpm: 60), HRSample(t: trackDay0.addingTimeInterval(60), bpm: 80)], "Puls-Kopie: zusammengeführt, leer ändert nichts")
trackStore.deleteDay(trackKey)
check(trackStore.dayKeys == [nextKey] && trackStore.points(for: trackKey).isEmpty && trackStore.pulse(for: trackKey).isEmpty, "Tag löschen entfernt Spur und Puls")
check(trackStore.points(for: "../\(nextKey)").isEmpty, "Ungültiger Tagesschlüssel liest nichts")
trackStore.wipe()
check(trackStore.dayKeys.isEmpty && trackStore.append([precise]) && trackStore.dayKeys == [trackKey], "Nach wipe leer und weiter benutzbar")
DispatchQueue.concurrentPerform(iterations: 200) { index in
    trackStore.append([TrackPoint(t: trackDay0.addingTimeInterval(Double(index)), lat: 1, lon: 1, accuracy: 5)])
    _ = trackStore.points(for: trackKey)
}
check(trackStore.points(for: trackKey).count == 201, "Paralleles Anhängen und Lesen verliert nichts")
try? FileManager.default.removeItem(at: trackDir)

section("GPS: TrackAnalyzer")
func analyzed(_ points: [TrackPoint], _ pulse: [HRSample] = []) -> TrackDay {
    TrackAnalyzer.analyze(dayKey: trackKey, points: points, heartRate: pulse)
}
func beat(_ seconds: Double, _ bpm: Double) -> HRSample {
    HRSample(t: trackDay0.addingTimeInterval(seconds), bpm: bpm)
}
check(abs(TrackAnalyzer.distance(0, 0, 0, 1) - 111_195) < 1, "Haversine: 1° am Äquator ≈ 111,2 km")
check(analyzed([]).isEmpty && analyzed([gps(0, 0, 0)]).isEmpty, "Leere und einzelne Punkte ergeben keinen Weg")

// Spaziergang 20 min mit 1,4 m/s.
let stroll = leg(from: 0, seconds: 1200, north: 0, speed: 1.4)
let strollDay = analyzed(stroll)
check(strollDay.runs.count == 1 && strollDay.stays.isEmpty && strollDay.runs.first?.kind == .onFoot, "Spaziergang: ein Weg, kein Aufenthalt")
check(abs(strollDay.distance - 1680) < 25 && abs(strollDay.movingTime - 1200) < 20, "Gehstrecke und Zeit stimmen (\(Int(strollDay.distance)) m)")
let unmeasured = analyzed(leg(from: 0, seconds: 1200, north: 0, speed: 1.4, measured: false))
check(unmeasured.runs.first?.samples.allSatisfy { abs($0.speed - 1.4) < 0.1 } == true, "Ohne GPS-Tempo: Strecke durch Zeit")
check(analyzed(stroll.reversed() + stroll) == strollDay, "Reihenfolge und Duplikate ändern nichts")

// Pulszuordnung: Minutenwert gilt für die Minutenmitte.
let hrDay = analyzed(stroll, [beat(0, 100), beat(60, 120), beat(120, 120), beat(180, 120), beat(480, 90)])
func bpm(at seconds: Double) -> Double? {
    hrDay.runs.first?.samples.min { abs($0.t.timeIntervalSince(trackDay0) - seconds) < abs($1.t.timeIntervalSince(trackDay0) - seconds) }?.bpm
}
check(abs((bpm(at: 63) ?? 0) - 111) < 0.01, "Puls wird zwischen Minutenmitten interpoliert")
check(bpm(at: 0) == 100 && bpm(at: 301) == 120, "Am Rand und bis 2 min in die Lücke gilt der nächste Wert")
check(bpm(at: 357) == nil && bpm(at: 700) == nil, "In der Pulslücke bleibt der Puls leer")
check(strollDay.runs.first?.samples.allSatisfy { $0.bpm == nil } == true, "Ohne Uhr kein Puls")

// Ankommen, 30 min Zittern vor Ort, weitergehen.
var visitPoints = leg(from: 0, seconds: 600, north: -840, speed: 1.4)
visitPoints += stride(from: 610.0, to: 2400, by: 20).map { gps($0, 18 * sin($0), 18 * cos($0 * 1.7), speed: 0.1, accuracy: 25) }
visitPoints += leg(from: 2400, seconds: 600, north: 0, speed: 1.4)
let visitDay = analyzed(visitPoints, (0..<50).map { beat(Double($0) * 60, $0 >= 10 && $0 < 40 ? 65 : 110) })
check(visitDay.stays.count == 1 && visitDay.runs.count == 2, "Aufenthalt zwischen zwei Wegen erkannt")
if let stay = visitDay.stays.first, visitDay.runs.count == 2 {
    check(abs(stay.minutes - 30) < 2 && TrackAnalyzer.distance(stay.lat, stay.lon, 10, -30) < 12, "Dauer und Ort des Aufenthalts (\(Int(stay.minutes)) min)")
    check(abs((stay.bpm ?? 0) - 65) < 3, "Mittlerer Puls des Aufenthalts")
    let end = visitDay.runs[0].samples.last!, start = visitDay.runs[1].samples.first!
    check(end.lat == stay.lat && end.t == stay.start && start.lon == stay.lon && start.t == stay.end, "Wege schließen am Aufenthalt an")
    check(abs(visitDay.distance - 1680) < 40, "Zittern zählt nicht zur Strecke (\(Int(visitDay.distance)) m)")
}

// Stiller Aufenthalt: kein Fix, solange das iPhone liegt, danach 90 m weiter.
let silent = leg(from: 0, seconds: 600, north: -840, speed: 1.4) + leg(from: 3600, seconds: 600, north: 90, speed: 1.4)
let silentDay = analyzed(silent, [beat(1800, 58), beat(1860, 62)])
check(silentDay.stays.count == 1 && silentDay.runs.count == 2, "Stille Phase mit nahem nächsten Fix ist ein Aufenthalt")
check(abs((silentDay.stays.first?.minutes ?? 0) - 49) < 2 && silentDay.stays.first?.bpm == 60, "Stiller Aufenthalt: Dauer und Puls")
let awayDay = analyzed(leg(from: 0, seconds: 600, north: -840, speed: 1.4) + leg(from: 3600, seconds: 600, north: 2000, speed: 1.4))
check(awayDay.stays.isEmpty && awayDay.runs.count == 2, "Lücke mit weitem Sprung trennt den Weg, kein Aufenthalt")
let distantJump = analyzed(leg(from: 0, seconds: 300, north: 0, speed: 1.4) + leg(from: 400, seconds: 300, north: 900, speed: 1.4))
check(distantJump.runs.count == 2, "Über 300 m ohne Fix trennen den Weg")

let restDay = analyzed(leg(from: 0, seconds: 300, north: 0, speed: 1.4) + leg(from: 600, seconds: 300, north: 440, speed: 1.4))
check(restDay.runs.count == 1 && restDay.stays.isEmpty && restDay.movingTime < 660, "Fünf Minuten Rast zerreißen den Weg nicht und zählen nicht als Bewegung")
let edgeDay = analyzed(
    [gps(0, 0, 0, speed: 0), gps(700, 5, 5, speed: 0)] + leg(from: 1400, seconds: 600, north: 0, speed: 1.4)
        + [gps(2010, 842, 0, speed: 0), gps(2200, 838, 4, speed: 0)]
)
check(edgeDay.stays.count == 2 && edgeDay.runs.count == 1, "Aufenthalte am ersten und letzten Punkt des Tages zählen")
let twitchy = analyzed((0..<30).map { gps(Double($0) * 120, $0 == 14 ? 180 : 0, 0, speed: 0, accuracy: 40) })
check(twitchy.stays.count == 1 && twitchy.runs.isEmpty, "Einzelner Ortungsfehler zerreißt den Aufenthalt nicht")

// So liefert der Tracker es: langsamer Puls von Ruhe-Marken, starkes Zittern dazwischen.
var restless = leg(from: 0, seconds: 600, north: -840, speed: 1.4)
restless += (1...60).map { gps(600 + Double($0) * 60, 45 * sin(Double($0) * 2.4), 45 * cos(Double($0) * 1.3), speed: nil, accuracy: 45) }
restless += (1...10).map { gps(4200 + Double($0) * 240, 0, 0, speed: 0) }
restless += leg(from: 6700, seconds: 600, north: 0, speed: 1.4)
let restlessDay = analyzed(restless)
check(restlessDay.stays.count == 1 && restlessDay.runs.count == 2, "Starkes Zittern in Innenräumen bleibt ein Aufenthalt (\(restlessDay.stays.count) Aufenthalte, \(restlessDay.runs.count) Wege)")

let torn = leg(from: 0, seconds: 600, north: -840, speed: 1.4)
    + (1...10).map { gps(600 + Double($0) * 60, 0, 0, speed: 0) }
    + [gps(1210, 70, 0), gps(1220, 72, 0), gps(1230, 5, 0), gps(1330, 0, 5)]
    + leg(from: 4000, seconds: 600, north: 40, speed: 1.4)
let tornDay = analyzed(torn)
check(tornDay.stays.count == 1 && abs((tornDay.stays.first?.minutes ?? 0) - 57) < 2, "Zittern vor einer stillen Phase verkürzt den Aufenthalt nicht (\(Int(tornDay.stays.first?.minutes ?? 0)) min)")

// Ausreißer und schnelle Fahrt.
var spiked = stroll
spiked[40] = gps(280, 2500, 1800, speed: 1.4)
spiked.append(gps(500, 700, 40, speed: 1, accuracy: 120))
spiked.append(gps(501, 700, 40, speed: 1, accuracy: -1))
let spikedDay = analyzed(spiked)
check(spikedDay.runs.count == 1 && abs(spikedDay.distance - strollDay.distance) < 5, "Ausreißer und ungenaue Fixes werden verworfen")
let stale = analyzed([gps(-5, -900, 0)] + stroll)
check(stale.runs.count == 1 && abs(stale.distance - strollDay.distance) < 25, "Veraltete Startposition wird verworfen")
let train = analyzed(stride(from: 0.0, through: 900, by: 5).map { gps($0, $0 * 70, 0, speed: 70) })
check(train.runs.count == 1 && train.runs.first?.kind == .transport && train.distance == 0, "Schneller Zug bleibt eine Fahrt")
check((train.runs.first?.samples.last?.lat ?? 0) > 10.56, "Schnelle Fahrt wird nicht als Ausreißer gekappt")

let sprint = analyzed(leg(from: 0, seconds: 300, north: 0, speed: 2.5) + leg(from: 301, seconds: 25, north: 752, speed: 8) + leg(from: 330, seconds: 300, north: 965, speed: 2.5))
check(sprint.runs.count == 1 && sprint.runs.first?.kind == .onFoot, "Sprint ist keine Fahrt")

// Straßenbahn: 5 Abschnitte mit Halten, davor und danach zu Fuß.
var tram = leg(from: 0, seconds: 300, north: 0, speed: 1.4)
var tramTime = 301.0, tramNorth = 421.0
for _ in 0..<5 {
    for second in 0..<50 {
        let speed = min(12, 1.2 * Double(min(second, 50 - second)))
        tramNorth += speed
        tram.append(gps(tramTime + Double(second), tramNorth, 0, speed: speed))
    }
    tramTime += 50 + 35 // Halt ohne neue Fixes
}
tram += leg(from: tramTime, seconds: 300, north: tramNorth + 5, speed: 1.4)
let tramDay = analyzed(tram)
check(tramDay.runs.map(\.kind) == [.onFoot, .transport, .onFoot], "Straßenbahn mit Halten bleibt eine Fahrt (\(tramDay.runs.map(\.kind.rawValue)))")
check(zip(tramDay.runs, tramDay.runs.dropFirst()).allSatisfy { $0.samples.last == $1.samples.first }, "Nachbarwege teilen sich den Grenzpunkt")
check(abs(tramDay.distance - 840) < 60, "Fahrt zählt nicht zur Gehstrecke (\(Int(tramDay.distance)) m)")

// Zeitleiste
let visitStay = visitDay.stays.first!
let scrubbed = TrackAnalyzer.nearest(in: [visitDay], to: trackDay0.addingTimeInterval(1500))
check(scrubbed?.lat == visitStay.lat && scrubbed?.bpm == visitStay.bpm, "nearest: Aufenthalt zählt")
check(abs((TrackAnalyzer.nearest(in: [strollDay], to: trackDay0.addingTimeInterval(602))?.t.timeIntervalSince(trackDay0) ?? 0) - 602) <= 4, "nearest: Punkt auf dem Weg")
check(TrackAnalyzer.nearest(in: [awayDay], to: trackDay0.addingTimeInterval(2000)) == nil, "nearest: leer in langer Lücke")
check(TrackAnalyzer.nearest(in: [], to: trackDay0) == nil, "nearest: leer ohne Tage")

section("GPS: Farbskala & Tempo")
func scaleDay(_ kind: TrackRun.Kind, _ speeds: [Double], _ bpms: [Double?], stays: [TrackStay] = []) -> TrackDay {
    let samples = zip(speeds, bpms).enumerated().map { index, pair in
        TrackSample(t: trackDay0.addingTimeInterval(Double(index) * 10), lat: 10, lon: -30, speed: pair.0, bpm: pair.1)
    }
    return TrackDay(dayKey: trackKey, runs: [TrackRun(kind: kind, samples: samples)], stays: stays, distance: 0, movingTime: 0)
}
let spread = scaleDay(.onFoot, (0...100).map { 1 + Double($0) * 0.03 }, (0...100).map { 60 + Double($0) })
if let pulse = TrackScale(days: [spread], metric: .pulse), let pace = TrackScale(days: [spread], metric: .pace) {
    check(abs(pulse.low - 65) <= 1 && abs(pulse.high - 155) <= 1, "Pulsskala: 5. bis 95. Perzentil (\(Int(pulse.low))–\(Int(pulse.high)))")
    check(abs(pace.low - 1.15) < 0.04 && abs(pace.high - 3.85) < 0.04, "Temposkala: 5. bis 95. Perzentil")
    check(pulse.position(0) == 0 && pulse.position(300) == 1 && abs(pulse.position((pulse.low + pulse.high) / 2) - 0.5) < 1e-9, "Lage auf 0…1 begrenzt")
} else {
    check(false, "Farbskala fehlt")
}
let calm = TrackScale(days: [scaleDay(.onFoot, [1.4, 1.4, 1.4], [70, 70, 70])], metric: .pulse)
check(calm?.low == 57.5 && calm?.high == 82.5, "Mindestspanne 25 bpm")
let slowScale = TrackScale(days: [scaleDay(.onFoot, [1.4, 1.4], [nil, nil])], metric: .pace)
check(abs((slowScale?.high ?? 0) - (slowScale?.low ?? 0) - 0.8) < 1e-9, "Mindestspanne 0,8 m/s")
check(TrackScale(days: [scaleDay(.transport, [20, 20], [nil, nil])], metric: .pace) == nil, "Fahrten zählen nicht zum Tempo")
check(TrackScale(days: [scaleDay(.onFoot, [1, 1], [nil, nil])], metric: .pulse) == nil, "Ohne Puls keine Pulsskala")
let night = TrackStay(lat: 10, lon: -30, start: trackDay0, end: trackDay0.addingTimeInterval(8 * 3600), bpm: 50)
let withNight = TrackScale(days: [scaleDay(.onFoot, Array(repeating: 1.4, count: 181), (0...180).map { 90 + Double($0) / 3 }, stays: [night])], metric: .pulse)
check(withNight?.low == 50 && (withNight?.high ?? 0) > 140, "Langer Aufenthalt erdrückt die Skala nicht")

check(TrackFormat.pace(1000.0 / 342) == "5:42", "Tempo 5:42")
check(TrackFormat.pace(1000.0 / 299.6) == "5:00" && TrackFormat.pace(1000.0 / 305) == "5:05", "Tempo rundet auf volle Sekunden")
check(TrackFormat.pace(0.5) == "33:20" && TrackFormat.pace(0.49) == nil && TrackFormat.pace(.nan) == nil, "Kein Tempo im Stehen")

section("GPS: Demo-Spuren")
let demoNow = Date()
var demoProblems: [String] = []
var demoShapes: Set<Int> = []
var demoMaxCount = 0
for key in sortedKeys {
    let record = demoDays[key]!
    let points = DemoTracks.points(for: record)
    demoMaxCount = max(demoMaxCount, points.count)
    if points != DemoTracks.points(for: record) { demoProblems.append("\(key): nicht deterministisch") }
    if zip(points, points.dropFirst()).contains(where: { $0.t >= $1.t }) { demoProblems.append("\(key): nicht chronologisch") }
    if points.contains(where: { $0.t > demoNow.addingTimeInterval(60) || DayKey.string(from: $0.t) != key }) { demoProblems.append("\(key): Zeit außerhalb") }
    if points.contains(where: { !(52.511...52.520).contains($0.lat) || !(13.349...13.379).contains($0.lon) }) { demoProblems.append("\(key): Ort außerhalb") }
    guard key != sortedKeys.last else { continue }
    let day = TrackAnalyzer.analyze(dayKey: key, points: points, heartRate: record.hrSamples)
    demoShapes.insert(Int(day.distance))
    if day.stays.count < 2 || day.runs.count < 2 { demoProblems.append("\(key): \(day.stays.count) Aufenthalte, \(day.runs.count) Wege") }
    if let workout = record.workouts.first, !workout.name.contains("Kraft") {
        let inside = day.runs.filter { $0.samples.first!.t >= workout.start.addingTimeInterval(-90) && $0.samples.last!.t <= workout.end.addingTimeInterval(90) }
        let covered = inside.reduce(0) { $0 + $1.samples.last!.t.timeIntervalSince($1.samples.first!.t) }
        if covered < workout.durationMinutes * 60 * 0.95 { demoProblems.append("\(key): \(workout.name) nur \(Int(covered / 60)) von \(Int(workout.durationMinutes)) min") }
        let kind: TrackRun.Kind = workout.name.hasPrefix("Rad") ? .transport : .onFoot
        if inside.contains(where: { $0.kind != kind }) { demoProblems.append("\(key): \(workout.name) falsch eingeordnet") }
    }
    if !record.hrSamples.isEmpty, day.runs.contains(where: { $0.samples.contains { $0.bpm == nil } }) { demoProblems.append("\(key): Puls fehlt") }
}
check(demoProblems.isEmpty, "120 Demo-Tage plausibel \(demoProblems.prefix(8))")
check(demoShapes.count > 60, "Wege unterscheiden sich von Tag zu Tag")
check(demoMaxCount < 5000, "Demo-Tag bleibt klein (höchstens \(demoMaxCount) Punkte)")
check(DemoTracks.points(for: DayRecord(date: DayKey.addDays(DayKey.today(), 1))).isEmpty, "Keine Punkte in der Zukunft")
check(DemoTracks.points(for: DayRecord(date: "kaputt")).isEmpty, "Ungültiges Datum ergibt keine Spur")

section("GPS: Leistung")
var longDay: [TrackPoint] = []
for index in 0..<20_000 {
    let t = Double(index) * 3
    longDay.append(gps(t, 3000 * sin(t / 1500), 3000 * cos(t / 1100), speed: 2.5 + sin(t / 90)))
}
let longPulse = (0..<1440).map { beat(Double($0) * 60, 110 + 30 * sin(Double($0) / 9)) }
let loiter = (0..<20_000).map { gps(Double($0) * 3, 38 * sin(Double($0) / 7), 38 * cos(Double($0) / 11), speed: 0.8) }
var perfStart = Date()
let longResult = analyzed(longDay, longPulse)
let longSeconds = Date().timeIntervalSince(perfStart)
perfStart = Date()
let loiterResult = analyzed(loiter, longPulse)
let loiterSeconds = Date().timeIntervalSince(perfStart)
check(longSeconds < 3 && loiterSeconds < 3, "20.000 Punkte in \(Int(longSeconds * 1000)) ms unterwegs, \(Int(loiterSeconds * 1000)) ms vor Ort (Debug-Build)")
check(loiterResult.stays.count == 1 && loiterResult.runs.isEmpty, "Herumlaufen am Ort ist ein Aufenthalt")
let keptSamples = longResult.runs.reduce(0) { $0 + $1.samples.count }
check(keptSamples < 15_000 && longResult.runs.count == 1, "Lange Wege werden ausgedünnt (\(keptSamples) von 20.000)")
if let samples = longResult.runs.first?.samples {
    // Ausdünnen darf Puls und Tempo nicht verfälschen.
    var worstPace = 0.0, worstPulse = 0.0, next = 1
    for index in 100..<19_900 {
        let t = trackDay0.addingTimeInterval(Double(index) * 3)
        while samples[next].t < t { next += 1 }
        let a = samples[next - 1], b = samples[next]
        let f = t.timeIntervalSince(a.t) / b.t.timeIntervalSince(a.t)
        let seconds = Double(index) * 3
        worstPace = max(worstPace, abs(a.speed + (b.speed - a.speed) * f - (2.5 + sin(seconds / 90))))
        worstPulse = max(worstPulse, abs(a.bpm! + (b.bpm! - a.bpm!) * f - (110 + 30 * sin((seconds - 30) / 540))))
    }
    check(worstPace < 0.25 && worstPulse < 2.5, "Puls und Tempo bleiben beim Ausdünnen erhalten (±\((worstPace * 100).rounded() / 100) m/s, ±\((worstPulse * 10).rounded() / 10) bpm)")
}
let perfDir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-trackperf-\(UUID().uuidString)")
let perfStore = TrackStore(directory: perfDir)
perfStore.append(longDay)
perfStart = Date()
for index in 0..<200 { perfStore.append([gps(70_000 + Double(index), 0, 0)]) }
let appendSeconds = Date().timeIntervalSince(perfStart)
perfStart = Date()
let perfCount = perfStore.points(for: trackKey).count
check(appendSeconds < 2 && perfCount == 20_200, "200× Anhängen in \(Int(appendSeconds * 1000)) ms, Laden in \(Int(Date().timeIntervalSince(perfStart) * 1000)) ms")
try? FileManager.default.removeItem(at: perfDir)

// MARK: Store-Roundtrip

section("MetricsStore")
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("pulse-selftest-\(UUID().uuidString)")
let store = MetricsStore(directory: tempDir)
store.merge(Array(demoDays.values))
check(store.days.count == 120, "Store enthält 120 Tage")
check(store.save(), "Speichern erfolgreich")

let reloaded = MetricsStore(directory: tempDir)
check(reloaded.days.count == 120, "Reload liefert 120 Tage")
if let lastKey = sortedKeys.last {
    let original = store.days[lastKey]
    let restored = reloaded.days[lastKey]
    check(original?.hrvRmssd == restored?.hrvRmssd, "HRV übersteht Roundtrip")
    check(original?.hrvSamples?.count == restored?.hrvSamples?.count && restored?.hrvSamples != nil, "HRV-Verlauf übersteht Roundtrip")
    // ISO-8601-Encoding rundet Dates auf ganze Sekunden → tolerant vergleichen.
    let hrStampDelta = abs((original?.hrSyncedAt?.timeIntervalSince1970 ?? -1) - (restored?.hrSyncedAt?.timeIntervalSince1970 ?? -2))
    check(hrStampDelta < 1, "hrSyncedAt übersteht Roundtrip (Sekunden-Präzision)")
    check(original?.sleepSessions.count == restored?.sleepSessions.count, "Schlaf-Sessions überstehen Roundtrip")
    check((restored?.hrSamples.count ?? 0) > 0, "HR-Samples des letzten Tages erhalten")
}
let historyCheck = reloaded.history(before: sortedKeys.last!, days: 30)
check(historyCheck.count == 30, "history(before:) liefert 30 Tage")
try? FileManager.default.removeItem(at: tempDir)

runHistoryTests()
runChartTests()
runCalendarTests()
runEventLabelTests()

// MARK: Vitalwerte

runVitalsTests()

// MARK: GitHub-Backup

runGitHubBackupTests()

// MARK: Karte

runTrackMapTests()
runTimelineImportTests()

// MARK: Coach

runCoachTests()

// MARK: Ergebnis

print("")
if failures.isEmpty {
    print("ALLE TESTS BESTANDEN ✅")
    exit(0)
} else {
    print("\(failures.count) TEST(S) FEHLGESCHLAGEN ❌")
    for failure in failures {
        print("  – \(failure)")
    }
    exit(1)
}
