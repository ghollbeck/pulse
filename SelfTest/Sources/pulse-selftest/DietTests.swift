import Foundation
@testable import PulseCore

private final class MemoryDiet: @unchecked Sendable {
    private let lock = NSLock()
    private var data = DietLogData()
    var value: DietLogData { lock.withLock { data } }
    var access: DietLogAccess {
        DietLogAccess(read: { self.value }, update: { change in
            var copy = self.value
            try change(&copy)
            self.lock.withLock { self.data = copy }
        })
    }
}

func dietTests() async {
    section("Ernährung: Lebensmittel und Ziele")
    check(Set(FoodCatalog.all.map(\.id)).count == FoodCatalog.all.count, "Eindeutige Kennungen")
    check(FoodCatalog.all.allSatisfy { $0.per100.isPlausible && $0.portion > 0 && $0.per100.kcal <= 900 }, "Alle Werte sind möglich")
    check(FoodCatalog.search("Hähn", language: .de).first?.id == "chicken_breast" && FoodCatalog.search("chick", language: .en).first?.german.isEmpty == false, "Suche in beiden Sprachen")
    check(FoodCatalog.search("susskart", language: .de).first?.id == "sweet_potato", "Umlaute und ß egal")
    check(FoodCatalog.search("egg", language: .en).first?.id == "egg" && FoodCatalog.search("  ", language: .en).isEmpty, "Treffer am Anfang zuerst")
    let goal = DietGoals.suggested(age: 30, sex: .male, heightCm: 180, weightKg: 80)
    check(goal == Nutrients(kcal: 2650, protein: 130, sugar: 90), "Vorschlag aus dem Profil (\(goal))")
    check(DietGoals(kcal: 2000, sugar: 0).resolved(goal) == Nutrients(kcal: 2000, protein: 130, sugar: 0), "Eigene Ziele gehen vor")

    section("Ernährung: Tagebuch")
    let snapshot = demoSnapshot()
    let today = snapshot.today, yesterday = DayKey.addDays(today, -1)
    let egg = FoodCatalog.all.first { $0.id == "egg" }!
    var data = DietLogData()
    data.add([egg.entry(grams: 120, day: today, time: "19:00", language: .en), egg.entry(grams: 60, day: today, time: "08:00", language: .en), egg.entry(grams: 60, day: yesterday, time: nil, language: .en)])
    check(data.entries.map(\.time) == [nil, "08:00", "19:00"], "Nach Tag und Uhrzeit sortiert")
    check(abs(data.total(on: today).kcal - 257.4) < 0.01 && data.total(on: DayKey.addDays(today, -3)) == Nutrients(), "Tagessumme")
    check(data.totals(from: DayKey.addDays(today, -10), to: today).count == 2, "Tage ohne Eintrag fehlen")
    check(abs((data.average(from: yesterday, to: today)?.kcal ?? 0) - 171.6) < 0.01 && DietLogData().average(from: yesterday, to: today) == nil, "Schnitt nur über eingetragene Tage")
    check(data.favourites().count == 1, "Je Lebensmittel ein Vorschlag")
    check(abs(data.entries[1].scaled(toGrams: 120).nutrients.protein - data.entries[1].nutrients.protein * 2) < 0.001, "Doppelte Menge, doppelte Werte")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-diet-\(UUID().uuidString)")
    let store = DietStore(directory: root, demo: false)
    check((try? store.load()) == .some(nil), "Keine Datei ist kein Fehler")
    try? store.save(data)
    check((try? store.load())??.entries.map(\.id) == data.entries.map(\.id), "Gespeichert und gelesen")
    try? Data("kaputt".utf8).write(to: store.url)
    check((try? store.load()) == nil, "Unlesbare Datei ist ein Fehler, kein leeres Tagebuch")
    try? FileManager.default.removeItem(at: root)
    check(ExportExtras.diet(DietLogData()) == nil && ExportExtras.diet(data) != nil, "Wird gesichert")
    check(DemoDiet.make(today: today).total(on: today).kcal > 500, "Demo-Einträge")

    section("Ernährung: Coach")
    let log = MemoryDiet()
    let registry = CoachToolRegistry.standard.adding(DietTools.all(log.access))
    func run(_ name: String, _ arguments: JSONValue) async -> (json: JSONValue, failed: Bool, card: CoachCard?) {
        let result = await registry.run(name: name, namespace: nil, arguments: arguments.text, snapshot: snapshot)
        return (JSONValue.parse(result.output) ?? .null, result.failed, result.card)
    }
    func food(_ name: String, _ kcal: Double, _ protein: Double, _ sugar: Double) -> [String: JSONValue] {
        ["name": .string(name), "grams": 100, "kcal": .number(kcal), "protein_g": .number(protein), "sugar_g": .number(sugar), "from_label": false]
    }
    func meal(_ day: String, _ items: [[String: JSONValue]]) -> JSONValue { ["date": .string(day), "time": "12:30", "items": .array(items.map { .object($0) })] }
    let saved = await run("log_food", meal(today, [food("Eier", 172, 15, 0.5), food("Brot", 115, 4, 1.5)]))
    check(!saved.failed && log.value.entries.count == 2 && saved.json["day_total"]?["kcal"] == 287, "Mahlzeit eingetragen, Tagessumme zurück")
    if case .food(let card)? = saved.card { check(card.entries.count == 2 && card.entries[0].isEstimate && saved.card?.isLogEntry == true, "Karte, als Schätzung markiert") } else { check(false, "Karte nach dem Eintragen") }
    check(await run("log_food", meal(DayKey.addDays(today, 1), [food("Eier", 172, 15, 0.5)])).failed, "Zukunft abgelehnt")
    check(await run("log_food", meal(today, [food("Eier", 172, 15, 0.5), food("Cola", 10, 0, 35)])).failed && log.value.entries.count == 2, "Unmögliche Werte abgelehnt, nichts gespeichert")
    let id = log.value.entries[0].id.uuidString
    var fixed = food("Eier", 200, 17, 0.6)
    fixed["food_id"] = .string(id); fixed["date"] = .string(today); fixed["time"] = .null; fixed["from_label"] = true
    check(!(await run("update_food_entry", .object(fixed))).failed && log.value.total(on: today).kcal == 315 && log.value.entries.first { $0.id.uuidString == id }?.time == "12:30", "Korrigieren ersetzt den Eintrag, Uhrzeit bleibt")
    let read = await run("get_food_log", ["start_date": .string(yesterday), "end_date": .string(today)])
    check(read.json["days"]?.arrayValue?.count == 1 && read.json["entries"]?.arrayValue?.count == 2, "Nachschlagen")
    check(await run("delete_food_entry", ["food_id": "x"]).failed && log.value.entries.count == 2, "Löschen nur mit gültiger ID")
    check(!(await run("delete_food_entry", ["food_id": .string(id)])).failed && log.value.entries.count == 1, "Löschen")
}
