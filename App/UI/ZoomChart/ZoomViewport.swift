import Observation
import QuartzCore
import UIKit

/// Senkrechte Skala eines Diagramms. Folgt den sichtbaren Werten weich, statt
/// beim Zoomen zu springen.
@MainActor
@Observable
final class ZoomScale {
    private(set) var lower: Double
    private(set) var upper: Double
    /// Einblendung beim ersten Erscheinen, 0…1.
    private(set) var reveal: Double = 0
    /// Zielbereich für ein Fenster; nil, wenn dort keine Werte liegen.
    @ObservationIgnored var target: ((ChartWindow) -> ClosedRange<Double>?)?
    @ObservationIgnored private var isPlaced = false

    init(_ range: ClosedRange<Double> = 0...1) {
        lower = range.lowerBound
        upper = range.upperBound
    }

    /// true, solange sich noch etwas bewegt.
    fileprivate func step(_ window: ChartWindow, dt: Double, instant: Bool) -> Bool {
        var moving = false
        if let goal = target?(window) {
            if instant || !isPlaced {
                if lower != goal.lowerBound { lower = goal.lowerBound }
                if upper != goal.upperBound { upper = goal.upperBound }
                isPlaced = true
            } else {
                let size = max(goal.upperBound - goal.lowerBound, 1e-6)
                if abs(goal.lowerBound - lower) + abs(goal.upperBound - upper) > size * 0.002 {
                    let blend = 1 - exp(-dt * 11)
                    lower += (goal.lowerBound - lower) * blend
                    upper += (goal.upperBound - upper) * blend
                    moving = true
                } else if lower != goal.lowerBound || upper != goal.upperBound {
                    lower = goal.lowerBound
                    upper = goal.upperBound
                }
            }
        }
        if reveal < 1 {
            reveal = instant ? 1 : min(1, reveal + dt / 0.8)
            moving = moving || reveal < 1
        }
        return moving
    }
}

/// Zeitfenster, das sich mehrere Diagramme teilen: Zoomt eines, zoomen alle.
/// Die Bewegung läuft über einen eigenen Bildtakt statt über SwiftUI-
/// Animationen, damit ein Finger sie jederzeit ohne Sprung abfangen kann.
@MainActor
@Observable
final class ZoomViewport {
    private(set) var window: ChartWindow
    /// Folgt `window` gedrosselt; für Texte, die nicht 120-mal pro Sekunde
    /// neu gesetzt werden müssen.
    private(set) var settledWindow: ChartWindow
    /// Ablesezeitpunkt.
    var selection: Double? {
        didSet { if selection != oldValue { onSelect?(selection) } }
    }

    @ObservationIgnored let rhythm: ChartRhythm
    /// Mitten der Nächte, für Kennzahlen, die nur nachts gemessen werden.
    @ObservationIgnored var nights: [Double] = []
    /// Meldet Bewegungen durch den Finger an verbundene Diagramme.
    @ObservationIgnored fileprivate var onDrive: ((ChartWindow) -> Void)?
    @ObservationIgnored fileprivate var onSelect: ((Double?) -> Void)?
    @ObservationIgnored private var isDriving = false

    @ObservationIgnored private(set) var bounds: ClosedRange<Double>
    @ObservationIgnored let spans: ClosedRange<Double>
    @ObservationIgnored private var motion = Motion.idle
    @ObservationIgnored private var scales: [ObjectIdentifier: WeakScale] = [:]
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored private var lastSettle: CFTimeInterval = 0
    @ObservationIgnored private var lastLevel: ChartLevel
    @ObservationIgnored private let haptics = UISelectionFeedbackGenerator()

    private struct WeakScale { weak var scale: ZoomScale? }

    private enum Motion {
        case idle
        case finger
        case spring(from: ChartWindow, to: ChartWindow, elapsed: Double)
        case glide(velocity: Double)
    }

    var level: ChartLevel { ChartLevel.nearest(to: settledWindow.span) }

    init(span: Double, end: Double? = nil, bounds: ClosedRange<Double>, spans: ClosedRange<Double> = 2 * ChartMath.hour...800 * ChartMath.day, rhythm: ChartRhythm = .intraday) {
        self.rhythm = rhythm
        let start = ChartWindow(start: (end ?? bounds.upperBound) - span, span: span).clamped(to: bounds)
        window = start
        settledWindow = start
        lastLevel = ChartLevel.nearest(to: span)
        self.bounds = bounds
        self.spans = spans
    }

    /// Von `daysBack` Tagen vor heute bis heute um Mitternacht.
    convenience init(days: Double, firstKey: String?, rhythm: ChartRhythm = .intraday) {
        self.init(span: days * ChartMath.day, bounds: Self.bounds(from: firstKey), rhythm: rhythm)
    }

    static func bounds(from firstKey: String?) -> ClosedRange<Double> {
        let today = DayKey.today()
        let end = (DayKey.date(from: DayKey.addDays(today, 1)) ?? Date()).timeIntervalSinceReferenceDate
        let first = firstKey.flatMap(DayKey.date(from:))?.timeIntervalSinceReferenceDate ?? end - 30 * ChartMath.day
        return min(first, end - 14 * ChartMath.day)...end
    }

    private var instant: Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: Skalen

    func attach(_ scale: ZoomScale) {
        scales[ObjectIdentifier(scale)] = WeakScale(scale: scale)
        wake()
    }

    func detach(_ scale: ZoomScale) {
        scales[ObjectIdentifier(scale)] = nil
    }

    func setBounds(_ next: ClosedRange<Double>) {
        guard next != bounds else { return }
        bounds = next
        if case .idle = motion { move(to: window) }
    }

    // MARK: Ziele

    func show(_ level: ChartLevel) {
        isDriving = false
        move(to: rhythm.window(for: goal(level), nights: nights))
    }

    /// Fenster einer Stufe: um den abgelesenen Zeitpunkt, sonst am aktuellen Rand.
    fileprivate func goal(_ level: ChartLevel) -> ChartWindow {
        let now = Date().timeIntervalSinceReferenceDate
        // Stunden enden jetzt, Tage und mehr um Mitternacht.
        let latest = level == .halfDay || level == .day ? now : bounds.upperBound
        if let selection, selection >= window.start, selection <= window.end {
            return ChartWindow(start: selection - level.span / 2, span: level.span)
        } else if window.end >= now - window.span * 0.05 {
            return ChartWindow(start: latest - level.span, span: level.span)
        } else {
            return ChartWindow(start: window.start + (window.span - level.span) / 2, span: level.span)
        }
    }

    /// Folgt einem verbundenen Diagramm, übersetzt in den eigenen Rhythmus.
    fileprivate func follow(_ other: ChartWindow, animated: Bool) {
        isDriving = false
        let next = rhythm.window(for: other, nights: nights).clamped(to: bounds)
        if animated || next.span != other.span && rhythm == .nightly {
            if case .spring(_, let goal, _) = motion, goal == next { return }
            if next != window { move(to: next) }
        } else {
            motion = .idle
            window = next
            wake()
        }
    }

    func move(to next: ChartWindow) {
        let span = Stats.clamp(next.span, spans.lowerBound, spans.upperBound)
        let anchored = ChartWindow(start: next.start + (next.span - span) / 2, span: span).clamped(to: bounds)
        if instant {
            motion = .idle
            window = anchored
        } else {
            motion = .spring(from: window, to: anchored, elapsed: 0)
        }
        wake()
    }

    /// Springt zum gewählten Tag: nah dran auf seine letzten 12 Stunden bzw.
    /// seine Nacht, sonst bleibt der Zoom und der Tag liegt am rechten Rand.
    func follow(_ day: DateInterval) {
        selection = nil
        let end = day.end.timeIntervalSinceReferenceDate
        guard window.span < 1.5 * ChartMath.day else {
            move(to: ChartWindow(start: end - window.span, span: window.span))
            return
        }
        let span = ChartLevel.halfDay.span
        // Die Nacht eines Tages liegt an seinem Anfang, der Rest endet spätestens jetzt.
        let start = rhythm == .nightly
            ? day.start.timeIntervalSinceReferenceDate - span / 4
            : min(end, Date().timeIntervalSinceReferenceDate) - span
        move(to: rhythm.window(for: ChartWindow(start: start, span: span), nights: nights))
    }

    func zoom(by factor: Double, anchor: Double = 0.5) {
        isDriving = true
        move(to: window.zoomed(by: factor, anchor: anchor, spans: spans))
    }

    // MARK: Finger

    func beginGesture() {
        motion = .finger
        isDriving = true
        haptics.prepare()
    }

    func pan(by seconds: Double) {
        var next = window
        next.start += seconds * (isOutside(next) ? 0.35 : 1)
        window = next
        onDrive?(next)
        wake()
    }

    func pinch(by factor: Double, anchor: Double, shift: Double) {
        var next = window.zoomed(by: factor, anchor: anchor, spans: spans)
        next.start += shift * (isOutside(next) ? 0.35 : 1)
        window = next
        onDrive?(next)
        wake()
    }

    /// Geschwindigkeit in Sekunden Diagrammzeit pro Sekunde.
    func endGesture(velocity: Double) {
        if isOutside(window) || instant || abs(velocity) < window.span * 0.08 {
            move(to: window)
        } else {
            motion = .glide(velocity: velocity)
            wake()
        }
    }

    private func isOutside(_ window: ChartWindow) -> Bool {
        window.clamped(to: bounds) != window
    }

    // MARK: Bildtakt

    private func wake() {
        guard link == nil else { return }
        let link = CADisplayLink(target: LinkProxy(self), selector: #selector(LinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        lastFrame = 0
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let dt = lastFrame == 0 ? 1.0 / 120 : min(0.05, link.timestamp - lastFrame)
        lastFrame = link.timestamp

        var moving = false
        let before = window
        switch motion {
        case .idle, .finger:
            break
        case .spring(let from, let to, let elapsed):
            let time = elapsed + dt
            let omega = 9.5
            // Kritisch gedämpfte Feder: weich hinein, ohne Überschwingen.
            let progress = 1 - (1 + omega * time) * exp(-omega * time)
            if progress > 0.9995 {
                window = to
                motion = .idle
            } else {
                window = ChartWindow.interpolate(from, to, progress)
                motion = .spring(from: from, to: to, elapsed: time)
                moving = true
            }
        case .glide(let velocity):
            let next = velocity * exp(-dt * 3.6)
            window.start += velocity * dt
            if isOutside(window) || abs(next) < window.span * 0.01 {
                move(to: window)
            } else {
                motion = .glide(velocity: next)
            }
            moving = true
        }

        if isDriving, window != before { onDrive?(window) }

        for (key, entry) in scales {
            guard let scale = entry.scale else {
                scales[key] = nil
                continue
            }
            if scale.step(window, dt: dt, instant: instant) { moving = true }
        }

        if !moving || link.timestamp - lastSettle > 0.1 {
            lastSettle = link.timestamp
            if settledWindow != window { settledWindow = window }
            let current = ChartLevel.nearest(to: window.span)
            if current != lastLevel {
                lastLevel = current
                if case .finger = motion { haptics.selectionChanged() }
            }
        }
        if !moving {
            link.invalidate()
            self.link = nil
        }
    }

    /// CADisplayLink hält sein Ziel stark; der Umweg vermeidet den Zyklus.
    private final class LinkProxy: NSObject {
        weak var owner: ZoomViewport?
        init(_ owner: ZoomViewport) { self.owner = owner }

        @objc func tick(_ link: CADisplayLink) {
            guard let owner else {
                link.invalidate()
                return
            }
            MainActor.assumeIsolated { owner.tick(link) }
        }
    }
}

/// Mehrere Diagramme auf einer Seite: Eine Auswahl und ein Finger bewegen alle,
/// aber jede Kennzahl bleibt dort, wo sie etwas zu zeigen hat.
@MainActor
final class ZoomGroup {
    let intraday: ZoomViewport
    let nightly: ZoomViewport
    let daily: ZoomViewport
    private var isMirroring = false

    private var all: [ZoomViewport] { [intraday, nightly, daily] }

    init(model: AppModel) {
        func make(_ rhythm: ChartRhythm) -> ZoomViewport {
            let viewport = ZoomViewport(days: 7, firstKey: model.availableKeys.first, rhythm: rhythm)
            viewport.nights = model.nightCenters
            return viewport
        }
        intraday = make(.intraday)
        nightly = make(.nightly)
        daily = make(.daily)
        for viewport in all {
            viewport.onDrive = { [weak self, weak viewport] window in
                self?.all.forEach { if $0 !== viewport { $0.follow(window, animated: false) } }
            }
            viewport.onSelect = { [weak self, weak viewport] time in self?.mirror(time, from: viewport) }
        }
    }

    func viewport(for metric: ChartMetric) -> ZoomViewport {
        switch metric.rhythm {
        case .intraday: return intraday
        case .nightly: return nightly
        case .daily: return daily
        }
    }

    func show(_ level: ChartLevel) {
        let goal = intraday.goal(level).clamped(to: intraday.bounds)
        all.forEach { $0.follow(goal, animated: true) }
    }

    func update(model: AppModel) {
        let bounds = ZoomViewport.bounds(from: model.availableKeys.first)
        for viewport in all {
            viewport.nights = model.nightCenters
            viewport.setBounds(bounds)
        }
    }

    private func mirror(_ time: Double?, from source: ZoomViewport?) {
        guard !isMirroring else { return }
        isMirroring = true
        defer { isMirroring = false }
        for viewport in all where viewport !== source {
            viewport.selection = time.flatMap { $0 >= viewport.window.start && $0 <= viewport.window.end ? $0 : nil }
        }
    }
}

extension AppModel {
    /// Mitten aller Hauptnächte, chronologisch.
    var nightCenters: [Double] {
        store.sortedKeys.compactMap { key in
            store.days[key]?.mainSleep.map { ($0.start.timeIntervalSinceReferenceDate + $0.end.timeIntervalSinceReferenceDate) / 2 }
        }
    }
}
