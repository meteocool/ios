//
//  PointMarks.swift
//  meteocool
//
//  Lightning strikes and mesocyclones on the native map: core's
//  `layers/lightning.ts` and `layers/mesocyclones.ts`, and a tap on a
//  mesocyclone opening its storm (`App.svelte`'s `mesocycloneStorm`). The
//  last half hour of strikes, each once and filed under when it struck
//  (`lib/StrikeManager.ts`, `strikes.test.ts`, `strikeIdentity.test.ts`),
//  drawn in half-second batches (`lib/coalesce.ts`); the mesocyclones of
//  the last half hour (`lib/MesoCycloneManager.ts`). Their icons are core's
//  `assets/lightning.png` and `assets/mesocyclone.png`.
//

import Foundation
import MapKit
import UIKit

/// EPSG:3857 metres, which the data service sends as `lat`/`lon`, to degrees.
enum WebMercator {
    static let radius = 6378137.0

    static func coordinate(x: Double, y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: (2 * atan(exp(y / radius)) - .pi / 2) * 180 / .pi,
                               longitude: x / radius * 180 / .pi)
    }
}

// MARK: - Lightning

/// The strikes to draw, shared with MapKit's drawing threads.
final class LightningOverlay: NSObject, MKOverlay, @unchecked Sendable {
    struct Strike {
        let point: MKMapPoint
        let time: Date
    }

    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
    private let lock = NSLock()
    private var current: [Strike] = []
    private var shownAt: Date?

    var strikes: [Strike] {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// What the strikes are aged against: the step on screen in a past
    /// window, nil for now.
    var reference: Date? {
        get { lock.withLock { shownAt } }
        set { lock.withLock { shownAt = newValue } }
    }
}

/// Strikes drawn like core's lightning layer (`layers/lightning.ts`):
/// clustered on screen, the bolt larger the more strikes it stands for,
/// fading with their mean age. Drawn as an overlay, under the storms, as
/// core draws it, rather than as annotations, which MapKit would hide
/// wherever they meet a storm.
final class LightningRenderer: MKOverlayRenderer {
    /// Strikes this close on screen, in points, are one bolt.
    private static let cell: Double = 20
    private static let icon: CGImage? = UIImage(named: "MapLightning")?.cgImage

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let lightning = overlay as? LightningOverlay, let icon = Self.icon else { return }
        let cell = Self.cell / Double(zoomScale)
        // Whole cells around the tile, so a cluster on a tile's edge is the
        // same cluster in both tiles; and room for the largest bolt.
        let margin = 40 / Double(zoomScale)
        let x0 = floor((mapRect.minX - margin) / cell), x1 = ceil((mapRect.maxX + margin) / cell)
        let y0 = floor((mapRect.minY - margin) / cell), y1 = ceil((mapRect.maxY + margin) / cell)
        let area = MKMapRect(x: x0 * cell, y: y0 * cell, width: (x1 - x0) * cell, height: (y1 - y0) * cell)

        struct Cluster { var x = 0.0, y = 0.0, age = 0.0, count = 0 }
        var clusters: [Int64: Cluster] = [:]
        let now = lightning.reference ?? Date()
        for strike in lightning.strikes where area.contains(strike.point) {
            let key = Int64(strike.point.x / cell) << 32 | Int64(strike.point.y / cell)
            var cluster = clusters[key] ?? Cluster()
            cluster.x += strike.point.x
            cluster.y += strike.point.y
            cluster.age += now.timeIntervalSince(strike.time)
            cluster.count += 1
            clusters[key] = cluster
        }

        let aspect = Double(icon.height) / Double(icon.width)
        for cluster in clusters.values {
            let n = cluster.count
            let size: Double = n > 13 ? 40 : n > 9 ? 34 : n > 3 ? 29 : 24
            let height = size * 0.2 / 40 * 206 / Double(zoomScale)
            let width = height / aspect
            let alpha = StrikeFade.alpha(meanAgeMinutes: cluster.age / Double(n) / 60)
            let center = CGPoint(x: cluster.x / Double(n), y: cluster.y / Double(n))
            context.saveGState()
            context.setAlpha(alpha)
            // Map points grow downwards, an image's rows upwards.
            context.translateBy(x: center.x - width / 2, y: center.y + height / 2)
            context.scaleBy(x: 1, y: -1)
            context.draw(icon, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.restoreGState()
        }
    }
}

/// The strikes of the last half hour: backfilled from `/lightning_cache`,
/// then one by one from the socket (core's `StrikeManager`). In a past
/// window, the half hour before the step on screen, from the archive.
@MainActor
final class LightningMarks: NativeMapFeature {
    static let maxAge: TimeInterval = 30 * 60
    static let maxCount = 1000

    let overlay = LightningOverlay()
    private weak var map: NativeMapContext?
    private var mapView: MKMapView? { map?.mapView }
    /// By time in milliseconds, which tells strikes apart.
    private var strikes: [Int: LightningOverlay.Strike] = [:]
    private var batchTimer: Timer?
    private var visible = false {
        didSet {
            guard visible != oldValue, let mapView else { return }
            if visible { mapView.addOverlay(overlay, level: .aboveLabels) } else { mapView.removeOverlay(overlay) }
        }
    }

    private var archive: ArchiveStrikeLoader?
    /// The window's step on screen, nil live.
    private var archiveStep: Int?
    private var generation = 0

    func attach(to map: NativeMapContext) {
        self.map = map
        let archive = ArchiveStrikeLoader(map: map)
        archive.onLoad = { [weak self] in self?.showArchive() }
        self.archive = archive
        settingsDidChange()
    }

    func settingsDidChange() {
        visible = (map?.isOn(.lightning) ?? false) && map?.model.capability == .radar
    }

    func windowDidChange(_ window: RadarWindow?) {
        generation += 1
        batchTimer?.invalidate()
        batchTimer = nil
        archive?.clear()
        archiveStep = nil
        strikes = [:]
        overlay.reference = nil
        publish()
    }

    func stepDidChange(_ step: RadarStep) {
        guard step.window != nil, let time = step.time else { return }
        archiveStep = time
        showArchive()
    }

    /// The window's step on screen, its half hour of strikes aged against it.
    private func showArchive() {
        guard let step = archiveStep, map?.model.window != nil, let archive else { return }
        let reference = Date(timeIntervalSince1970: TimeInterval(step))
        overlay.reference = reference
        strikes = [:]
        for strike in archive.strikes(at: step) {
            insert(Wire(lat: strike.y, lon: strike.x, time: strike.milliseconds))
        }
        publish(now: reference)
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        overlay === self.overlay ? LightningRenderer(overlay: overlay) : nil
    }

    func wake() {
        // Live only: a past window's come with its steps.
        guard let map, map.model.window == nil else { return }
        generation += 1
        let request = generation
        map.fetch(map.endpoints.lightning) { [weak self] data, _ in
            guard let self, request == self.generation, self.map?.model.window == nil, let data else { return }
            self.load(data)
        }
    }

    func socketEvent(_ name: String, _ data: Data) {
        if name == "lightning" { add(data) }
    }

    struct Wire: Decodable {
        let lat: Double
        let lon: Double
        let time: Double
    }

    /// Replaces everything with the cache's strikes.
    func load(_ data: Data) {
        guard let wires = try? JSONDecoder().decode([Wire].self, from: data) else { return }
        strikes = [:]
        for wire in wires { insert(wire) }
        publish()
    }

    /// One strike from the socket; drawn in half-second batches as core does.
    func add(_ data: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return }
        insert(wire)
        guard batchTimer == nil else { return }
        batchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.map?.model.window == nil else { return }
                self.batchTimer = nil
                self.publish()
            }
        }
    }

    private func insert(_ wire: Wire) {
        guard let id = Int(exactly: wire.time.rounded()) else { return }
        guard strikes[id] == nil else { return }
        strikes[id] = LightningOverlay.Strike(point: MKMapPoint(WebMercator.coordinate(x: wire.lon, y: wire.lat)),
                                              time: Date(timeIntervalSince1970: Double(id) / 1000))
    }

    /// Drops what is older than half an hour, and the oldest past a
    /// thousand, and redraws.
    private func publish(now: Date = Date()) {
        strikes = strikes.filter { now.timeIntervalSince($0.value.time) <= Self.maxAge }
        if strikes.count > Self.maxCount {
            for id in strikes.keys.sorted().prefix(strikes.count - Self.maxCount) { strikes[id] = nil }
        }
        overlay.strikes = Array(strikes.values)
        (mapView?.renderer(for: overlay))?.setNeedsDisplay()
    }

    /// Fades the strikes as they age; a window's stay as old as their step.
    func tick() {
        if map?.model.window == nil { publish() }
    }

    /// How many strikes are held, for tests and the AR view's count.
    var count: Int { strikes.count }
}

// MARK: - Mesocyclones

/// One of DWD's mesocyclone detections, or a rotation signature meteocool
/// reads off a radar's velocity. Only DWD's are called mesocyclones.
final class MesocycloneAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let time: Date
    let intensity: Int
    let title: String?
    let signature: Bool
    var subtitle: String?

    init(coordinate: CLLocationCoordinate2D, time: Date, intensity: Int, signature: Bool = false) {
        self.coordinate = coordinate
        self.time = time
        self.intensity = intensity
        self.signature = signature
        title = signature
            ? NSLocalizedString("native_map_rotation_signature", value: "Rotation signature", comment: "")
            : String(format: NSLocalizedString("native_map_mesocyclone", comment: ""), intensity)
    }
}

final class MesocycloneView: MKAnnotationView {
    static let reuse = "mesocyclone"
    private static let icon = UIImage(named: "MapMesocyclone")

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required
        canShowCallout = true
        isAccessibilityElement = true
        accessibilityIdentifier = "nativeMap.mesocyclone"
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var annotation: MKAnnotation? { didSet { update() } }

    /// Size by intensity (`MesocycloneRules`), which a tap measures against too.
    private func update() {
        guard let meso = annotation as? MesocycloneAnnotation, let icon = Self.icon else { return }
        if meso.signature {
            image = UIImage(systemName: "diamond.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold))?
                .withTintColor(.systemCyan, renderingMode: .alwaysOriginal)
            accessibilityIdentifier = "nativeMap.rotationSignature"
        } else {
            let scale = CGFloat(MesocycloneRules.scale(meso.intensity))
            let scaled = CGSize(width: scale * icon.size.width, height: scale * icon.size.height)
            image = UIGraphicsImageRenderer(size: scaled).image { _ in icon.draw(in: CGRect(origin: .zero, size: scaled)) }
            accessibilityIdentifier = "nativeMap.mesocyclone"
        }
        accessibilityLabel = meso.title
    }
}

/// The mesocyclones of the last half hour: the socket always sends the
/// whole list (core's `MesoCycloneManager`). A tap on one opens the tracked
/// storm it turns in, where one is near; elsewhere it says what it is.
@MainActor
final class MesocycloneMarks: NativeMapFeature {
    /// Opens the storm a mesocyclone at a place turns in; false with none
    /// near it, or with the storms not drawn.
    private let openStorm: (CLLocationCoordinate2D) -> Bool
    private weak var map: NativeMapContext?
    private var mapView: MKMapView? { map?.mapView }
    private var shown: [MesocycloneAnnotation] = []
    private var all: [MesocycloneAnnotation] = []
    private var visible = false {
        didSet { if visible != oldValue { show() } }
    }

    init(openStorm: @escaping (CLLocationCoordinate2D) -> Bool = { _ in false }) {
        self.openStorm = openStorm
    }

    func attach(to map: NativeMapContext) {
        self.map = map
        map.mapView.register(MesocycloneView.self, forAnnotationViewWithReuseIdentifier: MesocycloneView.reuse)
        settingsDidChange()
    }

    func settingsDidChange() {
        // Nothing keeps them as a series: none in a past window.
        visible = (map?.isOn(.mesocyclones) ?? false) && map?.model.capability == .radar && map?.model.window == nil
    }

    func windowDidChange(_ window: RadarWindow?) { settingsDidChange() }

    func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        annotation is MesocycloneAnnotation
            ? mapView.dequeueReusableAnnotationView(withIdentifier: MesocycloneView.reuse, for: annotation) : nil
    }

    /// The ring as drawn takes the tap (its view is its whole square, hollow
    /// middle and all), and opens the storm it turns in; a ring no storm is
    /// near shows its callout.
    func didSelect(_ annotation: MKAnnotation) -> Bool {
        guard let meso = annotation as? MesocycloneAnnotation, !meso.signature, openStorm(meso.coordinate) else { return false }
        mapView?.deselectAnnotation(annotation, animated: false)
        return true
    }

    func wake() {
        // Live only: a past window's come with its steps.
        guard let map, map.model.window == nil else { return }
        #if DEBUG
        // UI tests bring their own (`MC_MESOCYCLONES`, the list as the feed
        // sends it): the demo replays none.
        if let fixture = ProcessInfo.processInfo.environment["MC_MESOCYCLONES"] {
            return load(Data(fixture.utf8))
        }
        #endif
        map.fetch(map.endpoints.mesocyclones) { [weak self] data, _ in
            if let data { self?.load(data) }
        }
    }

    func socketEvent(_ name: String, _ data: Data) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MC_MESOCYCLONES"] != nil { return }
        #endif
        if name == "mesocyclones" { load(data) }
    }

    typealias Wire = RadarDetection

    func load(_ data: Data) {
        guard let wires = try? JSONDecoder().decode([Wire].self, from: data) else { return }
        let now = Date()
        all = wires.prefix(100).compactMap { wire in
            guard let measured = wire.measuredAt else { return nil }
            let time = Date(timeIntervalSince1970: measured)
            guard now.timeIntervalSince(time) < LightningMarks.maxAge else { return nil }
            let mark = MesocycloneAnnotation(coordinate: WebMercator.coordinate(x: wire.lon, y: wire.lat),
                                            time: time, intensity: wire.intensity ?? 1, signature: wire.isSignature)
            if wire.isSignature {
                var lines: [String] = []
                if let value = wire.vrot, value.isFinite { lines.append(CoreStrings.t("signature.vrot", ["value": String(format: "%.1f", value)])) }
                if let heights = wire.heights?.filter(\.isFinite), let low = heights.min(), let high = heights.max() {
                    lines.append(CoreStrings.t("signature.depth", ["count": heights.count, "lowest": String(format: "%.1f", low / 1000), "highest": String(format: "%.1f", high / 1000)]))
                }
                if let range = wire.rangeKm, range.isFinite, let site = wire.site {
                    lines.append(CoreStrings.t("signature.range", ["range": Int(range.rounded()), "site": site.uppercased()]))
                }
                if wire.persistent == true { lines.append(CoreStrings.t("signature.persistent")) }
                mark.subtitle = lines.joined(separator: " · ")
            }
            return mark
        }
        show()
    }

    func tick() {
        let now = Date()
        let before = all.count
        all.removeAll { now.timeIntervalSince($0.time) >= LightningMarks.maxAge }
        if all.count != before { show() }
    }

    private func show() {
        mapView?.removeAnnotations(shown)
        shown = visible ? all : []
        mapView?.addAnnotations(shown)
    }
}
