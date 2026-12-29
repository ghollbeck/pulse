import Foundation
@testable import PulseCore

// Tests für Trainingstagebuch, Karten, Wetter, Ablauf und Sprachprotokolle.

private final class MemoryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var data = TrainingLogData()
    var value: TrainingLogData { lock.withLock { data } }
    var access: TrainingLogAccess {
        TrainingLogAccess(read: { self.value }, update: { change in
            var copy = self.value
            try change(&copy)
            self.lock.withLock { self.data = copy }
        })
    }
}

private func group(_ sets: Int, _ reps: Int?, _ kg: Double?, meters: Double? = nil, seconds: Double? = nil) -> JSONValue {
    ["sets": .number(Double(sets)), "reps": reps.map { .number(Double($0)) } ?? .null, "weight_kg": kg.map { .number($0) } ?? .null,
     "seconds": seconds.map { .number($0) } ?? .null, "distance_m": meters.map { .number($0) } ?? .null]
}

private func exercise(_ name: String, _ muscle: String, _ groups: [JSONValue]) -> JSONValue {
    ["name": .string(name), "muscle_group": .string(muscle), "set_groups": .array(groups)]
}

func trainingTests() async {
    section("Training: Eintragen")
    let snapshot = demoSnapshot()
    let today = snapshot.today
    let log = MemoryLog()
    let registry = CoachToolRegistry.standard.adding(TrainingTools.all(log.access))
    func run(_ name: String, _ arguments: JSONValue) async -> (json: JSONValue, failed: Bool, card: CoachCard?) {
        let result = await registry.run(name: name, namespace: nil, arguments: arguments.text, snapshot: snapshot)
        return (JSONValue.parse(result.output) ?? .null, result.failed, result.card)
    }
    func entry(_ day: String, _ exercises: [JSONValue]) -> JSONValue {
        ["date": .string(day), "time": .null, "title": .null, "exercises": .array(exercises), "note": .null]
    }

    check(ExerciseCatalog.key(for: "Bankdrücken") == ExerciseCatalog.key(for: "bench press"), "Deutsch und Englisch sind dieselbe Übung")
    check(ExerciseCatalog.key(for: "Zottman Curl Spezial").hasPrefix("custom_"), "Unbekannte Übung bekommt einen eigenen Schlüssel")
    let old = await run("log_workout", entry(DayKey.addDays(today, -7), [exercise("Bankdrücken", "chest", [group(3, 8, 60)])]))
    check(!old.failed && old.json["new_records"]?.arrayValue?.isEmpty == true, "Erster Eintrag ist kein Rekord")
    let first = await run("log_workout", entry(today, [exercise("bench press", "chest", [group(3, 8, 62.5)])]))
    check(!first.failed && first.json["new_records"]?.arrayValue?.count == 1, "Mehr Gewicht ist ein Rekord")
    if case .workout(let card)? = first.card { check(card.workout.exercises.first?.summary(.en) == "3 × 8 · 62.5 kg", "Karte zeigt die Sätze") } else { check(false, "Karte nach dem Eintragen") }
    _ = await run("log_workout", entry(today, [exercise("Kniebeugen", "legs", [group(2, 5, 100), group(1, 3, 110)])]))
    check(log.value.workouts.count == 2 && log.value.workouts.last?.setCount == 6, "Nachtrag landet in derselben Einheit")
    check(await run("log_workout", entry(DayKey.addDays(today, 1), [exercise("Plank", "core", [group(1, nil, nil, seconds: 60)])])).failed, "Zukunft abgelehnt")
    check(await run("log_workout", entry(today, [exercise("Dips", "chest", [group(3, nil, nil)])])).failed, "Satz ohne Angaben abgelehnt")
    check(await run("log_workout", entry(today, [exercise("Dips", "chest", [group(3, 8, 7000)])])).failed && log.value.workouts.last?.setCount == 6, "Unsinniges Gewicht abgelehnt, nichts gespeichert")

    let id = log.value.workouts.last!.id.uuidString
    let update: JSONValue = ["workout_id": .string(id), "date": .string(today), "time": "18:30", "title": .null, "note": .null,
                             "exercises": [exercise("Bankdrücken", "chest", [group(3, 8, 65)])]]
    check(!(await run("update_logged_workout", update)).failed && log.value.workouts.last?.volume == 1560, "Korrigieren ersetzt die Einheit")
    check(await run("delete_logged_workout", ["workout_id": "x"]).failed && log.value.workouts.count == 2, "Löschen nur mit gültiger ID")
    let goal: JSONValue = ["exercise": "Bankdrücken", "kind": "one_rep_max_kg", "target": 100, "by_date": .null]
    check(!(await run("set_training_goal", goal)).failed && log.value.goals.count == 1, "Ziel gesetzt")
    let progress = await run("get_exercise_progress", ["exercise": "Bench Press"])
    check(progress.json["sessions"] == 2 && progress.json["measure"] == "oneRepMax", "Fortschritt über beide Namen")
    check(!(await run("delete_logged_workout", ["workout_id": .string(id)])).failed && log.value.workouts.count == 1, "Löschen")
    check(!registry.definitions.text.contains("\"location"), "Kein Werkzeug für aufgezeichnete Wege")

    section("Training: Übersicht")
    let empty = TrainingAnalyzer.overview(TrainingLogData(), today: today, language: .de)
    check(empty.sections.isEmpty && empty.weeks.count == 12, "Leer ohne Einträge")
    let demo = DemoTraining.make(today: today)
    let overview = TrainingAnalyzer.overview(demo, today: today, language: .de)
    check(overview.sections.first == .goals && overview.sections.contains(.muscles) && overview.sections.contains(.cardio) && overview.sections.last == .sessions, "Abschnitte folgen den Daten")
    let bench = overview.strength.first { $0.key == ExerciseCatalog.key(for: "bench press") }
    check(bench?.trend == .up && bench?.measure == .oneRepMax, "Bankdrücken steigt")
    check(overview.goals.first?.current ?? 0 > 60, "Zielstand aus den Einträgen")
    check(overview.weeks.map(\.sessions).reduce(0, +) <= demo.workouts.count, "Wochen zählen nichts doppelt")
    let runner = TrainingLogData(workouts: (0..<5).map { index in
        LoggedWorkout(day: DayKey.addDays(today, -index * 3), exercises: [LoggedExercise(name: "Laufen", key: "running", muscle: .cardio, sets: [TrainingSet(seconds: 1800, meters: 5000)])])
    })
    let running = TrainingAnalyzer.overview(runner, today: today, language: .de)
    check(!running.sections.contains(.muscles) && running.sections.contains(.cardio) && !running.sections.contains(.volume), "Wer nur läuft, sieht keine Kraft-Abschnitte")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-training-\(UUID().uuidString)")
    let store = TrainingStore(directory: root, demo: false)
    check((try? store.load()) == .some(nil), "Ohne Datei: leer statt Fehler")
    try? store.save(demo)
    check((try? store.load())??.workouts.count == demo.workouts.count, "Speichern und laden")
    try? Data("kaputt".utf8).write(to: store.url)
    check((try? store.load()) == nil, "Unlesbare Datei ist ein Fehler")
    try? FileManager.default.removeItem(at: root)
}

func visualTests() async {
    section("Coach: Karten")
    let snapshot = demoSnapshot()
    func card(_ name: String, _ arguments: JSONValue) async -> CoachToolResult {
        await CoachToolRegistry.standard.run(name: name, namespace: nil, arguments: arguments.text, snapshot: snapshot)
    }
    func node(_ id: String, _ shape: String = "step") -> JSONValue { ["id": .string(id), "label": .string("Knoten " + id), "detail": .null, "shape": .string(shape), "tone": "neutral"] }
    func edge(_ from: String, _ to: String) -> JSONValue { ["from": .string(from), "to": .string(to), "label": .null] }
    let flow = await card("show_flowchart", ["title": "Ablauf", "note": .null, "nodes": [node("a", "start"), node("b", "decision"), node("c"), node("d", "result")],
                                             "edges": [edge("a", "b"), edge("b", "c"), edge("b", "d"), edge("c", "a")]])
    if case .flow(let flow)? = flow.card {
        check(flow.layers.map { $0.map(\.id) } == [["a"], ["b"], ["c", "d"]], "Ebenen, Rückkante zählt nicht")
        check(flow.backEdges.map(\.from) == ["c"], "Rückkante erkannt")
    } else { check(false, "Flussdiagramm: \(flow.output)") }
    check(await card("show_flowchart", ["title": "x", "note": .null, "nodes": [node("a"), node("b")], "edges": [edge("a", "zz")]]).failed, "Kante ins Leere abgelehnt")
    let points: JSONValue = [["x": "Mo", "y": 1], ["x": "Di", "y": 3]]
    let chart = await card("show_chart", ["title": "T", "unit": "kg", "style": "bar", "series": [["name": "A", "tone": "blue", "points": points]],
                                         "reference_label": .null, "reference_value": .null, "note": .null])
    if case .chart(let chart)? = chart.card { check(chart.axis == .labels && chart.series.first?.points.count == 2, "Diagramm") } else { check(false, "Diagramm: \(chart.output)") }
    let metric = await card("show_metric_chart", ["title": "HRV", "metrics": ["hrv"], "start_date": .string(DayKey.addDays(snapshot.today, -20)), "end_date": .string(snapshot.today),
                                                 "style": "line", "average_line": true, "note": .null])
    if case .chart(let chart)? = metric.card {
        check(chart.axis == .days && chart.series.first?.points.count ?? 0 > 10 && chart.reference != nil, "Kennzahl kommt aus den Daten, nicht vom Modell")
    } else { check(false, "Kennzahl-Diagramm: \(metric.output)") }
    if let data = try? JSONEncoder().encode(metric.card), let card = try? JSONDecoder().decode(CoachCard.self, from: data) { check(card == metric.card, "Karten überstehen das Speichern") } else { check(false, "Karten speichern") }
}

func weatherTests() async {
    section("Coach: Wetter")
    let hours = (0..<72).map { String(format: "2026-12-%02dT%02d:00", 29 + $0 / 24, $0 % 24) }
    let forecast: JSONValue = [
        "current": ["time": "2026-12-29T10:15", "temperature_2m": .number(4.2), "apparent_temperature": 1, "weather_code": 61, "wind_speed_10m": 12],
        "hourly": ["time": .array(hours.map { .string($0) }), "temperature_2m": .array(hours.indices.map { .number(Double($0)) }),
                   "precipitation_probability": .array(hours.map { _ in 40 }), "weather_code": .array(hours.map { _ in 3 }), "wind_speed_10m": .array(hours.map { _ in 9 })],
        "daily": ["time": ["2026-12-29", "2026-12-30", "2026-12-31"], "temperature_2m_min": [0, 1, 2], "temperature_2m_max": [5, 6, 7], "weather_code": [61, 0, 95],
                  "precipitation_probability_max": [80, .null, 10], "precipitation_sum": [.number(3.2), 0, 0], "uv_index_max": [1, 1, 1],
                  "sunrise": ["2026-12-29T08:12", "2026-12-30T08:12", "2026-12-31T08:12"], "sunset": ["2026-12-29T16:40", "2026-12-30T16:41", "2026-12-31T16:42"]],
    ]
    let snapshot = demoSnapshot()
    let here = CoachToolRegistry.standard.adding([WeatherTool(session: StubProtocol.session) { CoachPlace(latitude: 47.37691, longitude: 8.54169) }])
    StubProtocol.reset([.init(chunks: [forecast.data])])
    let result = await here.run(name: "get_weather", namespace: nil, arguments: "{\"place\":null,\"days\":2}", snapshot: snapshot)
    if case .weather(let card)? = result.card {
        check(card.hours.first?.time == "2026-12-29T10:00" && card.hours.count == 48 && card.days.count == 2, "Ab jetzt, 48 Stunden, gewünschte Tage")
        check(card.days[1].rainChance == nil && card.days[0].sunset == "16:40", "Fehlende Werte bleiben leer")
    } else { check(false, "Wetterkarte: \(result.output)") }
    let url = StubProtocol.seen.first?.url ?? ""
    check(url.contains("latitude=47.4&") && url.contains("longitude=8.5&"), "Standort nur gerundet")
    check(!result.output.contains("47.") && !result.output.contains("latitude"), "Modell sieht keine Koordinaten")
    let nowhere = CoachToolRegistry.standard.adding([WeatherTool(session: StubProtocol.session) { nil }])
    StubProtocol.reset([])
    check(await nowhere.run(name: "get_weather", namespace: nil, arguments: "{\"place\":null,\"days\":null}", snapshot: snapshot).failed && StubProtocol.seen.isEmpty, "Ohne Standort keine Anfrage")
    StubProtocol.reset([.init(status: 503)])
    check(await here.run(name: "get_weather", namespace: nil, arguments: "{\"place\":null,\"days\":null}", snapshot: snapshot).failed, "Ausfall wird gemeldet")
}

private struct SlowTool: CoachTool {
    let name: String
    let isSequential: Bool
    let trace: Trace
    let description = "x"
    let parameters: [CoachParameter] = []
    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String { name }
    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        trace.enter()
        try await Task.sleep(nanoseconds: name == "slow" ? 120_000_000 : 40_000_000)
        trace.leave()
        return ["tool": .string(name)]
    }

    final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0, peak = 0
        var most: Int { lock.withLock { peak } }
        func enter() { lock.withLock { active += 1; peak = max(peak, active) } }
        func leave() { lock.withLock { active -= 1 } }
    }
}

func loopTests() async {
    section("Coach: Ablauf nach Pi")
    let snapshot = demoSnapshot()
    let client = ResponsesClient(credentials: CoachCredentials(provider: .chatGPT) { _ in "t" }, session: StubProtocol.session, pause: { _ in })
    func calls(_ names: [String]) -> StubProtocol.Reply {
        sse(names.enumerated().map { index, name in
            ["type": "response.output_item.done", "output_index": .number(Double(index)), "item": ["type": "function_call", "call_id": .string(name), "name": .string(name), "arguments": "{}"]]
        } + [["type": "response.completed", "response": [:]]])
    }
    for sequential in [false, true] {
        let trace = SlowTool.Trace()
        let registry = CoachToolRegistry.standard.adding([SlowTool(name: "slow", isSequential: false, trace: trace), SlowTool(name: "fast", isSequential: sequential, trace: trace)])
        StubProtocol.reset([calls(["slow", "fast"]), sse(answer("Fertig"))])
        do { for try await _ in CoachAgent(client: client, registry: registry).run(turns: [.init(isUser: true, text: "x")], snapshot: snapshot, model: "m") {} } catch { check(false, "Ablauf: \(error)") }
        let outputs = (JSONValue.parse(StubProtocol.seen.last?.body ?? "")?["input"]?.arrayValue ?? []).filter { $0["type"] == "function_call_output" }.compactMap { $0["call_id"]?.stringValue }
        check(outputs == ["slow", "fast"], "Ergebnisse in der Reihenfolge des Modells")
        check(trace.most == (sequential ? 1 : 2), sequential ? "Schreibende Werkzeuge einzeln" : "Lesende Werkzeuge gleichzeitig")
    }

    let steering = CoachSteering()
    _ = steering.add("Und gestern?")
    StubProtocol.reset([sse(answer("Heute gut")), sse(answer("Gestern auch"))])
    var steered: [String] = []
    do {
        for try await event in CoachAgent(client: client).run(turns: [.init(isUser: true, text: "Heute?")], snapshot: snapshot, model: "m", steering: steering) {
            if case .steered(let text) = event { steered.append(text) }
        }
    } catch { check(false, "Zwischenfrage: \(error)") }
    check(steered == ["Und gestern?"] && JSONValue.parse(StubProtocol.seen.last?.body ?? "")?["input"]?.arrayValue?.last?["content"] == "Und gestern?", "Zwischenfrage geht in derselben Antwort mit")
    check(!steering.add("zu spät"), "Nach dem Ende nimmt sie nichts mehr an")
}

func voiceTests() {
    section("Stimme: GPT-Live")
    let openAI = OpenAILiveCodec()
    let registry = CoachToolRegistry.standard.adding(TrainingTools.all(MemoryLog().access))
    let start = openAI.start(instructions: "Hi", voice: "marin", registry: registry)
    check(start["type"] == "session.start" && start["session"]?["delegation"]?["type"] == "client" && start["session"]?["audio"]?["format"]?["rate"] == 24000, "Startnachricht")
    let request = openAI.request(key: "sk-test")
    check(request.url?.query == nil && request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test", "Schlüssel nur im Kopf, nicht in der Adresse")
    let pcm = Data([1, 2, 3, 4])
    check(openAI.events(["type": "session.output_audio.delta", "delta": .string(pcm.base64EncodedString())]) == [.audio(pcm)], "Ton")
    check(openAI.events(["type": "session.delegation.created", "delegation": ["id": "d1", "type": "delegation"]]) == [.delegated(id: "d1")], "Aufgabe an den Coach")
    check(openAI.events(["type": "error", "error": ["code": "invalid_api_key", "message": "x"]]) == [.failed(.invalidKey)], "Falscher Schlüssel")
    check(openAI.events(["type": "irgendwas.neues"]).isEmpty, "Unbekannte Ereignisse stören nicht")
    check(openAI.result(String(repeating: "a", count: 9000), delegation: "d1")["content"]?.stringValue?.count == 1400, "Ergebnis gekürzt")

    section("Trainingstagebuch in der Sicherung")
    check(ExportExtras.training(TrainingLogData()) == nil, "Leeres Tagebuch erzeugt keine Datei")
    check(ExportExtras.training(DemoTraining.make(today: DayKey.today())) != nil, "Tagebuch wird gesichert")

    section("Stimme: Gemini Live")
    let gemini = GeminiLiveCodec()
    let setup = gemini.start(instructions: "Hi", voice: "Kore", registry: registry)["setup"]
    let functions = setup?["tools"]?.arrayValue?.first?["functionDeclarations"]?.arrayValue ?? []
    check(functions.count == registry.tools.count && Set(functions.compactMap { $0["name"]?.stringValue }).count == functions.count, "Alle Werkzeuge, eindeutige Namen")
    let text = JSONValue.array(functions).text
    check(!text.contains("additionalProperties") && !text.contains("\"type\":[") && !text.contains("\"type\":\"object\""), "Schema in Googles Form")
    let logging = functions.first { $0["name"] == "log_workout" }?["parameters"]
    check(logging?["properties"]?["time"]?["nullable"] == true && logging?["required"]?.arrayValue?.contains("exercises") == true
        && logging?["required"]?.arrayValue?.contains("time") == false, "Optionale Felder")
    let message: JSONValue = ["serverContent": ["interrupted": true, "outputTranscription": ["text": "Hallo"], "modelTurn": ["parts": [["inlineData": ["data": .string(pcm.base64EncodedString())]]]], "turnComplete": true]]
    check(gemini.events(message) == [.interrupted, .assistantText("Hallo"), .audio(pcm), .turnComplete], "Unterbrechung vor neuem Ton")
    let call = gemini.events(["toolCall": ["functionCalls": [["id": "1", "name": "get_profile", "args": ["a": 1]]]]])
    check(call == [.toolCalls([VoiceToolCall(id: "1", name: "get_profile", arguments: "{\"a\":1}")])], "Werkzeugaufruf")
    check(VoiceError.from(status: 400, body: ["error": ["status": "INVALID_ARGUMENT", "message": "API key not valid. Please pass a valid API key."]]) == .invalidKey, "Falscher Schlüssel bei Google")
    check(VoiceError.from(status: 404, body: nil) == .modelUnavailable, "Modell nicht freigeschaltet")
}
