import Foundation

/// Bekannte Übungen mit deutschen und englischen Namen. Sorgt dafür, dass
/// „Bankdrücken“ und „bench press“ dieselbe Verlaufskurve ergeben. Unbekannte
/// Übungen bleiben unter ihrem eigenen Namen erhalten.
public enum ExerciseCatalog {
    public struct Entry: Sendable {
        public let key: String
        public let de: String
        public let en: String
        public let muscle: MuscleGroup
        let aliases: [String]
    }

    private static func e(_ key: String, _ de: String, _ en: String, _ muscle: MuscleGroup, _ aliases: String...) -> Entry {
        Entry(key: key, de: de, en: en, muscle: muscle, aliases: aliases)
    }

    public static let entries: [Entry] = [
        e("bench_press", "Bankdrücken", "Bench press", .chest, "bench", "barbell bench press", "flat bench", "flachbankdrücken", "bank drücken"),
        e("incline_bench_press", "Schrägbankdrücken", "Incline bench press", .chest, "incline bench", "incline press"),
        e("dumbbell_bench_press", "Kurzhantel-Bankdrücken", "Dumbbell bench press", .chest, "db bench", "dumbbell press", "kurzhantelbankdrücken"),
        e("push_up", "Liegestütze", "Push-ups", .chest, "pushup", "press up", "liegestütz", "liegestützen"),
        e("dip", "Dips", "Dips", .chest, "barrendips"),
        e("chest_fly", "Fliegende", "Chest fly", .chest, "flys", "flies", "butterfly", "cable fly", "pec deck"),
        e("deadlift", "Kreuzheben", "Deadlift", .back, "conventional deadlift", "dead lift"),
        e("romanian_deadlift", "Rumänisches Kreuzheben", "Romanian deadlift", .legs, "rdl"),
        e("pull_up", "Klimmzüge", "Pull-ups", .back, "pullup", "klimmzug", "chin up", "chinup"),
        e("lat_pulldown", "Latzug", "Lat pulldown", .back, "lat pull down", "latziehen", "pulldown"),
        e("barbell_row", "Langhantelrudern", "Barbell row", .back, "bent over row", "row", "rows", "vorgebeugtes rudern"),
        e("dumbbell_row", "Kurzhantelrudern", "Dumbbell row", .back, "one arm row", "einarmiges rudern"),
        e("cable_row", "Kabelrudern", "Seated cable row", .back, "seated row", "rudern am kabel", "sitzendes rudern"),
        e("face_pull", "Face Pulls", "Face pulls", .shoulders),
        e("overhead_press", "Schulterdrücken", "Overhead press", .shoulders, "shoulder press", "military press", "ohp", "überkopfdrücken"),
        e("lateral_raise", "Seitheben", "Lateral raises", .shoulders, "side raise", "side lateral raise"),
        e("rear_delt_fly", "Reverse Flys", "Rear delt fly", .shoulders, "reverse fly", "reverse butterfly"),
        e("biceps_curl", "Bizeps-Curls", "Biceps curls", .arms, "curl", "bicep curl", "barbell curl", "dumbbell curl", "bizepscurl", "langhantelcurl", "kurzhantelcurl"),
        e("hammer_curl", "Hammer-Curls", "Hammer curls", .arms),
        e("triceps_pushdown", "Trizepsdrücken", "Triceps pushdown", .arms, "tricep pushdown", "pushdown", "trizeps am kabel"),
        e("triceps_extension", "Trizepsstrecken", "Triceps extension", .arms, "skullcrusher", "skull crusher", "tricep extension"),
        e("squat", "Kniebeugen", "Squat", .legs, "back squat", "barbell squat", "kniebeuge"),
        e("front_squat", "Frontkniebeugen", "Front squat", .legs, "frontkniebeuge"),
        e("goblet_squat", "Goblet Squats", "Goblet squat", .legs),
        e("leg_press", "Beinpresse", "Leg press", .legs, "beinpressen"),
        e("lunge", "Ausfallschritte", "Lunges", .legs, "ausfallschritt", "walking lunge"),
        e("bulgarian_split_squat", "Bulgarische Kniebeugen", "Bulgarian split squat", .legs, "split squat"),
        e("leg_extension", "Beinstrecker", "Leg extension", .legs, "beinstrecken"),
        e("leg_curl", "Beinbeuger", "Leg curl", .legs, "hamstring curl", "beincurl"),
        e("calf_raise", "Wadenheben", "Calf raises", .legs),
        e("hip_thrust", "Hip Thrusts", "Hip thrust", .glutes, "glute bridge", "beckenheben"),
        e("plank", "Unterarmstütz", "Plank", .core, "planke", "planks"),
        e("sit_up", "Sit-ups", "Sit-ups", .core, "situp"),
        e("crunch", "Crunches", "Crunches", .core, "bauchpresse"),
        e("leg_raise", "Beinheben", "Leg raises", .core, "hanging leg raise", "hängendes beinheben"),
        e("russian_twist", "Russian Twists", "Russian twists", .core),
        e("kettlebell_swing", "Kettlebell-Swings", "Kettlebell swings", .fullBody, "swing", "kb swing"),
        e("burpee", "Burpees", "Burpees", .fullBody),
        e("clean", "Umsetzen", "Clean", .fullBody, "power clean"),
        e("running", "Laufen", "Running", .cardio, "run", "jog", "jogging", "joggen", "treadmill", "laufband", "lauf"),
        e("cycling", "Radfahren", "Cycling", .cardio, "bike", "biking", "fahrrad", "spinning", "ergometer", "rad"),
        e("rowing", "Rudergerät", "Rowing machine", .cardio, "rower", "rowing", "erg"),
        e("swimming", "Schwimmen", "Swimming", .cardio, "swim"),
        e("walking", "Gehen", "Walking", .cardio, "walk", "spaziergang", "hiking", "wandern"),
        e("jump_rope", "Seilspringen", "Jump rope", .cardio, "skipping"),
        e("basketball", "Basketball", "Basketball", .cardio, "hoops", "streetball"),
        e("soccer", "Fußball", "Soccer", .cardio, "football", "fussball"),
        e("tennis", "Tennis", "Tennis", .cardio),
        e("climbing", "Klettern", "Climbing", .cardio, "bouldern", "bouldering"),
        e("boxing", "Boxen", "Boxing", .cardio, "kickboxing", "kickboxen"),
        e("hiit", "HIIT", "HIIT", .cardio, "intervalltraining", "interval training"),
        e("elliptical", "Crosstrainer", "Elliptical", .cardio, "cross trainer"),
        e("stretching", "Dehnen", "Stretching", .mobility, "stretch"),
        e("yoga", "Yoga", "Yoga", .mobility),
    ]

    private static let index: [String: Entry] = {
        var result: [String: Entry] = [:]
        for entry in entries {
            for name in [entry.key, entry.de, entry.en] + entry.aliases { result[normalized(name)] = entry }
        }
        return result
    }()

    /// Klein, ohne Akzente, Satzzeichen und Leerraum.
    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
    }

    public static func entry(for name: String) -> Entry? {
        let plain = normalized(name)
        if let entry = index[plain] { return entry }
        // Mehrzahl: „squats“, „deadlifts“, „lunges“.
        if plain.hasSuffix("s"), let entry = index[String(plain.dropLast())] { return entry }
        if plain.hasSuffix("es"), let entry = index[String(plain.dropLast(2))] { return entry }
        return nil
    }

    public static func key(for name: String) -> String {
        entry(for: name)?.key ?? "custom_" + normalized(name)
    }

    public static func label(key: String, fallback: String, _ language: PulseLanguage) -> String {
        guard let entry = entries.first(where: { $0.key == key }) else { return fallback }
        return language == .de ? entry.de : entry.en
    }
}
