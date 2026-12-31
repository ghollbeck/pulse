import SwiftUI

extension EventImpact.Level {
    func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .calm: return de ? "Ruhig" : "Calm"
        case .raised: return de ? "Erhöht" : "Raised"
        case .high: return de ? "Deutlich erhöht" : "Clearly raised"
        }
    }

    var color: Color {
        switch self {
        case .calm: return Theme.green
        case .raised: return Theme.orange
        case .high: return Theme.red
        }
    }
}

// MARK: - Termin im Detail

struct EventDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let event: CalendarEvent
    @State private var viewport: ZoomViewport?

    var body: some View {
        let impact = CalendarModel.shared.impacts[event.id]
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.displayTitle(model))
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("\(Fmt.dayLong(DayKey.string(from: event.start))), \(Fmt.clock(event.start)) – \(Fmt.clock(event.end))")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }

                    SectionCard(model.loc("Dein Puls dabei", "Your heart rate")) {
                        if let impact {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(String(format: "%+.0f", impact.delta))
                                    .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(impact.level.color)
                                Text(model.loc("bpm gegenüber den Stunden rundherum", "bpm against the hours around it"))
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer(minLength: 0)
                                PillBadge(text: impact.level.label(model.language), color: impact.level.color)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                if let before = impact.before {
                                    StatCell(label: model.loc("15 min davor", "15 min before"), value: bpm(before))
                                }
                                StatCell(label: model.loc("Im Termin", "During"), value: bpm(impact.mean), color: impact.level.color)
                                StatCell(label: model.loc("Spitze", "Peak"), value: bpm(impact.peak))
                                StatCell(label: model.loc("Üblich", "Usual"), value: bpm(impact.baseline))
                            }
                        } else {
                            EmptyDataHint(text: model.loc(
                                "Kein Vergleich möglich: zu wenige Pulswerte, oder währenddessen lief Sport oder Schlaf.",
                                "No comparison possible: too few heart rate readings, or a workout or sleep overlapped."
                            ))
                        }
                        if let viewport {
                            MetricChart(metric: .heartRate, viewport: viewport, height: 180)
                        }
                    }

                    Text(model.loc(
                        "Ein höherer Puls kann Aufregung sein, aber auch Bewegung, Kaffee oder Wärme. Pulse sieht nur den Puls, nicht den Grund.",
                        "A higher heart rate can mean nerves, but also movement, coffee or warmth. Pulse only sees the heart rate, not the reason."
                    ))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                }
                .padding(16)
            }
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.loc("Fertig", "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard viewport == nil else { return }
            let margin = max(event.end.timeIntervalSince(event.start), 5400)
            let start = event.start.timeIntervalSinceReferenceDate - margin
            let end = event.end.timeIntervalSinceReferenceDate + margin
            viewport = ZoomViewport(span: end - start, end: end, bounds: ZoomViewport.bounds(from: model.availableKeys.first))
        }
    }

    private func bpm(_ value: Double) -> String { "\(Int(value.rounded()))" }
}

extension CalendarEvent {
    @MainActor
    func displayTitle(_ model: AppModel) -> String {
        title.isEmpty ? model.loc("Ohne Titel", "Untitled") : title
    }
}

/// Blendet Termine in allen Diagrammen ein und aus.
struct CalendarToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = CalendarModel.shared
        if calendar.hasEvents {
            Button {
                withAnimation(.snappy) { calendar.showsOnCharts.toggle() }
            } label: {
                Image(systemName: calendar.showsOnCharts ? "calendar.circle.fill" : "calendar.circle")
            }
            .accessibilityLabel(calendar.showsOnCharts
                ? model.loc("Termine ausblenden", "Hide events")
                : model.loc("Termine zeigen", "Show events"))
        }
    }
}

// MARK: - Karte „Termine und Puls"

/// Termine der letzten Wochen, nach Pulsanstieg sortiert.
struct EventImpactCard: View {
    @Environment(AppModel.self) private var model
    @State private var open: CalendarEvent?
    @State private var showsAll = false

    var body: some View {
        let calendar = CalendarModel.shared
        SectionCard(model.loc("Termine und Puls", "Events and heart rate")) {
            if calendar.hasEvents {
                let ranked = calendar.visibleEvents
                    .compactMap { event in calendar.impacts[event.id].map { (event: event, impact: $0) } }
                    .sorted { $0.impact.delta > $1.impact.delta }
                if ranked.isEmpty {
                    EmptyDataHint(text: calendar.isLoading
                        ? model.loc("Termine werden geladen …", "Loading events …")
                        : model.loc("Noch keine Termine mit genug Pulswerten.", "No events with enough heart rate readings yet."))
                } else {
                    VStack(spacing: 0) {
                        ForEach(ranked.prefix(showsAll ? 20 : 5), id: \.event.id) { row in
                            Button { open = row.event } label: { line(row.event, row.impact, top: ranked[0].impact.delta) }
                                .buttonStyle(.plain)
                        }
                    }
                    if ranked.count > 5 {
                        Button(showsAll ? model.loc("Weniger", "Show less") : model.loc("Mehr anzeigen", "Show more")) {
                            withAnimation(.snappy) { showsAll.toggle() }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    Text(model.loc(
                        "Puls im Termin gegenüber den Stunden rundherum, ohne Sport und Schlaf.",
                        "Heart rate during the event against the hours around it, without workouts and sleep."
                    ))
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.loc(
                        "Verbinde deinen Kalender und sieh in jedem Diagramm, bei welchem Termin dein Puls gestiegen ist.",
                        "Connect your calendar and see in every chart which event raised your heart rate."
                    ))
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    CalendarConnectButtons()
                }
            }
        }
        .sheet(item: $open) { EventDetailSheet(event: $0) }
    }

    private func line(_ event: CalendarEvent, _ impact: EventImpact, top: Double) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(event.displayTitle(model))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text("\(Fmt.dayShort(DayKey.string(from: event.start))), \(Fmt.clock(event.start))")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Capsule()
                .fill(impact.level.color.gradient)
                .frame(width: max(4, 72 * Stats.clamp(impact.delta / max(top, 1), 0, 1)), height: 6)
            Text(String(format: "%+.0f", impact.delta))
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(impact.level.color)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(model.loc("Öffnet den Termin", "Opens the event"))
    }
}

// MARK: - Verbinden

struct CalendarConnectButtons: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let calendar = CalendarModel.shared
        VStack(alignment: .leading, spacing: 10) {
            // Nur mit eigenem Google-Projekt; sonst genügt der iPhone-Kalender, der
            // dieselben Termine zeigt, ohne weitere Google-Rechte.
            if model.usesOwnGoogleProject {
                Button {
                    Task { await calendar.connectGoogle(clientID: model.clientID) }
                } label: {
                    Label(model.loc("Google Kalender verbinden", "Connect Google Calendar"), systemImage: "calendar.badge.plus")
                }
                .disabled(!model.oauthConfig.isValid)
            }
            Button {
                Task { await calendar.connectDevice() }
            } label: {
                Label(model.loc("Kalender dieses iPhones nutzen", "Use this iPhone\u{2019}s calendars"), systemImage: "iphone")
            }
            if let problem = calendar.problem {
                CalendarProblemView(problem: problem)
            }
        }
        .font(.subheadline.weight(.semibold))
        // Zwei Tasten in einer Formularzeile: ohne eigenen Stil löst ein Tipp beide aus.
        .buttonStyle(.borderless)
    }
}

struct CalendarProblemView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let problem: CalendarModel.Problem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.orange)
            switch problem {
            case .google(.apiDisabled):
                Button(model.loc("In Google Cloud einschalten", "Turn on in Google Cloud")) { openURL(Self.enableURL(clientID: model.clientID)) }
                    .font(.footnote.weight(.semibold))
            case .deviceDenied:
                Button(model.loc("iOS-Einstellungen öffnen", "Open iOS Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.footnote.weight(.semibold))
            default:
                EmptyView()
            }
        }
        .buttonStyle(.borderless)
    }

    private var text: String {
        switch problem {
        case .google(let error): return error.message(model.language)
        case .deviceDenied: return model.loc("Pulse darf deine iPhone-Kalender nicht lesen.", "Pulse isn\u{2019}t allowed to read your iPhone calendars.")
        case .other(let message): return message
        }
    }

    /// Die Projektnummer steht vorn in der Client-ID.
    static func enableURL(clientID: String) -> URL {
        let project = clientID.split(separator: "-").first.map(String.init) ?? ""
        let base = "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com"
        return URL(string: project.allSatisfy(\.isNumber) && !project.isEmpty ? "\(base)?project=\(project)" : base)!
    }
}

/// Abschnitt in den Einstellungen.
struct CalendarSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var calendar = CalendarModel.shared
        Section {
            if calendar.isConnected {
                LabeledContent(model.loc("Quelle", "Source"), value: calendar.source == .google ? model.loc("Google Kalender", "Google Calendar") : model.loc("iPhone-Kalender", "iPhone calendars"))
                Toggle(model.loc("In Diagrammen zeigen", "Show in charts"), isOn: $calendar.showsOnCharts)
                Toggle(model.loc("Coach darf Termine sehen", "Coach can see events"), isOn: $calendar.sharesWithCoach)
                if !calendar.calendars.isEmpty {
                    DisclosureGroup(model.loc("Kalender", "Calendars")) {
                        ForEach(calendar.calendars) { item in
                            Toggle(item.name, isOn: Binding(
                                get: { !calendar.hiddenCalendars.contains(item.id) },
                                set: { shown in
                                    calendar.setCalendar(item.id, visible: shown)
                                    if shown { Task { await calendar.refresh(clientID: model.clientID) } }
                                }
                            ))
                        }
                    }
                }
                if let problem = calendar.problem {
                    CalendarProblemView(problem: problem)
                    if problem == .google(.expired) || problem == .google(.missingPermission) {
                        Button(model.loc("Neu verbinden", "Reconnect")) {
                            Task { await calendar.connectGoogle(clientID: model.clientID) }
                        }
                    }
                }
                Button {
                    Task { await calendar.refresh(clientID: model.clientID) }
                } label: {
                    HStack {
                        Text(model.loc("Termine aktualisieren", "Refresh events"))
                        Spacer()
                        if calendar.isLoading {
                            ProgressView()
                        } else if let date = calendar.syncedAt {
                            Text(Fmt.relative(date)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .disabled(calendar.isLoading)
                Button(model.loc("Kalender trennen", "Disconnect calendar"), role: .destructive) { calendar.disconnect() }
            } else {
                CalendarConnectButtons()
            }
        } header: {
            Text(model.loc("Kalender", "Calendar"))
        } footer: {
            Text(model.loc(
                "Nur lesend. Titel und Zeiten bleiben auf diesem iPhone, außer du teilst sie mit dem Coach oder deinem privaten GitHub-Backup. Steht dein Google-Konto schon in den iOS-Einstellungen, zeigt der iPhone-Kalender dieselben Termine ohne wöchentliche Neuanmeldung.",
                "Read-only. Titles and times stay on this iPhone, unless you share them with the coach or your private GitHub backup. If your Google account is already in iOS Settings, the iPhone calendars show the same events without signing in again every week."
            ))
        }
    }
}
