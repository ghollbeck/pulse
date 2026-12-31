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

/// Wo ich war, gefärbt nach einer Messgröße: ein Tag, oder alle Wege einer Woche,
/// eines Monats oder eines Jahres übereinander.
struct TrackMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("trackMap.metric") private var chosenMetric = TrackMetric.pulse
    @AppStorage(TrackRouteStyle.storageKey) private var style = TrackRouteStyle.smooth

    /// nil = heute, auch nach Mitternacht.
    @State private var pickedDay: String?
    @State private var period = TrackPeriod.day
    @State private var scene: TrackScene?
    /// Tage, für die es überhaupt Wege gibt.
    @State private var recorded: ClosedRange<String>?
    @State private var showsProgress = false
    @State private var headerHeight: CGFloat = 0
    @State private var selection = TrackSelection()
    @State private var cardHeight: CGFloat = 0
    @State private var hasMoved = false
    @State private var fitRequest = 0
    @State private var showsCalendar = false

    private let controlHeight: CGFloat = 44
    private var tracker: LocationTracker { LocationTracker.shared }
    private var day: String { pickedDay ?? DayKey.today() }
    private var range: ClosedRange<String> { period.range(containing: day) }
    private var includesToday: Bool { range.contains(DayKey.today()) }

    /// Häufigkeit und Tageswerte gibt es nur im Überblick. Am einzelnen Tag zeigt
    /// die Karte Puls, die Wahl bleibt für den nächsten Überblick gemerkt.
    private var metric: TrackMetric {
        TrackMetric.available(in: period).contains(chosenMetric) ? chosenMetric : .pulse
    }

    private var metricBinding: Binding<TrackMetric> {
        Binding(get: { metric }, set: { chosenMetric = $0 })
    }

    private struct LoadKey: Equatable {
        var frameKey: String
        var revision: Int
        var pastRevision: Int
        var hasTracks: Bool
        var lastSyncAt: Date?
        var isActive: Bool
        var maxHR: Double
    }

    private var frameKey: String { "\(range.lowerBound)/\(period.rawValue)/\(model.demoMode)" }

    private var loadKey: LoadKey {
        let revision = tracker.revision
        return LoadKey(
            frameKey: frameKey,
            // Während der Aufzeichnung zählt das alle 15 s hoch. Vergangene Zeiträume
            // ändern sich nicht, Monat und Jahr genügt es alle paar Minuten.
            revision: !includesToday ? 0 : (period == .month || period == .year ? revision / 10 : revision),
            pastRevision: tracker.pastRevision,
            hasTracks: model.trackRange != nil,
            lastSyncAt: model.lastSyncAt,
            isActive: scenePhase != .background,
            maxHR: model.strainConfig.maxHR
        )
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                TrackMapLayer(
                    scene: scene,
                    metric: metric,
                    style: style,
                    selection: selection,
                    obscured: UIEdgeInsets(
                        top: geometry.safeAreaInsets.top + headerHeight + 8,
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
                    header
                    Spacer(minLength: 0)
                    mapStatus
                    card
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: hasMoved)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isLoading)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .sheet(isPresented: $showsCalendar) {
            TrackDaySheet(day: day, range: recorded) { go(to: $0) }
        }
        .sensoryFeedback(.selection, trigger: metric)
        .sensoryFeedback(.selection, trigger: frameKey)
        .sensoryFeedback(.impact(weight: .light), trigger: selection.flyRequest)
        .onChange(of: frameKey) {
            selection.select(nil)
            hasMoved = false
        }
        .task(id: loadKey) { await load() }
        .task(id: frameKey) {
            // Kurzes Laden bleibt unsichtbar, sonst flackert es bei jedem Schritt.
            showsProgress = false
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { showsProgress = true }
        }
    }

    // MARK: - Laden

    private func load() async {
        guard scenePhase != .background else { return }
        let frameKey = self.frameKey
        let period = self.period
        let range = self.range
        recorded = model.trackRange
        let load = await model.loadTracks(in: range, isOverview: period != .day)
        guard !Task.isCancelled,
              let built = await TrackScene.build(frameKey: frameKey, period: period, range: range, load: load),
              !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { scene = built }
    }

    private var isLoading: Bool { showsProgress && currentScene == nil }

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
        guard let recorded else { return false }
        return range.lowerBound > recorded.lowerBound
    }

    private var canGoForward: Bool { range.upperBound < DayKey.today() }

    private var title: String { TrackText.title(period, range) }

    /// Zeitraum und Blättern in einem schwebenden Element.
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                chevron("chevron.left", label: model.loc("Zurück", "Previous"), isEnabled: canGoBack) {
                    go(to: max(period.shifted(day, by: -1), recorded?.lowerBound ?? day))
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
                        .frame(maxWidth: .infinity)
                        .frame(height: controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(model.loc("Öffnet den Kalender", "Opens the calendar"))
                chevron("chevron.right", label: model.loc("Weiter", "Next"), isEnabled: canGoForward) {
                    go(to: period.shifted(day, by: 1))
                }
            }
            TrackPeriodSwitch(period: $period)
                .padding([.horizontal, .bottom], 5)
        }
        .frame(maxWidth: 340)
        .trackGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: title)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { headerHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in headerHeight = height }
            }
        )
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
                .frame(width: controlHeight, height: controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    // MARK: - Unten

    /// Über dem Panel: Ladeanzeige, und zurück zum ganzen Weg, wenn er aus dem Bild ist.
    @ViewBuilder
    private var mapStatus: some View {
        let canRecenter = hasMoved && currentScene?.isEmpty == false
        if isLoading || canRecenter {
            HStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textPrimary)
                        .frame(width: controlHeight, height: controlHeight)
                        .trackGlass(in: Circle())
                        .accessibilityLabel(model.loc("Wege werden geladen", "Loading paths"))
                        .transition(.opacity)
                }
                Spacer()
                if canRecenter { recenterButton.transition(.opacity) }
            }
            .padding(.bottom, 12)
            .transition(.opacity)
        }
    }

    private var recenterButton: some View {
        Button {
            selection.select(nil)
            hasMoved = false
            fitRequest += 1
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: controlHeight, height: controlHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .trackGlass(in: Circle())
        .accessibilityLabel(model.loc("Ganzen Weg zeigen", "Show whole path"))
    }

    private var card: some View {
        TrackCard(
            scene: currentScene ?? scene,
            isCurrent: currentScene != nil,
            period: period,
            metric: metricBinding,
            style: style,
            selection: selection,
            notice: notice,
            showsDemo: model.demoMode && currentScene?.isEmpty == false,
            onFly: { pick in
                hasMoved = true
                selection.fly(to: pick)
            },
            onOpen: { key in
                // Aus dem Jahr in den Monat, aus Woche und Monat in den Tag.
                let next: TrackPeriod = period == .year ? .month : .day
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { period = next }
                go(to: key)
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
        let isEmpty = currentScene.isEmpty

        if isEmpty, !includesToday {
            return TrackNotice(text: period == .day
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
        return metricNotice(currentScene)
    }

    /// Sagt offen, wenn die gewählte Größe für diese Wege (teilweise) fehlt.
    private func metricNotice(_ scene: TrackScene) -> TrackNotice? {
        let isMissing = scene.scales[metric] == nil
        switch metric {
        case .elevation, .slope:
            if isMissing {
                return TrackNotice(text: model.loc(
                    "Für diese Wege wurde keine Höhe aufgezeichnet. Neue Wege speichern sie mit.",
                    "Elevation wasn\u{2019}t recorded for these paths. New paths include it."
                ))
            }
            let known = scene.daysWithAltitude, all = scene.daysWithPaths
            if known < all {
                return TrackNotice(text: model.loc(
                    "Höhe gibt es für \(known) von \(all) Tagen. Die übrigen Wege bleiben grau.",
                    "Elevation is available for \(known) of \(all) days. The other paths stay grey."
                ))
            }
        case .pulse, .zone, .effort:
            if scene.averagePulse == nil {
                return TrackNotice(text: includesToday
                    ? model.loc("Der Puls kommt mit dem nächsten Google-Health-Sync.",
                                "Heart rate arrives with the next Google Health sync.")
                    : model.loc("Für diese Wege gibt es keinen Puls.", "No heart rate for these paths."))
            }
            if isMissing {
                return TrackNotice(text: model.loc(
                    "Aufwand gibt es nur zu Fuß und mit Puls.", "Effort needs walking or running with heart rate."
                ))
            }
        case .pace:
            if isMissing {
                return TrackNotice(text: model.loc("Tempo gibt es nur zu Fuß.", "Pace is only available on foot."))
            }
        case .stress, .bodyBattery:
            if isMissing {
                return TrackNotice(text: model.loc(
                    "Stress und Energiereserve gibt es nur für Tage mit Minutenpuls, also die letzten Wochen.",
                    "Stress and Energy Reserve need heart rate by the minute, so only recent weeks have them."
                ))
            }
        case .recovery, .sleep, .readiness, .sleepScore:
            if isMissing {
                return TrackNotice(text: model.loc(
                    "Für diese Tage fehlen die Werte aus der Nacht.", "Overnight values are missing for these days."
                ))
            }
        case .speed, .time, .frequency:
            break
        }
        return TrackText.explanation(metric).map { TrackNotice(text: $0) }
    }

    private var trackingProblem: TrackNotice? {
        switch tracker.status {
        case .recording:
            return nil
        case .off:
            return TrackNotice(
                text: model.loc(
                    "Pulse zeichnet auf, wo du unterwegs bist. Alles bleibt auf diesem iPhone, außer dein privates GitHub-Backup enthält Wege.",
                    "Pulse records where you go. Everything stays on this iPhone, unless your private GitHub backup includes routes."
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
    let style: TrackRouteStyle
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
            style: style,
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

// MARK: - Zeitraum

private struct TrackPeriodSwitch: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var period: TrackPeriod
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(TrackPeriod.allCases) { item in
                let isSelected = item == period
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { period = item }
                } label: {
                    Text(TrackText.name(item))
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Theme.textPrimary.opacity(0.13))
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        // Nach unten etwas mehr Fläche: 44 pt zum Tippen.
                        .contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.loc("Zeitraum", "Period"))
    }
}

// MARK: - Kalender

/// Springt zu einem Tag bzw. zu der Woche, dem Monat oder Jahr, in dem er liegt.
private struct TrackDaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: String
    let range: ClosedRange<String>?
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                DatePicker(
                    model.loc("Tag", "Day"),
                    selection: Binding(
                        get: { min(DayKey.date(from: day) ?? Date(), Date()) },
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
        .presentationDetents([.height(430), .large])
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
