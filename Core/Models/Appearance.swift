import Foundation

/// Erscheinungsbild der App. Standard ist Dunkel, damit sich Pulse nicht von
/// selbst umfärbt; „System“ folgt der iOS-Einstellung.
public enum PulseAppearance: String, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public static let defaultValue = PulseAppearance.dark

    /// Liest den gespeicherten Wert; fehlt er oder ist er unbekannt, gilt der Standard.
    public init(stored: String?) {
        self = stored.flatMap(PulseAppearance.init(rawValue:)) ?? .defaultValue
    }

    public var id: String { rawValue }

    public func label(_ lang: PulseLanguage) -> String {
        switch (self, lang) {
        case (.system, _): return "System"
        case (.light, .de): return "Hell"
        case (.light, .en): return "Light"
        case (.dark, .de): return "Dunkel"
        case (.dark, .en): return "Dark"
        }
    }
}
