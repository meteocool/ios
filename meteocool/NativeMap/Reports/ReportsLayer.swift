//
//  ReportsLayer.swift
//  meteocool
//
//  What people reported is falling, over the radar for an hour: areas with
//  the commonest answer's symbol, never a pin where anyone was. Native only.
//

import Combine
import MapKit
import UIKit

/// The areas' outlines, shared with MapKit's drawing threads.
final class ReportsOverlay: NSObject, MKOverlay, @unchecked Sendable {
    struct Shown: Equatable {
        let rect: CGRect
        let chosen: Bool
    }

    struct Scene: Equatable {
        var areas: [Shown] = []
        var dark = false
    }

    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
    private let lock = NSLock()
    private var current = Scene()

    var scene: Scene {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// Content on the map: an outline in the map's own ink, cased so it holds
/// up over the radar's colours, with a light wash. No colour stands for a
/// kind; the symbol says it. The chosen area's outline is bolder.
final class ReportsRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let scene = (overlay as? ReportsOverlay)?.scene else { return }
        let px = 1 / zoomScale
        let reach = CGRect(x: mapRect.minX, y: mapRect.minY, width: mapRect.width, height: mapRect.height).insetBy(dx: -4 * px, dy: -4 * px)
        let ink = scene.dark ? CGColor(gray: 1, alpha: 0.9) : CGColor(gray: 0.1, alpha: 0.8)
        let casing = scene.dark ? CGColor(gray: 0, alpha: 0.5) : CGColor(gray: 1, alpha: 0.7)
        for area in scene.areas where area.rect.intersects(reach) {
            let path = CGPath(roundedRect: area.rect.insetBy(dx: 2 * px, dy: 2 * px), cornerWidth: min(6 * px, area.rect.width / 4),
                              cornerHeight: min(6 * px, area.rect.width / 4), transform: nil)
            context.addPath(path)
            context.setFillColor(ink.copy(alpha: area.chosen ? 0.16 : 0.08) ?? ink)
            context.fillPath()
            let width: CGFloat = area.chosen ? 3 : 1.5
            for (colour, width) in [(casing, width + 2), (ink, width)] {
                context.addPath(path)
                context.setStrokeColor(colour)
                context.setLineWidth(width * px)
                context.strokePath()
            }
        }
    }
}

final class ReportAnnotation: NSObject, MKAnnotation {
    let area: ReportRules.Area
    let coordinate: CLLocationCoordinate2D

    init(_ area: ReportRules.Area) {
        self.area = area
        coordinate = CLLocationCoordinate2D(latitude: area.latitude, longitude: area.longitude)
    }
}

/// The commonest answer's symbol, in the middle of its area. A tap opens the area's card.
final class ReportAnnotationView: MKAnnotationView {
    static let reuse = "report"
    private let disc = UIView()
    private let symbol = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // The finger's 44 pt round a smaller mark.
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        disc.frame = CGRect(x: 7, y: 7, width: 30, height: 30)
        disc.layer.cornerRadius = 15
        disc.layer.borderWidth = 1.5
        disc.isUserInteractionEnabled = false
        symbol.frame = disc.bounds.insetBy(dx: 4, dy: 4)
        symbol.contentMode = .center
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        disc.addSubview(symbol)
        addSubview(disc)
        canShowCallout = false
        collisionMode = .circle
        // Under the storms, whose marks are above it.
        zPriority = MKAnnotationViewZPriority(rawValue: 400)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ area: ReportRules.Area, dark: Bool) {
        let first = area.answers[0]
        disc.backgroundColor = dark ? UIColor(white: 0.13, alpha: 0.95) : UIColor(white: 1, alpha: 0.95)
        disc.layer.borderColor = (dark ? UIColor(white: 1, alpha: 0.7) : UIColor(white: 0.1, alpha: 0.6)).cgColor
        symbol.tintColor = dark ? .white : UIColor(white: 0.11, alpha: 1)
        symbol.image = UIImage(systemName: first.falling.symbol)
        // A smaller area says more: where two symbols touch, it keeps its own.
        displayPriority = MKFeatureDisplayPriority(rawValue: Float(max(1, 900 - 1000 * (area.north - area.south))))
        accessibilityLabel = ReportText.t("area") + ": " + area.answers
            .map { ReportText.answer($0.falling, hailMm: $0.hailMm) + ", " + ReportText.t("count", $0.reports) }.joined(separator: "; ")
        accessibilityIdentifier = "nativeMap.reports." + first.falling.rawValue
    }
}

/// The layer: fetched as it comes on, on a wake and about once a minute;
/// never because a report was sent, which would mark that moment and bring
/// nothing new, as the areas change every few minutes. Over the live radar
/// only, and in the Experimental Features mode only.
@MainActor
final class ReportsLayer: NativeMapFeature {
    private static let owner = "reportArea"
    private weak var map: NativeMapContext?
    private var observers = Set<AnyCancellable>()
    let card = ReportAreaState()
    /// An area's card opened: another panel in its place is put away.
    var onOpen: () -> Void = {}
    private var cardView: UIView?
    private let overlay = ReportsOverlay()
    private var added = false
    private var areas: [ReportRules.Area] = []
    private var marks: [ReportAnnotation] = []
    private var marksDark = false
    private var shown = false
    /// The step on screen is the live one.
    private var live = true
    private var source: URL?
    private var lastFetch = Date.distantPast
    /// Bumped by every fetch, so an answer that lands after a newer one is dropped.
    private var generation = 0

    func attach(to map: NativeMapContext) {
        self.map = map
        map.mapView.register(ReportAnnotationView.self, forAnnotationViewWithReuseIdentifier: ReportAnnotationView.reuse)
        card.close = { [weak self] in self?.closeCard() }
        let view = map.addToDock(ReportAreaCard(state: card))
        view.isHidden = true
        cardView = view
        // What it says changes its height: measured once it is there, or it spills over the bars under it.
        card.objectWillChange
            .sink { [weak self] in DispatchQueue.main.async { self?.cardView?.invalidateIntrinsicContentSize() } }
            .store(in: &observers)
        // One of the map's sheets at a time; a storm's puts the dock away.
        map.model.sheetOpened
            .sink { [weak self] owner in if owner != Self.owner { self?.closeCard() } }
            .store(in: &observers)
        map.model.$trayHidden
            .sink { [weak self] hidden in DispatchQueue.main.async { if hidden, self?.map?.model.trayHidden == true { self?.closeCard() } } }
            .store(in: &observers)
    }

    func dockDidLayout() {
        if let cardView { map?.makeRoom(for: cardView, shown: card.area != nil, owner: Self.owner) }
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        overlay === self.overlay ? ReportsRenderer(overlay: overlay) : nil
    }

    func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        guard let annotation = annotation as? ReportAnnotation else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: ReportAnnotationView.reuse, for: annotation)
        (view as? ReportAnnotationView)?.show(annotation.area, dark: marksDark)
        return view
    }

    func didSelect(_ annotation: MKAnnotation) -> Bool {
        guard let annotation = annotation as? ReportAnnotation else { return false }
        // Let go of at once: the same symbol can be tapped again.
        map?.mapView.deselectAnnotation(annotation, animated: false)
        if card.area?.id == annotation.area.id { closeCard() } else { openCard(annotation.area) }
        return true
    }

    /// Not again right after coming on: a launch does both.
    func wake() { if shown, Date().timeIntervalSince(lastFetch) > 2 { refresh() } }

    func tick() {
        guard shown else { return }
        if Date().timeIntervalSince(lastFetch) >= ReportRules.refresh { refresh() }
        // They age out though nothing new could be fetched.
        draw()
    }

    func settingsDidChange() { update() }
    func capabilityDidChange(_ capability: NativeMapModel.Capability) { update() }
    func windowDidChange(_ window: RadarWindow?) { update() }
    func regionDidChange() { drawMarks() }

    func stepDidChange(_ step: RadarStep) {
        let next = step.time == nil || step.isLive
        guard next != live else { return }
        live = next
        draw()
    }

    private func update() {
        guard let map else { return }
        // The recorder's in UI tests, as the reports themselves.
        let api = NetworkHelper.simulatorTestAPI ?? map.endpoints.api
        let next = MeteocoolEnvironment.current.hasExperimentalFeatures && map.isOn(.reports)
            && map.model.capability == .radar && map.model.window == nil
        let moved = source != api
        source = api
        if moved || !next {
            // Another backend's, or none wanted: an answer on its way is dropped too.
            generation += 1
            areas = []
        }
        let start = next && (moved || !shown)
        shown = next
        if start { refresh() }
        draw()
    }

    /// Asks for the areas again.
    private func refresh() {
        guard let map, let source, shown else { return }
        generation += 1
        let generation = self.generation
        lastFetch = Date()
        map.fetch(source.appendingPathComponent(ReportRules.path)) { [weak self] data, status in
            guard let self, generation == self.generation, self.shown else { return }
            if let areas = data.flatMap(ReportRules.areas) {
                self.areas = areas
            } else if status == 404 {
                // A backend without them.
                self.areas = []
            }
            // Any other failure keeps what is drawn until it ages out.
            self.draw()
        }
    }

    // MARK: - Drawing

    private var current: [ReportRules.Area] {
        shown && live ? ReportRules.current(areas, now: Int(Date().timeIntervalSince1970)) : []
    }

    private func draw() {
        guard let map else { return }
        let current = current
        // The card follows its area, and goes with it.
        if let open = card.area {
            let now = current.first { $0.id == open.id }
            if now == nil { closeCard() } else if now != open { card.area = now }
        }
        if card.dark != map.model.isDark { card.dark = map.model.isDark }
        // The larger first, so a smaller one inside is drawn over it.
        let sorted = current.sorted { $0.north - $0.south > $1.north - $1.south }
        let scene = ReportsOverlay.Scene(areas: sorted.map { ReportsOverlay.Shown(rect: Self.rect($0), chosen: $0.id == card.area?.id) },
                                         dark: map.model.isDark)
        if scene != overlay.scene {
            overlay.scene = scene
            map.mapView.renderer(for: overlay)?.setNeedsDisplay()
        }
        if added == scene.areas.isEmpty {
            added.toggle()
            if added { map.mapView.addOverlay(overlay, level: .aboveRoads) } else { map.mapView.removeOverlay(overlay) }
        }
        drawMarks()
    }

    private static func rect(_ area: ReportRules.Area) -> CGRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: area.north, longitude: area.west))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: area.south, longitude: area.east))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// The symbols, where the map is near enough; replaced only on a change,
    /// or they would flicker with every pan.
    private func drawMarks() {
        guard let map else { return }
        let wanted = map.zoomLevel >= ReportRules.symbolZoom ? current : []
        let dark = map.model.isDark
        guard wanted != marks.map(\.area) || dark != marksDark else { return }
        let kept = dark == marksDark ? marks.filter { wanted.contains($0.area) } : []
        marksDark = dark
        map.mapView.removeAnnotations(marks.filter { mark in !kept.contains { $0 === mark } })
        let new = wanted.filter { area in !kept.contains { $0.area == area } }.map(ReportAnnotation.init)
        map.mapView.addAnnotations(new)
        marks = wanted.compactMap { area in (kept + new).first { $0.area == area } }
    }

    // MARK: - The card

    private func openCard(_ area: ReportRules.Area) {
        onOpen()
        map?.model.selectedStorm = nil
        map?.model.sheetOpened.send(Self.owner)
        card.area = area
        showCard(true)
        draw()
        if let cardView { UIAccessibility.post(notification: .screenChanged, argument: cardView) }
    }

    func closeCard() {
        guard card.area != nil else { return }
        card.area = nil
        showCard(false)
        draw()
    }

    private func showCard(_ shown: Bool) {
        guard let cardView else { return }
        defer { dockDidLayout() }
        cardView.invalidateIntrinsicContentSize()
        guard cardView.isHidden == shown else { return }
        UIView.animate(withDuration: 0.2) {
            cardView.isHidden = !shown
            cardView.alpha = shown ? 1 : 0
            cardView.superview?.layoutIfNeeded()
        }
    }
}
