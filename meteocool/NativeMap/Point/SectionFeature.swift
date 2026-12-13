//
//  SectionFeature.swift
//  meteocool
//
//  The cross-section, end to end (core's `lib/SectionManager.ts`,
//  `layers/sectionLine.ts`, `SectionHint.svelte`): the line on the map, the
//  handles that move it, the bar while its second end is awaited, and the
//  section fetched for it at the timeline's step, shown in its panel
//  (SectionPanel.swift).
//
//  A section has a longest line, and the map never draws a longer one: the
//  ring around the first end shows how far it reaches, a tap outside it
//  places nothing and the bar says why, and a handle pulled further stops
//  there.
//
//  What it decides is in SectionRules.swift. The section is sampled on the
//  server from every tilt of every radar reaching the line, as the cutaway's
//  boxes are; a line moved or a step scrubbed is another request, the one
//  before it dropped.
//

import Combine
import MapKit
import SwiftUI
import UIKit

@MainActor
final class SectionFeature: NativeMapFeature {
    private weak var map: NativeMapContext?
    /// The first end, waiting for the tap that places the other.
    private var placing: CLLocationCoordinate2D?
    private let from = SectionHandle(end: .from)
    private let to = SectionHandle(end: .to)
    private var hasLine = false
    private var lineOverlays: [SectionPolyline] = []
    /// The ring a line can end within: around the first end while placing,
    /// around the other end while a handle is pulled past it.
    private var reachOverlays: [SectionPolyline] = []
    private var reach: (centre: CLLocationCoordinate2D, refused: Bool)?
    private var handlesShown = Set<SectionHandle.End>()
    private let panel = SectionPanelModel()
    private let hint = SectionHintState()
    private var hintHost: UIView?
    private var drawer: MapDrawer?
    private var timer: DispatchWorkItem?
    /// The query the last answer was for, so a step change over the same line still asks.
    private var asked = ""
    private var generation = 0
    private var observers = Set<AnyCancellable>()

    func attach(to map: NativeMapContext) {
        self.map = map
        map.mapView.register(SectionHandleView.self, forAnnotationViewWithReuseIdentifier: SectionHandleView.reuse)
        let drawer = MapDrawer(map: map, owner: "section")
        drawer.onClose = { [weak self] in self?.close() }
        self.drawer = drawer
        hint.cancel = { [weak self] in self?.close() }
        hint.dark = map.model.isDark
        let host = map.addToDock(SectionHintBar(state: hint))
        host.isHidden = true
        hintHost = host
        panel.retry = { [weak self] in
            self?.asked = ""
            self?.schedule()
        }
        panel.close = { [weak self] in self?.close() }
        map.model.sectionStart
            .sink { [weak self] coordinate in self?.start(at: coordinate) }
            .store(in: &observers)
        // One sheet at a time: a storm, a station or the model comparison
        // opened puts the section away.
        map.model.$selectedStorm
            .sink { [weak self] storm in if storm != nil { DispatchQueue.main.async { self?.closeForAnother() } } }
            .store(in: &observers)
        map.model.sheetOpened
            .sink { [weak self] owner in if owner != "section" { self?.closeForAnother() } }
            .store(in: &observers)
        map.model.$isDark
            .sink { [weak self] dark in
                self?.hint.dark = dark
                self?.panel.dark = dark
                self?.redrawLine()
                self?.redrawReach()
            }
            .store(in: &observers)
        map.player.$palette
            .sink { [weak self] palette in self?.panel.palette = palette }
            .store(in: &observers)
    }

    /// Whether a cross-section is offered at `coordinate` now: on the radar
    /// map, live or in a window that reaches into the day the sweeps are
    /// kept, and not over the United States, whose radars no section reads.
    static func offered(on map: NativeMapContext, at coordinate: CLLocationCoordinate2D) -> Bool {
        guard map.model.capability == .radar,
              SectionRules.windowHasSections(end: map.model.window?.end, now: Date()) else { return false }
        return map.radar.coverage.network(at: MKMapPoint(coordinate)) != "us"
    }

    // MARK: - Drawing a line

    /// The point menu's choice: the line starts here, and the next tap ends it.
    private func start(at coordinate: CLLocationCoordinate2D) {
        guard let map else { return }
        cancelFetch()
        removeLine()
        placing = coordinate
        panel.reset()
        map.model.sectionOpen = true
        showHandle(from, at: coordinate)
        showReach(around: coordinate, refused: false)
        hint.tooFar = false
        hintHost?.isHidden = false
        UIAccessibility.post(notification: .layoutChanged, argument: hintHost)
        // The radars around the first end read now, so the line's near half
        // is warm by the time its other end is placed: a short section there,
        // whose answer nobody looks at.
        if let moment = moment(), SectionRules.kept(moment.at, now: Date()) {
            let east = SectionRules.eastOf((coordinate.longitude, coordinate.latitude), km: SectionRules.warmKm)
            map.fetch(map.endpoints.section(from: (coordinate.longitude, coordinate.latitude), to: east, at: moment.at)) { _, _ in }
        }
    }

    /// A tap while placing: the other end. One too far from the first places
    /// nothing: the bar says so, and waits for another.
    private func end(at coordinate: CLLocationCoordinate2D) {
        guard let first = placing, let map else { return }
        guard SectionRules.withinReach(from: first.lonLat, to: coordinate.lonLat) else {
            hint.tooFar = true
            showReach(around: first, refused: true)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            UIAccessibility.post(notification: .announcement, argument: hint.title + ". " + hint.detail)
            return
        }
        placing = nil
        hideReach()
        hintHost?.isHidden = true
        UISelectionFeedbackGenerator().selectionChanged()
        // One sheet at a time: the section drawn puts the others away.
        map.model.selectedStorm = nil
        map.model.sheetOpened.send("section")
        from.coordinate = first
        to.coordinate = coordinate
        hasLine = true
        showHandle(to, at: coordinate)
        redrawLine()
        schedule()
        // After the other sheets have gone: one presented at a time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.showPanel() }
    }

    func didTap(at coordinate: CLLocationCoordinate2D, point: CGPoint) -> Bool {
        // A line being drawn takes the tap as its other end, before anything under it.
        guard placing != nil else { return false }
        end(at: coordinate)
        return true
    }

    func didSelect(_ annotation: MKAnnotation) -> Bool {
        if annotation is SectionHandle {
            map?.mapView.deselectAnnotation(annotation, animated: false)
            return true
        }
        guard placing != nil else { return false }
        map?.mapView.deselectAnnotation(annotation, animated: false)
        end(at: annotation.coordinate)
        return true
    }

    func didLongPress(at coordinate: CLLocationCoordinate2D) -> Bool {
        // A hold while placing is a tap that lingered.
        guard placing != nil else { return false }
        end(at: coordinate)
        return true
    }

    /// A handle pulled to `coordinate`: it goes there, or as far that way as
    /// a section goes, with the ring shown while it is held at it. The line
    /// follows, and the section is asked for once it rests.
    private func pull(_ handle: SectionHandle, to coordinate: CLLocationCoordinate2D) {
        let other = handle.end == .from ? to.coordinate : from.coordinate
        if hasLine {
            let reached = SectionRules.reachTowards(from: other.lonLat, to: coordinate.lonLat)
            handle.coordinate = CLLocationCoordinate2D(latitude: reached.lat, longitude: reached.lon)
            if SectionRules.withinReach(from: other.lonLat, to: coordinate.lonLat) {
                hideReach()
            } else if reach == nil {
                showReach(around: other, refused: true)
                UISelectionFeedbackGenerator().selectionChanged()
            }
        } else {
            // The first end alone, the second still awaited: its ring goes with it.
            handle.coordinate = coordinate
            placing = coordinate
            hint.tooFar = false
            showReach(around: coordinate, refused: false)
        }
        redrawLine()
        schedule()
    }

    /// The handle let go.
    private func rest() {
        if hasLine { hideReach() }
        schedule()
    }

    private func showPanel() {
        guard hasLine, let drawer else { return }
        drawer.show(SectionPanel(model: panel, wide: drawer.wide), full: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.keepInSight() }
    }

    /// Moves the map so the line clears the panel when an end is under it:
    /// panned, and zoomed out if it has to be, never in (`keepInSight`).
    private func keepInSight() {
        guard hasLine, let map, let drawer else { return }
        let view = map.view, mapView = map.mapView
        let margin: CGFloat = 30
        let covering: CGRect = drawer.wide
            ? CGRect(x: view.bounds.maxX - ChromeTheme.controlColumn - StormSheet.panelWidth, y: 0,
                     width: StormSheet.panelWidth + ChromeTheme.controlColumn, height: view.bounds.height)
            : CGRect(x: 0, y: view.bounds.height * 0.6, width: view.bounds.width, height: view.bounds.height * 0.4)
        let covered = [from.coordinate, to.coordinate].contains { end in
            covering.insetBy(dx: -margin, dy: -margin).contains(mapView.convert(end, toPointTo: view))
        }
        guard covered else { return }
        let a = MKMapPoint(from.coordinate), b = MKMapPoint(to.coordinate)
        let rect = MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let padding = drawer.wide
            ? UIEdgeInsets(top: 80, left: margin, bottom: margin, right: covering.width + margin)
            : UIEdgeInsets(top: 80, left: 64, bottom: covering.height + margin, right: 64)
        let fitted = mapView.mapRectThatFits(rect, edgePadding: padding)
        // Never closer in than now.
        let current = mapView.visibleMapRect
        let target = fitted.width < current.width
            ? MKMapRect(x: fitted.midX - current.width / 2, y: fitted.midY - current.height / 2, width: current.width, height: current.height)
            : fitted
        mapView.setVisibleMapRect(target, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Putting it away

    /// The panel's close, the hint's cancel, a swipe down.
    func close() {
        cancelFetch()
        placing = nil
        hintHost?.isHidden = true
        removeLine()
        drawer?.close()
        panel.reset()
        map?.model.sectionOpen = false
    }

    private func closeForAnother() {
        guard placing != nil || hasLine else { return }
        close()
    }

    func capabilityDidChange(_ capability: NativeMapModel.Capability) {
        if capability != .radar { closeForAnother() }
    }

    func windowDidChange(_ window: RadarWindow?) {
        // A window with no kept sweeps has no section on any step.
        if !SectionRules.windowHasSections(end: window?.end, now: Date()) { closeForAnother() } else { schedule() }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func stepDidChange(_ step: RadarStep) {
        schedule()
    }

    // MARK: - The line and its handles

    private func showHandle(_ handle: SectionHandle, at coordinate: CLLocationCoordinate2D) {
        handle.coordinate = coordinate
        guard let mapView = map?.mapView, !handlesShown.contains(handle.end) else { return }
        handlesShown.insert(handle.end)
        mapView.addAnnotation(handle)
    }

    private func removeLine() {
        hasLine = false
        hideReach()
        guard let mapView = map?.mapView else { return }
        mapView.removeOverlays(lineOverlays)
        lineOverlays = []
        mapView.removeAnnotations([from, to].filter { handlesShown.contains($0.end) })
        handlesShown = []
    }

    private func redrawLine() {
        guard let mapView = map?.mapView else { return }
        let old = lineOverlays
        lineOverlays = []
        if hasLine {
            var points = [MKMapPoint(from.coordinate), MKMapPoint(to.coordinate)]
            // Cased, so it reads on radar and basemap alike.
            let casing = SectionPolyline(points: &points, count: 2)
            casing.casing = true
            let line = SectionPolyline(points: &points, count: 2)
            lineOverlays = [casing, line]
            mapView.addOverlays(lineOverlays, level: .aboveLabels)
        }
        mapView.removeOverlays(old)
    }

    private func showReach(around centre: CLLocationCoordinate2D, refused: Bool) {
        reach = (centre, refused)
        redrawReach()
    }

    private func hideReach() {
        guard reach != nil else { return }
        reach = nil
        redrawReach()
    }

    private func redrawReach() {
        guard let mapView = map?.mapView else { return }
        let old = reachOverlays
        reachOverlays = []
        if let reach {
            let ring = SectionRules.reachRing(reach.centre.lonLat).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            reachOverlays = [true, false].map { casing in
                let line = SectionPolyline(coordinates: ring, count: ring.count)
                line.casing = casing
                line.reach = true
                line.refused = reach.refused
                return line
            }
            mapView.addOverlays(reachOverlays, level: .aboveLabels)
        }
        mapView.removeOverlays(old)
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        guard let line = overlay as? SectionPolyline else { return nil }
        let renderer = MKPolylineRenderer(polyline: line)
        let dark = map?.model.isDark == true
        renderer.lineCap = .round
        if line.casing {
            renderer.strokeColor = dark ? UIColor(red: 17 / 255, green: 20 / 255, blue: 26 / 255, alpha: 0.85) : UIColor.white.withAlphaComponent(0.9)
            renderer.lineWidth = line.reach ? 4.5 : 6
        } else if line.reach {
            renderer.strokeColor = line.refused ? .systemRed : .systemBlue
            renderer.lineWidth = line.refused ? 2.5 : 1.5
            renderer.lineCap = .butt
            renderer.lineDashPattern = [7, 6]
        } else {
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 2.5
        }
        return renderer
    }

    func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        guard let handle = annotation as? SectionHandle else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: SectionHandleView.reuse, for: handle) as? SectionHandleView
        view?.configure(handle, dark: map?.model.isDark == true,
                        pulled: { [weak self] in self?.pull(handle, to: $0) }, rested: { [weak self] in self?.rest() })
        return view
    }

    // MARK: - Fetching

    /// The moment the timeline's step asks the section for (`momentFor`).
    private func moment() -> (at: Date, observed: Bool)? {
        guard let map else { return nil }
        return SectionRules.moment(shown: map.player.step, newest: map.model.window == nil ? map.player.timeline.now : nil)
    }

    private func schedule() {
        guard hasLine else { return }
        timer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fetch() }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SectionRules.settleSeconds, execute: work)
    }

    private func cancelFetch() {
        timer?.cancel()
        timer = nil
        generation += 1
        asked = ""
    }

    private func fetch() {
        guard hasLine, let map, let moment = moment() else { return }
        let url = map.endpoints.section(from: (from.coordinate.longitude, from.coordinate.latitude),
                                        to: (to.coordinate.longitude, to.coordinate.latitude), at: moment.at)
        guard url.absoluteString != asked else { return }
        asked = url.absoluteString
        generation += 1
        let generation = generation
        panel.observed = moment.observed
        guard SectionRules.fits(from: from.coordinate.lonLat, to: to.coordinate.lonLat) else {
            panel.show(nil, unfit: true)
            return
        }
        guard SectionRules.kept(moment.at, now: Date()) else {
            panel.show(nil, gone: true)
            return
        }
        panel.wait()
        map.fetch(url) { [weak self] data, status in
            guard let self, self.generation == generation else { return }
            if status == SectionRules.gone {
                self.panel.show(nil, gone: true)
            } else if let data, let section = try? SectionRules.decode(data) {
                self.panel.show(section)
            } else {
                self.asked = ""
                self.panel.show(nil, failed: true)
            }
        }
    }
}

/// One end of the line, A or B.
final class SectionHandle: NSObject, MKAnnotation {
    enum End { case from, to }
    let end: End
    @objc dynamic var coordinate = CLLocationCoordinate2D()

    init(end: End) {
        self.end = end
    }

    var letter: String { end == .from ? "A" : "B" }
}

/// The line or the ring it can end within, or the casing under either.
final class SectionPolyline: MKPolyline {
    var casing = false
    var reach = false
    /// A ring a point outside was asked for.
    var refused = false
}

private extension CLLocationCoordinate2D {
    /// As SectionRules takes a point.
    var lonLat: (lon: Double, lat: Double) { (longitude, latitude) }
}

/// A handle a finger can take hold of: a disc labelled A or B that follows
/// a drag at once, ahead of the map's own pan.
final class SectionHandleView: MKAnnotationView, UIGestureRecognizerDelegate {
    static let reuse = "sectionHandle"
    private let disc = UILabel()
    private var pulled: ((CLLocationCoordinate2D) -> Void)?
    private var rested: (() -> Void)?
    private lazy var pan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.delegate = self
        return pan
    }()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // A thumb's hit region around a 22 pt disc.
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        disc.frame = CGRect(x: 11, y: 11, width: 22, height: 22)
        disc.layer.cornerRadius = 11
        disc.layer.masksToBounds = true
        disc.layer.borderWidth = 2.5
        disc.textAlignment = .center
        disc.font = .systemFont(ofSize: 11, weight: .semibold)
        disc.textColor = .white
        disc.backgroundColor = .systemBlue
        addSubview(disc)
        addGestureRecognizer(pan)
        displayPriority = .required
        zPriority = .max
        canShowCallout = false
        collisionMode = .circle
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ handle: SectionHandle, dark: Bool, pulled: @escaping (CLLocationCoordinate2D) -> Void, rested: @escaping () -> Void) {
        annotation = handle
        self.pulled = pulled
        self.rested = rested
        disc.text = handle.letter
        disc.layer.borderColor = (dark ? UIColor(red: 17 / 255, green: 20 / 255, blue: 26 / 255, alpha: 0.85) : UIColor.white.withAlphaComponent(0.9)).cgColor
        accessibilityLabel = CoreStrings.t("section.title") + ", " + handle.letter
        accessibilityIdentifier = "nativeMap.section.\(handle.letter)"
    }

    @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
        guard let mapView = superview?.superview as? MKMapView ?? enclosingMap() else { return }
        switch recognizer.state {
        case .began:
            UISelectionFeedbackGenerator().selectionChanged()
            mapView.isScrollEnabled = false
        case .changed:
            pulled?(mapView.convert(recognizer.location(in: mapView), toCoordinateFrom: mapView))
        default:
            mapView.isScrollEnabled = true
            rested?()
        }
    }

    private func enclosingMap() -> MKMapView? {
        var view = superview
        while let current = view, !(current is MKMapView) { view = current.superview }
        return view as? MKMapView
    }

    // The map's gestures wait while a handle is held.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view !== self
    }
}

/// The bar while the second end is awaited (core's `SectionHint.svelte`):
/// what the next tap does, why the last one placed nothing, and the way out.
@MainActor
final class SectionHintState: ObservableObject {
    @Published var dark = false
    /// The last tap was further from the first end than a section goes.
    @Published var tooFar = false
    var cancel: () -> Void = {}

    var title: String { CoreStrings.t(tooFar ? "section.placing.too_far" : "section.placing.title") }
    var detail: String {
        tooFar ? CoreStrings.t("section.placing.too_far_sub", ["max": Int(SectionRules.maxM / 1000)]) : CoreStrings.t("section.placing.sub")
    }
}

struct SectionHintBar: View {
    @ObservedObject var state: SectionHintState

    var body: some View {
        let theme = ChromeTheme(dark: state.dark)
        // Never empty: a host laid out at zero size does not grow back.
        ZStack {
            Color.clear.frame(height: 54)
            SwipeDock(action: CoreStrings.t("hide"), theme: theme, height: 54, strong: true, dismiss: state.cancel) {
                HStack(spacing: 10) {
                    Text("A")
                        .scaledFont(11, weight: .semibold, relativeTo: .caption2)
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color(uiColor: state.tooFar ? .systemRed : .systemBlue), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.title)
                            .scaledFont(13, weight: .bold, relativeTo: .footnote)
                            .foregroundStyle(theme.text)
                        Text(state.detail)
                            .scaledFont(12, relativeTo: .caption)
                            .foregroundStyle(theme.text2)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button(action: state.cancel) {
                        Image(systemName: "xmark")
                            .scaledFont(13, weight: .semibold, relativeTo: .footnote)
                            .foregroundStyle(theme.text3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(CoreStrings.t("section.placing.cancel"))
                    .accessibilityIdentifier("nativeMap.section.cancel")
                }
                .padding(.leading, 14)
                .padding(.trailing, 2)
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, ChromeTheme.gutter)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nativeMap.section.hint")
    }
}
