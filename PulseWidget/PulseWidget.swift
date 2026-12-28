import WidgetKit
import SwiftUI

// Eigenständiges Widget-Target. Liest den Tages-Snapshot aus dem geteilten
// App-Group-Container (die App schreibt ihn via WidgetBridge). Bewusst ohne
// Core-Abhängigkeit — nur Primitive.

/// App Group dieses Builds, gleiche Auswahl wie `WidgetBridge.appGroup` in der App
/// (synchron halten). Sideloading-Tools machen `ALTAppGroups` und die neue Bundle-ID
/// an der App fest, daher wird zusätzlich die umschließende App gelesen
/// (Pulse.app/PlugIns/PulseWidget.appex).
private let appGroup: String = {
    let fallback = "group.com.gaborhollbeck.pulse"
    let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    let hostApp = Bundle(url: appURL)
    var candidates = [Bundle.main, hostApp].compactMap { $0 }.flatMap {
        $0.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
    }
    candidates.append(fallback)
    if let bundleID = hostApp?.bundleIdentifier {
        candidates.append("group." + bundleID)
    }
    return candidates.first {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
    } ?? fallback
}()

/// Sprache aus dem App-Snapshot ("de"/"en", Default de).
private var widgetIsGerman: Bool {
    (UserDefaults(suiteName: appGroup)?.string(forKey: "app.language") ?? "de") == "de"
}

// MARK: - Daten

struct PulseEntry: TimelineEntry {
    let date: Date
    let score: Int?
    let zone: String
    let sleepPerformance: Double?
    let strain: Double?
    let strainTarget: Double?
    /// "light", "dark" oder "system", wie in der App gewählt.
    let appearance: String
}

struct PulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseEntry {
        PulseEntry(
            date: Date(), score: 72, zone: "green", sleepPerformance: 88, strain: 9.5, strainTarget: 14.4,
            appearance: UserDefaults(suiteName: appGroup)?.string(forKey: "app.appearance") ?? "dark"
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        completion(readEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        // Werte ändern sich real nur nach einem Sync — 2-h-Refresh reicht.
        let next = Calendar.current.date(byAdding: .hour, value: 2, to: Date()) ?? Date().addingTimeInterval(7200)
        completion(Timeline(entries: [readEntry()], policy: .after(next)))
    }

    private func readEntry() -> PulseEntry {
        let defaults = UserDefaults(suiteName: appGroup)
        return PulseEntry(
            date: Date(),
            score: defaults?.object(forKey: "recovery.score") as? Int,
            zone: defaults?.string(forKey: "recovery.zone") ?? "none",
            sleepPerformance: defaults?.object(forKey: "sleep.performance") as? Double,
            strain: defaults?.object(forKey: "strain.value") as? Double,
            strainTarget: defaults?.object(forKey: "strain.target") as? Double,
            appearance: defaults?.string(forKey: "app.appearance") ?? "dark"
        )
    }
}

// MARK: - Farben & Bausteine

/// Farben des Widgets, gleiche Werte wie `Theme` in der App (synchron halten).
/// Fest aufgelöst statt dynamisch: das in der App gewählte Erscheinungsbild
/// kann vom System abweichen.
private struct WidgetPalette {
    let isDark: Bool

    /// `appearance` ist "light", "dark" oder "system" (dann zählt iOS).
    init(appearance: String, system: ColorScheme) {
        switch appearance {
        case "light": isDark = false
        case "system": isDark = system == .dark
        default: isDark = true
        }
    }

    private func pick(_ light: UInt32, _ dark: UInt32) -> Color {
        let hex = isDark ? dark : light
        return Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    var background: Color { pick(0xFFFFFF, 0x191919) }
    var textPrimary: Color { pick(0x1A1A1A, 0xF2F2F2) }
    var textSecondary: Color { pick(0x666666, 0xA0A0A0) }
    var sleepPurple: Color { pick(0x6350D0, 0x9B8CFF) }
    var strainBlue: Color { pick(0x1A64C8, 0x4A9DFF) }

    func zone(_ zone: String) -> Color {
        switch zone {
        case "green": return pick(0x0E7339, 0x2FD673)
        case "yellow": return pick(0x855D00, 0xF5C542)
        case "red": return pick(0xC02424, 0xEF5350)
        default: return textSecondary
        }
    }
}

private struct WidgetRing: View {
    var value: Double? // 0–1
    var color: Color
    var lineWidth: CGFloat
    var inset: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(value ?? 0, 0.01), 1)))
                .stroke(
                    color.opacity(value == nil ? 0.25 : 1),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .padding(inset)
    }
}

// MARK: - Kleines Widget: Recovery-Ring

struct RecoveryWidgetView: View {
    @Environment(\.colorScheme) private var colorScheme
    var entry: PulseEntry

    private var palette: WidgetPalette {
        WidgetPalette(appearance: entry.appearance, system: colorScheme)
    }

    var body: some View {
        ZStack {
            if let score = entry.score {
                Circle()
                    .stroke(palette.zone(entry.zone).opacity(0.16), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0.01, min(1, Double(score) / 100))))
                    .stroke(palette.zone(entry.zone), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(score)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                    Text("Recovery")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.title2)
                        .foregroundStyle(palette.zone("none"))
                    Text(widgetIsGerman ? "Öffne Pulse" : "Open Pulse")
                        .font(.caption2)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
        .padding(14)
        .containerBackground(palette.background, for: .widget)
    }
}

struct PulseRecoveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseRecovery", provider: PulseProvider()) { entry in
            RecoveryWidgetView(entry: entry)
        }
        .configurationDisplayName("Recovery")
        .description(widgetIsGerman ? "Dein aktueller Recovery-Score auf einen Blick." : "Your current recovery score at a glance.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - Mittleres Widget: Tages-Übersicht (3 Ringe)

struct OverviewWidgetView: View {
    @Environment(\.colorScheme) private var colorScheme
    var entry: PulseEntry

    private var palette: WidgetPalette {
        WidgetPalette(appearance: entry.appearance, system: colorScheme)
    }

    private var strainOfTarget: Double? {
        guard let strain = entry.strain, let target = entry.strainTarget, target > 0 else { return nil }
        return min(1, strain / target)
    }

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                WidgetRing(value: entry.score.map { Double($0) / 100 }, color: palette.zone(entry.zone), lineWidth: 9, inset: 0)
                WidgetRing(value: entry.sleepPerformance.map { $0 / 100 }, color: palette.sleepPurple, lineWidth: 9, inset: 12)
                WidgetRing(value: strainOfTarget, color: palette.strainBlue, lineWidth: 9, inset: 24)
            }
            .frame(width: 108, height: 108)

            VStack(alignment: .leading, spacing: 8) {
                row(color: palette.zone(entry.zone), label: "Recovery",
                    value: entry.score.map { "\($0) %" } ?? "–")
                row(color: palette.sleepPurple, label: widgetIsGerman ? "Schlaf" : "Sleep",
                    value: entry.sleepPerformance.map { "\(Int($0.rounded())) %" } ?? "–")
                row(color: palette.strainBlue, label: "Strain",
                    value: strainText)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .containerBackground(palette.background, for: .widget)
    }

    private var strainText: String {
        guard let strain = entry.strain else { return "–" }
        if let target = entry.strainTarget {
            return String(format: "%.1f / %.1f", strain, target)
        }
        return String(format: "%.1f", strain)
    }

    private func row(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(palette.textPrimary)
        }
    }
}

struct PulseOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseOverview", provider: PulseProvider()) { entry in
            OverviewWidgetView(entry: entry)
        }
        .configurationDisplayName(widgetIsGerman ? "Tages-Übersicht" : "Daily overview")
        .description(widgetIsGerman ? "Recovery, Schlaf und Strain (relativ zum Tagesziel) auf einen Blick." : "Recovery, sleep and strain (relative to daily target) at a glance.")
        .supportedFamilies([.systemMedium])
    }
}

// MARK: - Bundle

@main
struct PulseWidgets: WidgetBundle {
    var body: some Widget {
        PulseRecoveryWidget()
        PulseOverviewWidget()
    }
}
