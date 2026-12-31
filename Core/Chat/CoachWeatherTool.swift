import Foundation

public struct CoachPlace: Sendable {
    public let latitude: Double
    public let longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Wetter von Open-Meteo (frei für private Nutzung, ohne Schlüssel). Der
/// Standort geht auf rund 10 km gerundet dorthin und nie an das Modell.
public struct WeatherTool: CoachTool {
    public let namespace = CoachNamespace.weather
    public let name = "get_weather"
    public let description = "Weather now and forecast for up to 10 days, with hourly values for 48 hours; also shown as a card. Use it for outdoor training, heat, rain or the best time of day. Leave place null for the user's current location."
    public let parameters: [CoachParameter] = [
        CoachParameter("place", .string, "City or place name, or null for where the user is.", optional: true),
        CoachParameter("days", .integer, "1 to 10 days including today. null = 5.", optional: true),
    ]

    let session: URLSession
    let location: @Sendable () async -> CoachPlace?

    public init(session: URLSession = .coach, location: @escaping @Sendable () async -> CoachPlace?) {
        self.session = session
        self.location = location
    }

    public func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Wetter abrufen" : "Checking the weather", arguments.text("place", limit: 40) ?? "")
    }

    public func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { try await output(arguments, snapshot).json }

    public func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        let days = try arguments.integer("days", in: 1...10, default: 5)
        var name = ""
        let place: CoachPlace
        if let query = arguments.text("place", limit: 80) {
            let found = try await geocode(query, snapshot.language)
            (name, place) = (found.name, found.place)
        } else if let here = await location() {
            place = here
        } else {
            throw CoachToolError("The current location is not available. Ask the user for a place, or tell them they can allow it under Settings > Coach.")
        }
        func rounded(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }
        let body = try await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": rounded(place.latitude), "longitude": rounded(place.longitude), "timezone": "auto", "forecast_days": "\(max(days, 3))",
            "current": "temperature_2m,apparent_temperature,weather_code,wind_speed_10m",
            "hourly": "temperature_2m,precipitation_probability,weather_code,wind_speed_10m",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,uv_index_max,sunrise,sunset",
        ])
        guard let card = Self.card(body, place: name, days: days) else { throw CoachToolError("The weather service sent no usable forecast.") }
        return CoachToolOutput(Self.json(card), card: .weather(card))
    }

    // MARK: - Netz

    private func get(_ address: String, _ query: [String: String]) async throws -> JSONValue {
        var parts = URLComponents(string: address)!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let (data, response) = try? await session.data(from: parts.url!), (response as? HTTPURLResponse)?.statusCode == 200,
              let body = JSONValue.parse(data) else {
            throw CoachToolError("The weather service cannot be reached right now.")
        }
        return body
    }

    private func geocode(_ query: String, _ language: PulseLanguage) async throws -> (name: String, place: CoachPlace) {
        let body = try await get("https://geocoding-api.open-meteo.com/v1/search", ["name": query, "count": "1", "language": language.rawValue])
        guard let hit = body["results"]?.arrayValue?.first, let latitude = hit["latitude"]?.doubleValue, let longitude = hit["longitude"]?.doubleValue else {
            throw CoachToolError("No place called \(query) was found.")
        }
        let name = [hit["name"]?.stringValue, hit["country_code"]?.stringValue].compactMap { $0 }.joined(separator: ", ")
        return (name.isEmpty ? query : name, CoachPlace(latitude: latitude, longitude: longitude))
    }

    // MARK: - Auswerten

    public static func card(_ body: JSONValue, place: String, days: Int) -> WeatherCard? {
        guard let current = body["current"], let temperature = current["temperature_2m"]?.doubleValue,
              let now = current["time"]?.stringValue, let hourly = body["hourly"], let daily = body["daily"],
              let times = hourly["time"]?.arrayValue, let dates = daily["time"]?.arrayValue else { return nil }
        func value(_ table: JSONValue, _ field: String, _ index: Int) -> JSONValue? {
            guard let list = table[field]?.arrayValue, list.indices.contains(index) else { return nil }
            return list[index]
        }
        let hour = String(now.prefix(13))
        let hours = times.enumerated().compactMap { index, time -> WeatherCard.Hour? in
            guard let time = time.stringValue, time.prefix(13) >= hour, let degrees = value(hourly, "temperature_2m", index)?.doubleValue else { return nil }
            return .init(time: time, temperature: degrees, rainChance: value(hourly, "precipitation_probability", index)?.doubleValue,
                         code: Int(value(hourly, "weather_code", index)?.doubleValue ?? 0), wind: value(hourly, "wind_speed_10m", index)?.doubleValue)
        }
        let list = dates.enumerated().compactMap { index, date -> WeatherCard.Day? in
            guard let date = date.stringValue, let low = value(daily, "temperature_2m_min", index)?.doubleValue,
                  let high = value(daily, "temperature_2m_max", index)?.doubleValue else { return nil }
            func clock(_ field: String) -> String? { value(daily, field, index)?.stringValue.map { String($0.suffix(5)) } }
            return .init(date: date, low: low, high: high, rainChance: value(daily, "precipitation_probability_max", index)?.doubleValue,
                         rain: value(daily, "precipitation_sum", index)?.doubleValue, code: Int(value(daily, "weather_code", index)?.doubleValue ?? 0),
                         uv: value(daily, "uv_index_max", index)?.doubleValue, sunrise: clock("sunrise"), sunset: clock("sunset"))
        }
        guard !hours.isEmpty, !list.isEmpty else { return nil }
        return WeatherCard(
            place: place, temperature: temperature, feelsLike: current["apparent_temperature"]?.doubleValue, wind: current["wind_speed_10m"]?.doubleValue,
            code: Int(current["weather_code"]?.doubleValue ?? 0), hours: Array(hours.prefix(48)), days: Array(list.prefix(days))
        )
    }

    private static func json(_ card: WeatherCard) -> JSONValue {
        [
            "place": card.place.isEmpty ? "user's current location" : .string(card.place),
            "now": ["temp_c": .rounded(card.temperature), "feels_like_c": .rounded(card.feelsLike), "wind_kmh": .rounded(card.wind), "sky": .string(sky(card.code, .en))],
            "hour_columns": ["local_time", "temp_c", "rain_chance_pct", "wind_kmh", "sky"],
            "hours": .array(card.hours.map { [.string($0.time), .rounded($0.temperature), .rounded($0.rainChance), .rounded($0.wind), .string(sky($0.code, .en))] }),
            "day_columns": ["date", "low_c", "high_c", "rain_chance_pct", "rain_mm", "uv_max", "sunrise", "sunset", "sky"],
            "days": .array(card.days.map {
                [.string($0.date), .rounded($0.low), .rounded($0.high), .rounded($0.rainChance), .rounded($0.rain, 1), .rounded($0.uv), .optional($0.sunrise), .optional($0.sunset), .string(sky($0.code, .en))]
            }),
            "note": "The forecast card is already visible to the user.",
        ]
    }

    /// WMO-Wettercode als Text.
    public static func sky(_ code: Int, _ language: PulseLanguage) -> String {
        let de = language == .de
        switch code {
        case 0: return de ? "klar" : "clear"
        case 1, 2: return de ? "leicht bewölkt" : "partly cloudy"
        case 3: return de ? "bedeckt" : "overcast"
        case 45, 48: return de ? "Nebel" : "fog"
        case 51, 53, 55: return de ? "Nieselregen" : "drizzle"
        case 56, 57, 66, 67: return de ? "gefrierender Regen" : "freezing rain"
        case 61, 63: return de ? "Regen" : "rain"
        case 65: return de ? "starker Regen" : "heavy rain"
        case 71, 73, 75, 77, 85, 86: return de ? "Schnee" : "snow"
        case 80, 81, 82: return de ? "Schauer" : "showers"
        case 95...99: return de ? "Gewitter" : "thunderstorm"
        default: return de ? "unbekannt" : "unknown"
        }
    }
}
