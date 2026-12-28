import SwiftUI
import UIKit

/// Gewählter Zeitpunkt. Als eigenes Objekt, damit beim Scrubben nur
/// Markierung, Zahl und Strich neu gezeichnet werden.
@MainActor
@Observable
final class TrackSelection {
    var pick: TrackPick?
    var isScrubbing = false
    /// Zählt hoch, wenn die Karte zur gewählten Stelle fliegen soll.
    private(set) var flyRequest = 0
    @ObservationIgnored private var release: Task<Void, Never>?

    func select(_ pick: TrackPick?) {
        release?.cancel()
        isScrubbing = false
        self.pick = pick
    }

    func fly(to pick: TrackPick) {
        select(pick)
        flyRequest += 1
    }

    func scrub(to pick: TrackPick) {
        release?.cancel()
        isScrubbing = true
        self.pick = pick
    }

    /// Der Wert bleibt kurz stehen, dann kommt die Übersicht zurück.
    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.smooth(duration: 0.35)) { self.pick = nil }
        }
    }
}

/// Karte des Tages: wo ich war, gefärbt nach Puls oder Tempo.
struct TrackMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("trackMap.metric") private var metric = TrackMetric.pulse

    /// nil = heute, auch nach Mitternacht.
    @State private var pickedDay: String?
    @State private var span = TrackSpan.day
    @State private var scene: TrackScene?
    @State private var range: ClosedRange<String>?
    @State private var selection = TrackSelection()
    @State private var cardHeight: CGFloat = 0
    @State private var hasMoved = false
    @State private var fitRequest = 0
    @State private var showsCalendar = false

    private let capsuleHeight: CGFloat = 44
    private var tracker: LocationTracker { LocationTracker.shared }
    private var day: String { pickedDay ?? DayKey.today() }

    private struct LoadKey: Equatable {
        var frameKey: String
        var revision: Int
        var lastSyncAt: Date?
        var isActive: Bool
    }

    private var frameKey: String { "\(day)/\(span.rawValue)/\(model.demoMode)" }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                TrackMapLayer(
                    scene: scene,
                    metric: metric,
                    selection: selection,
                    obscured: UIEdgeInsets(
                        top: geometry.safeAreaInsets.top + capsuleHeight + 8,
                        left: 0,
                        bottom: geometry.safeAreaInsets.bottom + cardHeight + 8,
                        right: 0
                    ),
                    showsUser: showsUser,
                    fitRequest: fitRequest,
                    reduceMotion: reduceMotion,
                    onMoveChange: { hasMoved = $0 }
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    dayCapsule
                    Spacer(minLength: 0)
                    recenterButton
                    card
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: hasMoved)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .sheet(isPresented: $showsCalendar) {
            TrackDaySheet(day: day, range: range, span: $span) { go(to: $0) }
        }
        .sensoryFeedback(.selection, trigger: metric)
        .sensoryFeedback(.selection, trigger: frameKey)
        .sensoryFeedback(.impact(weight: .light), trigger: selection.flyRequest)
        .onChange(of: frameKey) {
            selection.select(nil)
            hasMoved = false
        }
        .task(id: LoadKey(
            frameKey: frameKey,
            revision: tracker.revision,
            lastSyncAt: model.lastSyncAt,
            isActive: scenePhase != .background
        )) {
            await load()
        }
    }

    // MARK: - Laden

    private func load() async {
        guard scenePhase != .background else { return }
        let frameKey = self.frameKey
        let keys = span.keys(endingAt: day)
        range = model.trackRange
        // Wie in trackDays: echte Wege nie mit Demo-Puls.
        let recorded = Set(model.demoMode ? tracker.store.dayKeys : [])
        let heartRate = keys.flatMap { key -> [HRSample] in
            let samples = recorded.contains(key) ? [] : model.record(for: key)?.hrSamples ?? []
            return samples.isEmpty ? tracker.store.pulse(for: key) : samples
        }
        let days = await model.trackDays(for: keys)
        guard !Task.isCancelled else { return }
        let isDay = span == .day
        let built = await Task.detached(priority: .userInitiated) {
            TrackScene(
                frameKey: frameKey,
                days: days,
                isSingleDay: isDay,
                heartRate: heartRate
            )
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { scene = built }
    }

    /// Szene des gewählten Zeitraums; nil, solange noch eine ältere zu sehen ist.
    private var currentScene: TrackScene? {
        scene?.frameKey == frameKey ? scene : nil
    }

    // MARK: - Tageswahl

    private func go(to key: String) {
        let today = DayKey.today()
        pickedDay = key >= today ? nil : key
    }

    private var canGoBack: Bool {
        guard let range else { return false }
        return DayKey.addDays(day, 1 - span.rawValue) > range.lowerBound
    }

    private var canGoForward: Bool { day < DayKey.today() }

    private var title: String {
        switch span {
        case .day:
            return Fmt.dayTitle(day)
        case .week, .month:
            if pickedDay == nil {
                return model.loc("\(span.rawValue) Tage", "\(span.rawValue) days")
            }
            let first = DayKey.addDays(day, 1 - span.rawValue)
            return "\(Fmt.dayShort(first)) – \(Fmt.dayShort(day))"
        }
    }

    private var dayCapsule: some View {
        HStack(spacing: 0) {
            chevron("chevron.left", label: model.loc("Zurück", "Previous"), isEnabled: canGoBack) {
                go(to: max(DayKey.addDays(day, -span.rawValue), range?.lowerBound ?? day))
            }
            Button {
                showsCalendar = true
            } label: {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                    .frame(minWidth: 84)
                    .frame(height: capsuleHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(model.loc("Öffnet den Kalender", "Opens the calendar"))
            chevron("chevron.right", label: model.loc("Weiter", "Next"), isEnabled: canGoForward) {
                go(to: DayKey.addDays(day, span.rawValue))
            }
        }
        .trackGlass(in: Capsule())
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: title)
    }

    private func chevron(
        _ symbol: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary.opacity(isEnabled ? 1 : 0.28))
                .frame(width: capsuleHeight, height: capsuleHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    // MARK: - Unten

    /// Nur da, wenn der Weg aus dem Bild geschoben wurde.
    @ViewBuilder
    private var recenterButton: some View {
        if hasMoved, let currentScene, !currentScene.isEmpty {
            HStack {
                Spacer()
                Button {
                    selection.select(nil)
                    hasMoved = false
                    fitRequest += 1
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .trackGlass(in: Circle())
                .accessibilityLabel(model.loc("Ganzen Weg zeigen", "Show whole path"))
            }
            .padding(.bottom, 12)
            .transition(.opacity)
        }
    }

    private var card: some View {
        TrackCard(
            scene: currentScene ?? scene,
            isCurrent: currentScene != nil,
            metric: $metric,
            selection: selection,
            notice: notice,
            showsDemo: model.demoMode && currentScene?.isEmpty == false,
            onFly: { pick in
                hasMoved = true
                selection.fly(to: pick)
            },
            onAction: perform
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { cardHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in cardHeight = height }
            }
        )
    }

    // MARK: - Zustände

    private var showsUser: Bool {
        guard tracker.isEnabled else { return false }
        switch tracker.status {
        case .recording, .whenInUseOnly, .reducedAccuracy: return true
        case .off, .needsPermission, .denied: return false
        }
    }

    /// Höchstens ein Hinweis zur Zeit. Fehlt der Weg, ersetzt er den Inhalt.
    private var notice: TrackNotice? {
        guard let currentScene else { return nil }
        let includesToday = day == DayKey.today()
        let isEmpty = currentScene.isEmpty

        if isEmpty, !includesToday {
            return TrackNotice(text: span == .day
                ? model.loc("Für diesen Tag gibt es keinen Weg.", "No path for this day.")
                : model.loc("In diesem Zeitraum gibt es keinen Weg.", "No path in this period."))
        }
        if includesToday, !model.demoMode || isEmpty, let problem = trackingProblem {
            return problem
        }
        if isEmpty {
            return TrackNotice(text: model.loc(
                "Die Aufzeichnung läuft. Dein Weg erscheint, sobald du losgehst.",
                "Recording is on. Your path appears once you start moving."
            ))
        }
        // Bei beiden Farben zeigen: sonst ändert sich beim Umschalten die Panelhöhe.
        if currentScene.averagePulse == nil {
            return TrackNotice(text: model.loc(
                "Der Puls kommt mit dem nächsten Google-Health-Sync.",
                "Heart rate arrives with the next Google Health sync."
            ))
        }
        return nil
    }

    private var trackingProblem: TrackNotice? {
        switch tracker.status {
        case .recording:
            return nil
        case .off:
            return TrackNotice(
                text: model.loc(
                    "Pulse zeichnet auf, wo du unterwegs bist. Alles bleibt auf diesem iPhone.",
                    "Pulse records where you go. Everything stays on this iPhone."
                ),
                button: model.loc("Aufzeichnung einschalten", "Turn on recording"),
                action: .enable
            )
        case .needsPermission:
            return TrackNotice(
                text: model.loc(
                    "Für die Karte braucht Pulse deinen Standort.",
                    "Pulse needs your location for the map."
                ),
                button: model.loc("Standort erlauben", "Allow location"),
                action: .enable
            )
        case .denied:
            return TrackNotice(
                text: model.loc("Pulse darf deinen Standort nicht sehen.", "Pulse can\u{2019}t access your location."),
                button: model.loc("Einstellungen öffnen", "Open Settings"),
                action: .settings
            )
        case .whenInUseOnly:
            return TrackNotice(
                text: model.loc(
                    "Für den ganzen Tag braucht Pulse den Standortzugriff „Immer“.",
                    "To record all day, Pulse needs location access set to \u{201C}Always\u{201D}."
                ),
                button: model.loc("Einstellungen öffnen", "Open Settings"),
                action: .settings
            )
        case .reducedAccuracy:
            return TrackNotice(
                text: model.loc(
                    "Schalte „Genauer Standort“ ein, damit dein Weg stimmt.",
                    "Turn on Precise Location so your path is accurate."
                ),
                button: model.loc("Einstellungen öffnen", "Open Settings"),
                action: .settings
            )
        }
    }

    private func perform(_ action: TrackNotice.Action) {
        switch action {
        case .enable:
            tracker.enable()
        case .settings:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}

/// Liest die Auswahl selbst, damit Scrubben nicht den ganzen Tab neu berechnet.
private struct TrackMapLayer: View {
    @Environment(\.colorScheme) private var colorScheme
    let scene: TrackScene?
    let metric: TrackMetric
    let selection: TrackSelection
    let obscured: UIEdgeInsets
    let showsUser: Bool
    let fitRequest: Int
    let reduceMotion: Bool
    let onMoveChange: (Bool) -> Void

    var body: some View {
        TrackMapCanvas(
            scene: scene,
            metric: metric,
            isDark: colorScheme == .dark,
            pick: selection.pick,
            isScrubbing: selection.isScrubbing,
            obscured: obscured,
            showsUser: showsUser,
            fitRequest: fitRequest,
            flyRequest: selection.flyRequest,
            reduceMotion: reduceMotion,
            onTap: { pick in
                withAnimation(.smooth(duration: 0.25)) { selection.select(pick) }
            },
            onMoveChange: onMoveChange
        )
    }
}

// MARK: - Kalender

/// Tag und Zeitraum an einer Stelle: die Karte selbst bleibt frei davon.
private struct TrackDaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: String
    let range: ClosedRange<String>?
    @Binding var span: TrackSpan
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker(model.loc("Zeitraum", "Period"), selection: $span) {
                    Text(model.loc("Tag", "Day")).tag(TrackSpan.day)
                    Text(model.loc("7 Tage", "7 days")).tag(TrackSpan.week)
                    Text(model.loc("30 Tage", "30 days")).tag(TrackSpan.month)
                }
                .pickerStyle(.segmented)

                DatePicker(
                    model.loc("Tag", "Day"),
                    selection: Binding(
                        get: { DayKey.date(from: day) ?? Date() },
                        set: { date in
                            onSelect(DayKey.string(from: date))
                            dismiss()
                        }
                    ),
                    in: bounds,
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.locale, Locale(identifier: model.language.localeIdentifier))
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .tint(Theme.teal)
        .presentationDetents([.height(480), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.panel)
    }

    private var bounds: ClosedRange<Date> {
        let today = Date()
        guard let range, let first = DayKey.date(from: range.lowerBound), first < today else {
            return (DayKey.date(from: DayKey.today()) ?? today)...today
        }
        return first...today
    }
}
