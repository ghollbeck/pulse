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
    var selection: Double?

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

    init(span: Double, end: Double? = nil, bounds: ClosedRange<Double>, spans: ClosedRange<Double> = 2 * ChartMath.hour...800 * ChartMath.day) {
        let start = ChartWindow(start: (end ?? bounds.upperBound) - span, span: span).clamped(to: bounds)
        window = start
        settledWindow = start
        lastLevel = ChartLevel.nearest(to: span)
        self.bounds = bounds
        self.spans = spans
    }

    /// Von `daysBack` Tagen vor heute bis heute um Mitternacht.
    convenience init(days: Double, firstKey: String?) {
        self.init(span: days * ChartMath.day, bounds: Self.bounds(from: firstKey))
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
        let now = Date().timeIntervalSinceReferenceDate
        // Stunden enden jetzt, Tage und mehr um Mitternacht.
        let latest = level == .halfDay || level == .day ? now : bounds.upperBound
        let next: ChartWindow
        if let selection, selection >= window.start, selection <= window.end {
            next = ChartWindow(start: selection - level.span / 2, span: level.span)
        } else if window.end >= now - window.span * 0.05 {
            next = ChartWindow(start: latest - level.span, span: level.span)
        } else {
            next = ChartWindow(start: window.start + (window.span - level.span) / 2, span: level.span)
        }
        move(to: next)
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

    /// Springt zum gewählten Tag. Bis zu anderthalb Tagen Breite zeigt es genau
    /// diesen Tag, darüber bleibt der Zoom und der Tag liegt am rechten Rand.
    func follow(_ day: DateInterval) {
        selection = nil
        let end = day.end.timeIntervalSinceReferenceDate
        let span = window.span < 1.5 * ChartMath.day ? day.duration : window.span
        move(to: ChartWindow(start: end - span, span: span))
    }

    func zoom(by factor: Double, anchor: Double = 0.5) {
        move(to: window.zoomed(by: factor, anchor: anchor, spans: spans))
    }

    // MARK: Finger

    func beginGesture() {
        motion = .finger
        haptics.prepare()
    }

    func pan(by seconds: Double) {
        var next = window
        next.start += seconds * (isOutside(next) ? 0.35 : 1)
        window = next
        wake()
    }

    func pinch(by factor: Double, anchor: Double, shift: Double) {
        var next = window.zoomed(by: factor, anchor: anchor, spans: spans)
        next.start += shift * (isOutside(next) ? 0.35 : 1)
        window = next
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
