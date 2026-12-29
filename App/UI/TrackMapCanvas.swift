import MapKit
import SwiftUI

/// Kartenfläche. Scrubben bewegt nur die Markierung, die Linien bleiben stehen.
struct TrackMapCanvas: UIViewRepresentable {
    let scene: TrackScene?
    let metric: TrackMetric
    let style: TrackRouteStyle
    let isDark: Bool
    let pick: TrackPick?
    let isScrubbing: Bool
    /// Fläche, die Kapsel und Panel verdecken.
    let obscured: UIEdgeInsets
    let showsUser: Bool
    /// Zählt hoch, wenn der ganze Weg wieder ins Bild soll.
    let fitRequest: Int
    /// Zählt hoch, wenn zur gewählten Stelle geflogen werden soll.
    let flyRequest: Int
    let reduceMotion: Bool
    let onTap: (TrackPick?) -> Void
    /// Ob der Ausschnitt vom ganzen Weg abweicht.
    let onMoveChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TrackMapHost {
        let host = TrackMapHost()
        context.coordinator.attach(to: host)
        return host
    }

    func updateUIView(_ host: TrackMapHost, context: Context) {
        context.coordinator.update(to: self)
    }

    static func dismantleUIView(_ host: TrackMapHost, coordinator: Coordinator) {
        coordinator.detach()
    }
}

/// Hülle, weil MKMapView nicht abgeleitet werden soll und der Ausschnitt erst
/// nach dem ersten Layout stimmt.
final class TrackMapHost: UIView {
    let map = MKMapView()
    var onLayout: (() -> Void)?
    private var laidOutSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(Theme.bg)
        addSubview(map)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        map.frame = bounds
        map.layoutIfNeeded()
        onLayout?()
    }
}

// MARK: - Overlays und Annotationen

/// Aussehen einer Linie, gemeinsam für einzelne und gebündelte Linien.
private struct TrackStroke {
    enum Cap { case round, butt }
    var width: CGFloat
    var alpha: CGFloat = 1
    var cap = Cap.round
}

private protocol TrackLayerOverlay: MKOverlay {
    /// Gleicher Schlüssel = gleiche Zeichnung, bei neuen Punkten wiederverwendbar.
    var key: AnyHashable? { get }
    var stroke: TrackStroke { get }
    var layer: TrackLayer? { get set }
}

/// Eine Linie, mit Farbverlauf oder ohne Messwert.
private final class TrackPolyline: MKPolyline, TrackLayerOverlay {
    struct Key: Hashable {
        var line: TrackLine
        var width: CGFloat
        var alpha: CGFloat
    }

    var key: AnyHashable?
    var stroke = TrackStroke(width: 5)
    weak var layer: TrackLayer?
    /// Leer = einfarbig.
    var colors: [UIColor] = []
    var locations: [CGFloat] = []
}

/// Alle Stücke einer Farbe als ein Overlay.
private final class TrackMultiPolyline: MKMultiPolyline, TrackLayerOverlay {
    struct Key: Hashable {
        var group: TrackGeometry.Group
        var width: CGFloat
        var alpha: CGFloat
    }

    var key: AnyHashable?
    var stroke = TrackStroke(width: 5)
    weak var layer: TrackLayer?
    var color = UIColor.gray
}

/// Alle Linien einer Szene und Messgröße, gemeinsam ein- und ausblendbar.
private final class TrackLayer: @unchecked Sendable {
    var overlays: [any TrackLayerOverlay] = []
    var opacity: CGFloat = 1
}

/// Was gerade gezeichnet ist oder werden soll.
private struct TrackDrawing: Equatable {
    var sceneID: UUID
    var frameKey: String
    var artwork: TrackArtwork.Key
    var isDark: Bool
}

/// Deckt die ganze Karte ab: entweder entfärbend oder abdunkelnd.
private final class TrackDim: MKPolygon {
    var desaturates = false
}

private final class TrackPlaceAnnotation: MKPointAnnotation {
    var place = TrackPlace(lat: 0, lon: 0, minutes: 0, values: [:])
}

private final class TrackMarkerAnnotation: MKPointAnnotation {}

/// Runder Punkt mit Ring in Kartenfarbe für einen Aufenthalt.
private final class TrackPlaceView: MKAnnotationView {
    func show(_ place: TrackPlace, color: UIColor, isDark: Bool) {
        // 9 pt für einen kurzen Halt, 18 pt ab etwa acht Stunden.
        let size = 9 + 9 * CGFloat(min(1, (place.minutes / 480).squareRoot()))
        bounds = CGRect(x: 0, y: 0, width: size + 4, height: size + 4)
        layer.cornerRadius = bounds.width / 2
        layer.borderWidth = 2
        layer.borderColor = UIColor(white: isDark ? 0.04 : 1, alpha: 1).cgColor
        backgroundColor = color
    }
}

/// Leuchtende Markierung der gewählten Stelle.
private final class TrackMarkerView: MKAnnotationView {
    private let halo = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private let ring = UIView(frame: CGRect(x: 12, y: 12, width: 20, height: 20))
    private let core = UIView(frame: CGRect(x: 4.5, y: 4.5, width: 11, height: 11))

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        halo.layer.cornerRadius = 22
        halo.alpha = 0.28
        ring.layer.cornerRadius = 10
        ring.backgroundColor = .white
        ring.layer.shadowColor = UIColor.black.cgColor
        ring.layer.shadowOpacity = 0.45
        ring.layer.shadowRadius = 6
        ring.layer.shadowOffset = CGSize(width: 0, height: 2)
        core.layer.cornerRadius = 5.5
        ring.addSubview(core)
        addSubview(halo)
        addSubview(ring)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ color: UIColor) {
        halo.backgroundColor = color
        core.backgroundColor = color
    }
}

// MARK: - Coordinator

extension TrackMapCanvas {
    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        private weak var host: TrackMapHost?
        private var current: TrackMapCanvas?

        private var isDark: Bool?
        /// Zuletzt angefordert bzw. auf der Karte.
        private var requested: TrackDrawing?
        private var installed: TrackDrawing?
        private var building: Task<Void, Never>?
        /// Zweierlogarithmus der Meter je Bildschirmpunkt.
        private var zoomLevel = 3
        /// `fit` probiert Ausschnitte aus, die nie zu sehen sind.
        private var isMeasuring = false
        private var placesKey: PlacesKey?
        private var dims: [TrackDim] = []
        private var layer: TrackLayer?
        private var fading: TrackLayer?
        private var fadeLink: CADisplayLink?
        private var fadeStart: CFTimeInterval = 0
        private var placeAnnotations: [TrackPlaceAnnotation] = []
        private var marker: TrackMarkerAnnotation?

        private var frameKey: String?
        private var obscured = UIEdgeInsets.zero
        private var fitRequest = 0
        private var flyRequest = 0
        private var userMoved = false
        private var isFollowingUser = false

        private struct PlacesKey: Equatable {
            var sceneID: UUID?
            var metric: TrackMetric
            var style: TrackRouteStyle
            var isDark: Bool
        }

        private var map: MKMapView? { host?.map }

        func attach(to host: TrackMapHost) {
            self.host = host
            host.onLayout = { [weak self] in self?.layoutChanged() }

            let map = host.map
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            configuration.pointOfInterestFilter = .excludingAll
            configuration.showsTraffic = false
            map.preferredConfiguration = configuration
            map.showsCompass = false
            map.showsScale = false
            map.isPitchEnabled = false
            map.isRotateEnabled = false
            map.insetsLayoutMarginsFromSafeArea = false
            map.delegate = self

            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(moved))
            for recognizer in [tap, pan, pinch] {
                recognizer.delegate = self
                recognizer.cancelsTouchesInView = false
                map.addGestureRecognizer(recognizer)
            }
        }

        func detach() {
            building?.cancel()
            fadeLink?.invalidate()
            fadeLink = nil
            map?.showsUserLocation = false
            map?.delegate = nil
        }

        func update(to new: TrackMapCanvas) {
            current = new
            guard let map else { return }

            if map.showsUserLocation != new.showsUser { map.showsUserLocation = new.showsUser }

            if isDark != new.isDark {
                isDark = new.isDark
                applyStyle(isDark: new.isDark)
            }
            let key = PlacesKey(sceneID: new.scene?.id, metric: new.metric, style: new.style, isDark: new.isDark)
            if key != placesKey {
                let isSameScene = placesKey?.sceneID == key.sceneID
                placesKey = key
                showPlaces(new.scene?.places ?? [], animated: isSameScene && !new.reduceMotion)
            }
            showMarker(new)
            // Erst der Ausschnitt: er bestimmt, wie fein die Linien sein müssen.
            updateCamera(new)
            refreshLines()
        }

        /// Kacheln und Dämpfung. Die Linien baut `refreshLines` in den passenden Farben neu.
        private func applyStyle(isDark: Bool) {
            guard let map else { return }
            map.overrideUserInterfaceStyle = isDark ? .dark : .light
            map.removeOverlays(dims)
            dims = []
            // Apples dunkle Karte ist nachtblau. Erst entfärben, damit sie zum
            // neutralen Grau der App passt, dann dämpfen, damit die Linie die
            // einzige Lichtquelle ist. Die helle Karte ist schon ruhig genug.
            guard isDark else { return }
            let world = MKMapRect.world
            let corners = [
                MKMapPoint(x: world.minX, y: world.minY), MKMapPoint(x: world.maxX, y: world.minY),
                MKMapPoint(x: world.maxX, y: world.maxY), MKMapPoint(x: world.minX, y: world.maxY),
            ]
            dims = [true, false].map { desaturates in
                let overlay = TrackDim(points: corners, count: corners.count)
                overlay.desaturates = desaturates
                return overlay
            }
            for (index, overlay) in dims.enumerated() {
                map.insertOverlay(overlay, at: index, level: .aboveRoads)
            }
        }

        // MARK: Linien

        private enum Transition {
            /// Andere Messgröße oder anderer Zeitraum: überblenden.
            case fade
            /// Neue Punkte während der Aufzeichnung: nur Geändertes tauschen.
            case live
            /// Dieselben Linien für eine andere Zoomstufe: unauffällig tauschen.
            case zoom
            case none
        }

        /// Baut die Linien abseits des Main Threads, falls sich etwas geändert hat.
        /// Eine ältere, noch laufende Berechnung wird abgebrochen.
        private func refreshLines() {
            guard let current, let scene = current.scene else { return }
            let wanted = TrackDrawing(
                sceneID: scene.id,
                frameKey: scene.frameKey,
                artwork: TrackArtwork.Key(
                    metric: current.metric,
                    style: current.style,
                    zoomLevel: scene.usesGradient(current.metric, current.style) ? nil : zoomLevel
                ),
                isDark: current.isDark
            )
            guard wanted != requested else { return }
            requested = wanted
            building?.cancel()
            building = Task.detached(priority: .userInitiated) { [weak self] in
                guard let artwork = scene.artwork(wanted.artwork) else { return }
                let layer = Self.makeLayer(artwork, scene: scene, metric: wanted.artwork.metric, isDark: wanted.isDark)
                guard !Task.isCancelled else { return }
                await self?.show(layer, for: wanted)
            }
        }

        private func show(_ layer: TrackLayer, for drawing: TrackDrawing) {
            guard drawing == requested else { return }
            let transition = transition(to: drawing)
            installed = drawing
            install(layer, transition)
        }

        private func transition(to new: TrackDrawing) -> Transition {
            guard let old = installed else { return current?.reduceMotion == true ? .none : .fade }
            if old.isDark != new.isDark { return .none }
            let isSameLook = old.artwork.metric == new.artwork.metric && old.artwork.style == new.artwork.style
            if isSameLook, old.frameKey == new.frameKey {
                return old.artwork == new.artwork ? .live : .zoom
            }
            return current?.reduceMotion == true ? .none : .fade
        }

        private func install(_ incoming: TrackLayer, _ transition: Transition) {
            guard let map else { return }
            finishFade()
            let outgoing = layer
            layer = incoming

            switch transition {
            case .fade:
                break
            case .live:
                guard let outgoing else { break }
                var reusable: [AnyHashable: any TrackLayerOverlay] = [:]
                for overlay in outgoing.overlays {
                    if let key = overlay.key { reusable[key] = overlay }
                }
                var added: [any TrackLayerOverlay] = []
                incoming.overlays = incoming.overlays.map { overlay in
                    guard let key = overlay.key, let old = reusable.removeValue(forKey: key) else {
                        added.append(overlay)
                        return overlay
                    }
                    old.layer = incoming
                    return old
                }
                let kept = Set(incoming.overlays.map { ObjectIdentifier($0) })
                map.addOverlays(added, level: .aboveRoads)
                map.removeOverlays(outgoing.overlays.filter { !kept.contains(ObjectIdentifier($0)) })
                return
            case .zoom:
                map.addOverlays(incoming.overlays, level: .aboveRoads)
                // Das Alte bleibt, bis das Neue sicher gezeichnet ist: sonst blitzt die Karte leer auf.
                let old = outgoing?.overlays ?? []
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak map] in map?.removeOverlays(old) }
                return
            case .none:
                map.addOverlays(incoming.overlays, level: .aboveRoads)
                if let outgoing { map.removeOverlays(outgoing.overlays) }
                return
            }

            guard outgoing != nil || !incoming.overlays.isEmpty else { return }
            incoming.opacity = 0.02
            fading = outgoing
            map.addOverlays(incoming.overlays, level: .aboveRoads)
            fadeStart = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(fadeStep))
            link.add(to: .main, forMode: .common)
            fadeLink = link
        }

        /// Erst erscheint das Neue, dann geht das Alte: so gibt es kein Loch.
        @objc private func fadeStep() {
            let progress = min(1, (CACurrentMediaTime() - fadeStart) / 0.45)
            guard progress < 1 else { return finishFade() }
            if let layer { setOpacity(max(0.02, Self.ease(min(1, progress * 1.6))), of: layer) }
            if let fading { setOpacity(1 - Self.ease(max(0, progress * 2 - 1)), of: fading) }
        }

        private func finishFade() {
            guard let link = fadeLink else { return }
            link.invalidate()
            fadeLink = nil
            if let layer { setOpacity(1, of: layer) }
            if let fading { map?.removeOverlays(fading.overlays) }
            fading = nil
        }

        private func setOpacity(_ opacity: Double, of layer: TrackLayer) {
            layer.opacity = CGFloat(opacity)
            for overlay in layer.overlays {
                map?.renderer(for: overlay)?.alpha = overlay.stroke.alpha * layer.opacity
            }
        }

        private static func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

        // MARK: Aufbau der Linien (abseits des Main Threads)

        private nonisolated static func makeLayer(
            _ artwork: TrackArtwork, scene: TrackScene, metric: TrackMetric, isDark: Bool
        ) -> TrackLayer {
            let layer = TrackLayer()
            layer.overlays = artwork.groups.isEmpty
                ? gradientOverlays(artwork.lines, metric: metric, isDark: isDark)
                : groupOverlays(artwork.groups, period: scene.period, metric: metric, isDark: isDark)
            for overlay in layer.overlays { overlay.layer = layer }
            return layer
        }

        /// Ein Tag mit durchgehendem Verlauf.
        private nonisolated static func gradientOverlays(
            _ lines: [TrackLine], metric: TrackMetric, isDark: Bool
        ) -> [any TrackLayerOverlay] {
            func polyline(_ line: TrackLine, _ stroke: TrackStroke) -> TrackPolyline {
                let coordinates = line.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                let polyline = TrackPolyline(coordinates: coordinates, count: coordinates.count)
                polyline.key = TrackPolyline.Key(line: line, width: stroke.width, alpha: stroke.alpha)
                polyline.stroke = stroke
                if line.isColored {
                    polyline.colors = line.points.map { TrackRamp.uiColor($0.level ?? 0, metric, isDark: isDark) }
                    polyline.locations = line.locations.map { CGFloat($0) }
                }
                return polyline
            }

            let walked = lines.filter { $0.isColored && !$0.isTransport }
            // Zwei Lagen, damit der Schein weich ausläuft.
            return walked.map { polyline($0, TrackStroke(width: 20, alpha: 0.09, cap: .butt)) }
                + walked.map { polyline($0, TrackStroke(width: 11, alpha: 0.2, cap: .butt)) }
                + lines.filter { !$0.isColored }.map {
                    polyline($0, TrackStroke(width: 2, alpha: $0.isTransport ? 0.55 : 0.8))
                }
                + lines.filter { $0.isColored && $0.isTransport }.map { polyline($0, TrackStroke(width: 2.5, alpha: 0.9)) }
                + walked.map { polyline($0, TrackStroke(width: 5)) }
        }

        /// Stufen und Überblick: ein Overlay je Farbe, hohe Werte oben.
        private nonisolated static func groupOverlays(
            _ groups: [TrackGeometry.Group], period: TrackPeriod, metric: TrackMetric, isDark: Bool
        ) -> [any TrackLayerOverlay] {
            // Je mehr Wege übereinander liegen, desto schmaler.
            let width: CGFloat, thin: CGFloat, faint: CGFloat
            switch period {
            case .day: (width, thin, faint) = (5, 2.5, 0.8)
            case .week: (width, thin, faint) = (4, 2.2, 0.65)
            case .month: (width, thin, faint) = (3.2, 1.8, 0.5)
            case .year: (width, thin, faint) = (2.6, 1.5, 0.4)
            }
            let lines = Dictionary(uniqueKeysWithValues: groups.map { group in
                (group.key, group.lines.map { line in
                    MKPolyline(
                        coordinates: line.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                        count: line.count
                    )
                })
            })
            func overlay(_ group: TrackGeometry.Group, _ stroke: TrackStroke) -> TrackMultiPolyline {
                let overlay = TrackMultiPolyline(lines[group.key] ?? [])
                overlay.key = TrackMultiPolyline.Key(group: group, width: stroke.width, alpha: stroke.alpha)
                overlay.stroke = stroke
                overlay.color = TrackRamp.uiColor(group.key.paint, metric, isDark: isDark)
                return overlay
            }
            func isBand(_ group: TrackGeometry.Group) -> Bool {
                if case .level = group.key.paint { return true } else { return false }
            }

            var below: [any TrackLayerOverlay] = []
            let walked = groups.filter { isBand($0) && !$0.key.isTransport }
            if period == .day || period == .week {
                below += walked.map { overlay($0, TrackStroke(width: width * 4, alpha: 0.09, cap: .butt)) }
                below += walked.map { overlay($0, TrackStroke(width: width * 2.2, alpha: 0.2, cap: .butt)) }
            } else if !walked.isEmpty {
                // Bei vielen Wegen verschmiert der Schein; ein Saum trennt sie von der Karte.
                let casing = TrackMultiPolyline(walked.flatMap { lines[$0.key] ?? [] })
                casing.stroke = TrackStroke(width: width + 2, alpha: 0.6)
                casing.color = TrackRamp.casing(isDark: isDark)
                below.append(casing)
            }
            let neutral = groups.filter { $0.key.paint == .neutral }
            let colored = groups.filter { $0.key.paint != .neutral }
            return neutral.map { overlay($0, TrackStroke(width: min(2, thin), alpha: faint)) } + below + colored.map { group in
                // Übergänge enden stumpf, sonst deckten ihre Kappen den Schnitt zu.
                overlay(group, TrackStroke(width: group.key.isTransport ? thin : width, cap: isBand(group) ? .round : .butt))
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let dim = overlay as? TrackDim {
                let renderer = MKPolygonRenderer(polygon: dim)
                if dim.desaturates {
                    // Grau hat keine Sättigung: übrig bleibt nur die Helligkeit der Karte.
                    renderer.fillColor = UIColor(white: 0.5, alpha: 1)
                    renderer.blendMode = .saturation
                } else {
                    renderer.fillColor = UIColor.black.withAlphaComponent(0.28)
                }
                return renderer
            }
            let renderer: MKOverlayPathRenderer
            if let bundle = overlay as? TrackMultiPolyline {
                renderer = MKMultiPolylineRenderer(multiPolyline: bundle)
                renderer.strokeColor = bundle.color
            } else if let line = overlay as? TrackPolyline, line.colors.isEmpty {
                renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = TrackRamp.neutral(isDark: isDark ?? true)
            } else if let line = overlay as? TrackPolyline {
                let gradient = MKGradientPolylineRenderer(polyline: line)
                gradient.setColors(line.colors, locations: line.locations)
                renderer = gradient
            } else {
                return MKOverlayRenderer(overlay: overlay)
            }
            guard let overlay = overlay as? any TrackLayerOverlay else { return renderer }
            renderer.lineWidth = overlay.stroke.width
            renderer.lineJoin = .round
            // Durchscheinende runde Enden gäben an jeder Nahtstelle einen hellen Fleck.
            renderer.lineCap = overlay.stroke.cap == .butt ? .butt : .round
            renderer.alpha = overlay.stroke.alpha * (overlay.layer?.opacity ?? 1)
            return renderer
        }

        /// Nach dem Zoomen die passende Genauigkeit nachladen.
        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard !isMeasuring, mapView.bounds.width > 0 else { return }
            setZoom(mapPointsPerPoint: mapView.visibleMapRect.width / mapView.bounds.width, latitude: mapView.centerCoordinate.latitude)
            refreshLines()
        }

        private func setZoom(mapPointsPerPoint: Double, latitude: Double) {
            let meters = mapPointsPerPoint / MKMapPointsPerMeterAtLatitude(latitude)
            guard meters.isFinite, meters > 0 else { return }
            zoomLevel = min(max(Int(log2(meters).rounded(.down)), -2), 13)
        }

        // MARK: Orte und Markierung

        private func showPlaces(_ places: [TrackPlace], animated: Bool) {
            guard let map else { return }
            if placeAnnotations.map(\.place) != places {
                map.removeAnnotations(placeAnnotations)
                placeAnnotations = places.map { place in
                    let annotation = TrackPlaceAnnotation()
                    annotation.place = place
                    annotation.coordinate = CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
                    return annotation
                }
                map.addAnnotations(placeAnnotations)
                return
            }
            UIView.animate(withDuration: animated ? 0.35 : 0) {
                for annotation in self.placeAnnotations {
                    (map.view(for: annotation) as? TrackPlaceView)?
                        .show(annotation.place, color: self.color(of: annotation.place), isDark: self.isDark ?? true)
                }
            }
        }

        private func color(of place: TrackPlace) -> UIColor {
            guard let current, let value = place.values[current.metric], let scale = current.scene?.scales[current.metric] else {
                return TrackRamp.neutral(isDark: isDark ?? true)
            }
            return TrackRamp.uiColor(scale.level(value, current.style), current.metric, isDark: isDark ?? true)
        }

        private func showMarker(_ new: TrackMapCanvas) {
            guard let map else { return }
            guard let sample = new.pick?.sample else {
                if let marker { map.removeAnnotation(marker) }
                marker = nil
                return
            }
            let coordinate = CLLocationCoordinate2D(latitude: sample.lat, longitude: sample.lon)
            if let marker {
                let old = marker.coordinate
                if old.latitude != coordinate.latitude || old.longitude != coordinate.longitude {
                    if new.isScrubbing || new.reduceMotion {
                        marker.coordinate = coordinate
                    } else {
                        UIView.animate(withDuration: 0.3) { marker.coordinate = coordinate }
                    }
                }
                (map.view(for: marker) as? TrackMarkerView)?.show(markerColor(new))
            } else {
                let marker = TrackMarkerAnnotation()
                marker.coordinate = coordinate
                self.marker = marker
                map.addAnnotation(marker)
            }
        }

        private func markerColor(_ canvas: TrackMapCanvas) -> UIColor {
            guard let pick = canvas.pick, let value = canvas.scene?.value(of: pick, canvas.metric),
                  let scale = canvas.scene?.scales[canvas.metric] else { return TrackRamp.neutral(isDark: canvas.isDark) }
            return TrackRamp.uiColor(scale.level(value, canvas.style), canvas.metric, isDark: canvas.isDark)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let annotation = annotation as? TrackPlaceAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "place") as? TrackPlaceView
                    ?? TrackPlaceView(annotation: annotation, reuseIdentifier: "place")
                view.annotation = annotation
                view.isEnabled = false
                view.displayPriority = .required
                view.zPriority = .min
                view.show(annotation.place, color: color(of: annotation.place), isDark: current?.isDark ?? true)
                return view
            }
            if let annotation = annotation as? TrackMarkerAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "marker") as? TrackMarkerView
                    ?? TrackMarkerView(annotation: annotation, reuseIdentifier: "marker")
                view.annotation = annotation
                view.isEnabled = false
                view.displayPriority = .required
                view.zPriority = .max
                if let current { view.show(markerColor(current)) }
                return view
            }
            return nil // Standardpunkt für den eigenen Standort
        }

        // MARK: Kamera

        private func layoutChanged() {
            guard let current else { return }
            // Erst mit echter Größe lässt sich der Ausschnitt berechnen.
            frameKey = nil
            updateCamera(current)
            refreshLines()
        }

        private func updateCamera(_ new: TrackMapCanvas) {
            guard let host, host.bounds.width > 0, host.bounds.height > 0 else { return }
            let map = host.map

            let obscuredChanged = obscured != new.obscured
            if obscuredChanged {
                obscured = new.obscured
                // Hält Apple-Logo und „Rechtliches“ über dem Panel sichtbar.
                map.layoutMargins = UIEdgeInsets(
                    top: new.obscured.top, left: 20, bottom: new.obscured.bottom + 4, right: 20
                )
            }

            if let scene = new.scene, let bounds = scene.bounds {
                if isFollowingUser {
                    isFollowingUser = false
                    map.setUserTrackingMode(.none, animated: false)
                }
                let isNew = frameKey != scene.frameKey
                if isNew || fitRequest != new.fitRequest || (obscuredChanged && !userMoved) {
                    let isFirst = frameKey == nil
                    frameKey = scene.frameKey
                    userMoved = false
                    fit(Self.rect(bounds), animated: !isFirst && !new.reduceMotion)
                }
            } else if new.scene != nil, new.showsUser, frameKey == nil, !isFollowingUser {
                isFollowingUser = true
                map.setUserTrackingMode(.follow, animated: false)
            }
            fitRequest = new.fitRequest

            if flyRequest != new.flyRequest {
                flyRequest = new.flyRequest
                if let sample = new.pick?.sample {
                    userMoved = true
                    fit(Self.rect(around: sample, side: 700), animated: !new.reduceMotion)
                }
            } else if new.isScrubbing, let sample = new.pick?.sample, let bounds = new.scene?.bounds, userMoved {
                // Beim Scrubben darf die Markierung nicht aus dem Bild laufen.
                let coordinate = CLLocationCoordinate2D(latitude: sample.lat, longitude: sample.lon)
                let point = map.convert(coordinate, toPointTo: map)
                if !map.bounds.inset(by: obscured).contains(point) {
                    userMoved = false
                    fit(Self.rect(bounds), animated: !new.reduceMotion)
                    // Zustand nicht mitten im View-Update ändern.
                    DispatchQueue.main.async { new.onMoveChange(false) }
                }
            }
        }

        private static func rect(_ bounds: TrackScene.Bounds) -> MKMapRect {
            let a = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.minLon))
            let b = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.maxLon))
            let rect = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            // Ein einzelner Aufenthalt soll nicht auf Hausgröße zoomen.
            let side = 600 * MKMapPointsPerMeterAtLatitude((bounds.minLat + bounds.maxLat) / 2)
            return rect.insetBy(dx: min(0, (rect.width - side) / 2), dy: min(0, (rect.height - side) / 2))
        }

        private static func rect(around sample: TrackSample, side: Double) -> MKMapRect {
            let center = MKMapPoint(CLLocationCoordinate2D(latitude: sample.lat, longitude: sample.lon))
            let size = side * MKMapPointsPerMeterAtLatitude(sample.lat)
            return MKMapRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        }

        /// Bringt `rect` in die freie Fläche zwischen Kapsel und Panel.
        private func fit(_ rect: MKMapRect, animated: Bool) {
            guard let map else { return }
            isMeasuring = true
            defer { isMeasuring = false }
            let air: CGFloat = 28
            let saved = map.camera.copy() as? MKMapCamera

            // Ob MapKit die layoutMargins einrechnet, ist nicht dokumentiert:
            // erst damit rechnen, nachmessen, sonst selbst den vollen Rand geben.
            map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: air, left: air, bottom: air, right: air), animated: false)
            let shown = map.convert(MKCoordinateRegion(rect), toRectTo: map)
            let free = map.bounds.inset(by: obscured).insetBy(dx: 0, dy: 4)
            if shown.minY < free.minY || shown.maxY > free.maxY {
                map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(
                    top: obscured.top + air, left: air, bottom: obscured.bottom + air, right: air
                ), animated: false)
            }

            // Der Zoom am Ziel zählt, nicht der während des Flugs.
            setZoom(
                mapPointsPerPoint: map.visibleMapRect.width / max(map.bounds.width, 1),
                latitude: map.centerCoordinate.latitude
            )
            guard animated, let saved, let target = map.camera.copy() as? MKMapCamera else { return }
            map.camera = saved
            UIView.animate(withDuration: 0.7, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                map.camera = target
            }
        }

        // MARK: Gesten

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        @objc private func moved(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began, !userMoved else { return }
            userMoved = true
            current?.onMoveChange(true)
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let map, let current, let scene = current.scene else { return }
            let point = recognizer.location(in: map)
            let center = map.convert(point, toCoordinateFrom: map)
            let edge = map.convert(CGPoint(x: point.x + 28, y: point.y), toCoordinateFrom: map)
            let radius = TrackAnalyzer.distance(center.latitude, center.longitude, edge.latitude, edge.longitude)
            current.onTap(scene.pick(nearLat: center.latitude, lon: center.longitude, within: radius))
        }
    }
}
