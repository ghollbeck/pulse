import MapKit
import SwiftUI

/// Kartenfläche. Scrubben bewegt nur die Markierung, die Linien bleiben stehen.
struct TrackMapCanvas: UIViewRepresentable {
    let scene: TrackScene?
    let metric: TrackMetric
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

private final class TrackPolyline: MKPolyline {
    enum Style { case line, thin, neutral, glow }
    struct Key: Hashable {
        var line: TrackLine
        var width: CGFloat
        var alpha: CGFloat
    }

    var key: Key?
    var style = Style.neutral
    var colors: [UIColor] = []
    var locations: [CGFloat] = []
    var width: CGFloat = 5
    var baseAlpha: CGFloat = 1
    weak var layer: TrackLayer?
}

/// Alle Linien einer Szene und Metrik, gemeinsam ein- und ausblendbar.
private final class TrackLayer {
    var overlays: [TrackPolyline] = []
    var opacity: CGFloat = 1
}

/// Deckt die ganze Karte ab: entweder entfärbend oder abdunkelnd.
private final class TrackDim: MKPolygon {
    var desaturates = false
}

private final class TrackPlaceAnnotation: MKPointAnnotation {
    var place = TrackPlace(lat: 0, lon: 0, minutes: 0, pulseLevel: nil)
}

private final class TrackMarkerAnnotation: MKPointAnnotation {}

/// Runder Punkt mit Ring in Kartenfarbe für einen Aufenthalt.
private final class TrackPlaceView: MKAnnotationView {
    func show(_ place: TrackPlace, metric: TrackMetric, isDark: Bool) {
        // 9 pt für einen kurzen Halt, 18 pt ab etwa acht Stunden.
        let size = 9 + 9 * CGFloat(min(1, (place.minutes / 480).squareRoot()))
        bounds = CGRect(x: 0, y: 0, width: size + 4, height: size + 4)
        layer.cornerRadius = bounds.width / 2
        layer.borderWidth = 2
        layer.borderColor = UIColor(white: isDark ? 0.04 : 1, alpha: 1).cgColor
        let level = metric == .pulse ? place.pulseLevel : nil
        backgroundColor = level.map { TrackRamp.uiColor($0, .pulse, isDark: isDark) }
            ?? TrackRamp.neutral(isDark: isDark)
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

        private var sceneID: UUID?
        private var shownKey: String?
        private var metric: TrackMetric?
        private var isDark: Bool?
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
            fadeLink?.invalidate()
            fadeLink = nil
            map?.showsUserLocation = false
            map?.delegate = nil
        }

        func update(to new: TrackMapCanvas) {
            current = new
            guard let map else { return }

            if map.showsUserLocation != new.showsUser { map.showsUserLocation = new.showsUser }

            let sceneChanged = sceneID != new.scene?.id
            let metricChanged = metric != new.metric
            let styleChanged = isDark != new.isDark
            if styleChanged {
                isDark = new.isDark
                applyStyle(isDark: new.isDark)
            }
            if sceneChanged || metricChanged || styleChanged {
                let isLiveUpdate = !metricChanged && !styleChanged && shownKey != nil && shownKey == new.scene?.frameKey
                shownKey = new.scene?.frameKey
                sceneID = new.scene?.id
                metric = new.metric
                install(new.scene, metric: new.metric, isDark: new.isDark, isLiveUpdate: isLiveUpdate, animated: !new.reduceMotion && !styleChanged)
                showPlaces(new.scene?.places ?? [], metric: new.metric, isDark: new.isDark, animated: !sceneChanged && !new.reduceMotion)
            }
            showMarker(new)
            updateCamera(new)
        }

        /// Kacheln und Dämpfung. Die Linien baut `install` in den passenden Farben neu.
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

        private func install(_ scene: TrackScene?, metric: TrackMetric, isDark: Bool, isLiveUpdate: Bool, animated: Bool) {
            guard let map else { return }
            finishFade()
            let incoming = Self.makeLayer(scene, metric: metric, isDark: isDark)
            let outgoing = layer
            layer = incoming

            if isLiveUpdate, let outgoing {
                // Neue Punkte während der Aufzeichnung: nur Geändertes tauschen, ohne Flackern.
                var reusable: [TrackPolyline.Key: TrackPolyline] = [:]
                for overlay in outgoing.overlays {
                    if let key = overlay.key { reusable[key] = overlay }
                }
                var added: [TrackPolyline] = []
                incoming.overlays = incoming.overlays.map { overlay in
                    guard let key = overlay.key, let old = reusable.removeValue(forKey: key) else {
                        added.append(overlay)
                        return overlay
                    }
                    old.layer = incoming
                    return old
                }
                let kept = Set(incoming.overlays.map(ObjectIdentifier.init))
                map.addOverlays(added, level: .aboveRoads)
                map.removeOverlays(outgoing.overlays.filter { !kept.contains(ObjectIdentifier($0)) })
                return
            }

            guard animated, outgoing != nil || !incoming.overlays.isEmpty else {
                map.addOverlays(incoming.overlays, level: .aboveRoads)
                if let outgoing { map.removeOverlays(outgoing.overlays) }
                return
            }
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
                map?.renderer(for: overlay)?.alpha = overlay.baseAlpha * layer.opacity
            }
        }

        private static func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

        private static func makeLayer(_ scene: TrackScene?, metric: TrackMetric, isDark: Bool) -> TrackLayer {
            let layer = TrackLayer()
            guard let scene, let lines = scene.lines[metric] else { return layer }

            func polyline(_ line: TrackLine, _ style: TrackPolyline.Style, width: CGFloat, alpha: CGFloat) -> TrackPolyline {
                let coordinates = line.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                let polyline = TrackPolyline(coordinates: coordinates, count: coordinates.count)
                polyline.key = TrackPolyline.Key(line: line, width: width, alpha: alpha)
                polyline.style = style
                polyline.width = width
                polyline.baseAlpha = alpha
                polyline.layer = layer
                if style != .neutral {
                    polyline.colors = line.points.map { TrackRamp.uiColor($0.level ?? 0, metric, isDark: isDark) }
                    polyline.locations = line.locations.map { CGFloat($0) }
                }
                return polyline
            }

            let walked = lines.filter { $0.isColored && !$0.isTransport }
            // Zwei Lagen, damit der Schein weich ausläuft. Bei vielen Tagen
            // würde er nur verschmieren und kostet doppelt.
            if scene.days.count <= 7 {
                layer.overlays += walked.map { polyline($0, .glow, width: 20, alpha: 0.09) }
                layer.overlays += walked.map { polyline($0, .glow, width: 11, alpha: 0.2) }
            }
            layer.overlays += lines.filter { !$0.isColored }.map {
                polyline($0, .neutral, width: 2, alpha: $0.isTransport ? 0.55 : 0.8)
            }
            layer.overlays += lines.filter { $0.isColored && $0.isTransport }.map {
                polyline($0, .thin, width: 2.5, alpha: 0.9)
            }
            layer.overlays += walked.map {
                polyline($0, .line, width: scene.isSingleDay ? 5 : 3.5, alpha: 1)
            }
            return layer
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
            guard let line = overlay as? TrackPolyline else { return MKOverlayRenderer(overlay: overlay) }

            let renderer: MKPolylineRenderer
            if line.style == .neutral {
                renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = TrackRamp.neutral(isDark: isDark ?? true)
            } else {
                let gradient = MKGradientPolylineRenderer(polyline: line)
                gradient.setColors(line.colors, locations: line.locations)
                renderer = gradient
            }
            renderer.lineWidth = line.width
            renderer.lineJoin = .round
            // Durchscheinende runde Enden gäben an jeder Nahtstelle einen hellen Fleck.
            renderer.lineCap = line.style == .glow ? .butt : .round
            renderer.alpha = line.baseAlpha * (line.layer?.opacity ?? 1)
            return renderer
        }

        // MARK: Orte und Markierung

        private func showPlaces(_ places: [TrackPlace], metric: TrackMetric, isDark: Bool, animated: Bool) {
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
                    (map.view(for: annotation) as? TrackPlaceView)?.show(annotation.place, metric: metric, isDark: isDark)
                }
            }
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
            guard let value = canvas.pick?.value(for: canvas.metric),
                  let scale = canvas.scene?.scales[canvas.metric] else { return TrackRamp.neutral(isDark: canvas.isDark) }
            return TrackRamp.uiColor(scale.position(value), canvas.metric, isDark: canvas.isDark)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let annotation = annotation as? TrackPlaceAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "place") as? TrackPlaceView
                    ?? TrackPlaceView(annotation: annotation, reuseIdentifier: "place")
                view.annotation = annotation
                view.isEnabled = false
                view.displayPriority = .required
                view.zPriority = .min
                view.show(annotation.place, metric: current?.metric ?? .pulse, isDark: current?.isDark ?? true)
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
