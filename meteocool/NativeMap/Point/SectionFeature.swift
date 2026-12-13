//
//  SectionFeature.swift
//  meteocool
//
//  The cross-section, end to end (core's `lib/SectionManager.ts`,
//  `layers/sectionLine.ts`, `SectionHint.svelte`): the line on the map, the
//  handles that move it, the bar while its second end is awaited, and the
//  sections fetched for it, which its panel plays (SectionPanel.swift).
//
//  A section has a longest line, and the map never draws a longer one: the
//  ring around the first end shows how far it reaches, a tap outside it
//  places nothing and the bar says why, and a handle pulled further stops
//  there.
//
//  A line opens at the step the map is on, and from there the panel keeps
//  its own time (SectionReel.swift): its play button and scrubber move the
//  section and not the map, and the map's player leaves the section where it
//  is.
//
//  In the corner panel, beside the map rather than over it, the reader can
//  tie the two together (`sectionSync`). Whichever is moved or played, the
//  other goes along. Played from the panel the section leads: the map shows
//  each step as the section does, so it stays in the past. Played from the
//  map it runs as ever, and the section stays on its newest step while the
//  map is in the forecast.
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
    /// The lookups of what is at either end.
    private var naming: [SectionHandle.End: Task<Void, Never>] = [:]
    private lazy var reel = SectionReel<CrossSection>(
        load: { [weak self] step, answer in self?.load(step, answer) },
        publish: { [weak self] state in
            self?.panel.show(state)
            self?.lead(state)
        })
    /// Whether the panel is playing and the map goes along with it.
    private var leading = false
    private static let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    private static let syncKey = "nativeMap.sectionSync"
    private var observers = Set<AnyCancellable>()

    func attach(to map: NativeMapContext) {
        self.map = map
        map.mapView.register(SectionHandleView.self, forAnnotationViewWithReuseIdentifier: SectionHandleView.reuse)
        let drawer = MapDrawer(map: map, owner: "section", half: 0.46)
        drawer.onClose = { [weak self] in self?.close() }
        self.drawer = drawer
        hint.cancel = { [weak self] in self?.close() }
        hint.dark = map.model.isDark
        let host = map.addToDock(SectionHintBar(state: hint))
        host.isHidden = true
        hintHost = host
        panel.retry = { [weak self] in self?.reel.retry() }
        panel.playPause = { [weak self] in self?.playPause() }
        panel.seek = { [weak self] step in self?.seek(step) }
        panel.synced = Self.defaults?.bool(forKey: Self.syncKey) ?? false
        panel.setSynced = { [weak self] in self?.setSynced($0) }
        panel.close = { [weak self] in self?.close() }
        panel.about = { [weak self] code in self?.map?.model.site.about?(code) }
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
        // A newer observation: the panel's player has it too. Read once the player has.
        map.player.$timeline
            .sink { [weak self] _ in DispatchQueue.main.async { self?.newestDidChange() } }
            .store(in: &observers)
        // The map's player moved, started or stopped: read once it has.
        map.player.$index.map { _ in }.merge(with: map.player.$playing.map { _ in })
            .sink { [weak self] in DispatchQueue.main.async { self?.followMap() } }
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
        timer?.cancel()
        reel.clear()
        removeLine()
        placing = coordinate
        map.model.sectionOpen = true
        showHandle(from, at: coordinate)
        showReach(around: coordinate, refused: false)
        hint.tooFar = false
        hintHost?.isHidden = false
        UIAccessibility.post(notification: .layoutChanged, argument: hintHost)
        // The radars around the first end read now, so the line's near half
        // is warm by the time its other end is placed: a short section there,
        // whose answer nobody looks at.
        if let step = SectionRules.openingStep(steps(), shown: map.player.step) {
            let east = SectionRules.eastOf((coordinate.longitude, coordinate.latitude), km: SectionRules.warmKm)
            map.fetch(map.endpoints.section(from: (coordinate.longitude, coordinate.latitude), to: east,
                                            at: Date(timeIntervalSince1970: TimeInterval(step)))) { _, _ in }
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
        name(from)
        name(to)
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
            name(handle)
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
        reel.pause()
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
            : CGRect(x: 0, y: view.bounds.height * (1 - drawer.half), width: view.bounds.width, height: view.bounds.height * drawer.half)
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
        timer?.cancel()
        placing = nil
        hintHost?.isHidden = true
        removeLine()
        drawer?.close()
        reel.clear()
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
        if !SectionRules.windowHasSections(end: window?.end, now: Date()) {
            closeForAnother()
        } else if hasLine {
            // Other steps, from where the map opens.
            reel.clear()
            schedule()
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        reel.pause()
    }

    // MARK: - The two players

    /// Whether the map's player and the panel's go together: asked for, and
    /// the panel beside the map rather than over it.
    private var tied: Bool { panel.synced && drawer?.wide == true }

    /// The panel's play button: while the map plays and the section goes
    /// along, it stops the map.
    private func playPause() {
        guard let player = map?.player else { return }
        if tied, !leading, player.playing { return player.goAlong(to: nil, playing: false) }
        if !panel.reel.playing { leading = tied }
        reel.toggle()
    }

    /// The panel's scrubber.
    private func seek(_ step: Int) {
        leading = false
        reel.seek(step)
        if tied { map?.player.goAlong(to: step, playing: false) }
    }

    /// The panel's switch. Tied together, the section goes along with a map
    /// that plays, else the map comes to the section; apart again, both
    /// stand still if the two were playing as one.
    private func setSynced(_ on: Bool) {
        panel.synced = on
        Self.defaults?.set(on, forKey: Self.syncKey)
        guard let player = map?.player, reel.step > 0 else { return }
        if !tied {
            if leading { reel.pause() } else if reel.riding { reel.follow(reel.step, running: false) }
        } else if panel.reel.playing {
            leading = true
            player.goAlong(to: reel.step, playing: true)
        } else if player.playing {
            followMap()
        } else {
            player.goAlong(to: reel.step, playing: false)
        }
    }

    /// The reel moved: the map with it, while the panel is what plays.
    private func lead(_ state: ReelState<CrossSection>) {
        guard leading else { return }
        leading = state.playing
        map?.player.goAlong(to: state.step > 0 ? state.step : nil, playing: state.playing)
    }

    private func followMap() {
        guard reel.step > 0, let player = map?.player else { return }
        guard tied else {
            // No longer beside the map: the window was made narrow.
            if reel.riding { reel.follow(reel.step, running: false) }
            return
        }
        if leading {
            // Its own steps coming back; stopped over there, it stops here.
            if player.playing { return }
            leading = false
        }
        guard let step = player.step else { return }
        reel.follow(step, running: player.playing)
    }

    // MARK: - The line and its handles

    /// Looks up what is at an end, for the panel, once it has rested: no
    /// name while it is pulled, at sea or offline.
    private func name(_ handle: SectionHandle) {
        let end = handle.end, at = handle.coordinate
        naming[end]?.cancel()
        setName(nil, at: end)
        naming[end] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SectionRules.nameSeconds))
            guard !Task.isCancelled else { return }
            let name = await ReverseGeocoder.shared.name(latitude: at.latitude, longitude: at.longitude, language: CoreStrings.language,
                                                         channel: "section-\(handle.letter)")
            guard !Task.isCancelled else { return }
            self?.setName(name, at: end)
        }
    }

    private func setName(_ name: String?, at end: SectionHandle.End) {
        switch end {
        case .from where panel.fromName != name: panel.fromName = name
        case .to where panel.toName != name: panel.toName = name
        default: break
        }
    }

    private func showHandle(_ handle: SectionHandle, at coordinate: CLLocationCoordinate2D) {
        handle.coordinate = coordinate
        guard let mapView = map?.mapView, !handlesShown.contains(handle.end) else { return }
        handlesShown.insert(handle.end)
        mapView.addAnnotation(handle)
    }

    private func removeLine() {
        hasLine = false
        naming.values.forEach { $0.cancel() }
        naming = [:]
        setName(nil, at: .from)
        setName(nil, at: .to)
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

    /// The steps the panel's player has now (`sectionSteps`).
    private func steps() -> [Int] {
        guard let map else { return [] }
        return SectionRules.steps(window: map.model.window.map { ($0.start, $0.end) }, newest: map.player.timeline.now, now: Date())
    }

    private func newestDidChange() {
        guard hasLine, let map, map.model.window == nil else { return }
        if reel.step > 0 { reel.extend(steps()) } else { schedule() }
    }

    private func schedule() {
        guard hasLine else { return }
        timer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fetch() }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SectionRules.settleSeconds, execute: work)
    }

    /// The line as it now lies, at the step the panel was on, or the map's for a new one.
    private func fetch() {
        guard hasLine, let map else { return }
        guard SectionRules.fits(from: from.coordinate.lonLat, to: to.coordinate.lonLat) else {
            reel.clear()
            panel.refuse(.unfit)
            return
        }
        let steps = steps()
        guard let opening = SectionRules.openingStep(steps, shown: reel.step > 0 ? reel.step : map.player.step) else {
            // A window whose last kept step has aged out meanwhile.
            if map.model.window != nil {
                reel.clear()
                panel.refuse(.gone)
            }
            return
        }
        reel.show(steps, at: opening)
    }

    private func load(_ step: Int, _ answer: @escaping @MainActor (ReelAnswer<CrossSection>) -> Void) {
        guard let map else { return }
        map.fetch(map.endpoints.section(from: from.coordinate.lonLat, to: to.coordinate.lonLat,
                                        at: Date(timeIntervalSince1970: TimeInterval(step)))) { data, status in
            if status == SectionRules.gone {
                answer(.gone)
            } else if let data, let section = try? SectionRules.decode(data) {
                answer(.frame(section))
            } else if let status, SectionRules.busy.contains(status) {
                answer(.busy)
            } else {
                answer(.failed)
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
