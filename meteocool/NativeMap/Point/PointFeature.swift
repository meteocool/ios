//
//  PointFeature.swift
//  meteocool
//
//  A hold on the radar map and what it leads to: the menu (core's
//  `PointMenu.svelte`), the inspected point and its ring
//  (`inspectLatLon`), a link to the place, and the model comparison
//  (`lib/modelCompare.ts`).
//

import Combine
import MapKit
import SwiftUI
import UIKit

@MainActor
final class PointFeature: NativeMapFeature {
    private weak var map: NativeMapContext?
    private var overlay: PointMenuOverlay?
    private var menu: PointMenuModel?
    private var menuAt: CLLocationCoordinate2D?
    private let ring = InspectedPointAnnotation()
    private var ringShown = false
    private var compare: ModelCompareDrawer?
    private var outlook: DryOutlookDock?
    private var observers = Set<AnyCancellable>()

    func attach(to map: NativeMapContext) {
        self.map = map
        map.mapView.register(InspectRingView.self, forAnnotationViewWithReuseIdentifier: InspectRingView.reuse)
        compare = ModelCompareDrawer(map: map)
        outlook = DryOutlookDock(map: map) { [weak self] coordinate, hours in self?.openCompare(at: coordinate, hours: hours) }
        map.model.$point
            .sink { [weak self] point in DispatchQueue.main.async { self?.showRing(point) } }
            .store(in: &observers)
        // A storm tapped, or another map: the question is somewhere else.
        map.model.$selectedStorm
            .sink { [weak self] storm in
                guard storm != nil else { return }
                DispatchQueue.main.async {
                    self?.closeMenu()
                    self?.compare?.close()
                }
            }
            .store(in: &observers)
        map.player.$playing
            .sink { [weak self] playing in if playing { DispatchQueue.main.async { self?.compare?.close() } } }
            .store(in: &observers)
        // One sheet at a time: a cross-section or a station opened puts the comparison away.
        map.model.sheetOpened
            .sink { [weak self] owner in if owner != "compare" { self?.compare?.close() } }
            .store(in: &observers)
    }

    // MARK: - The hold

    func didLongPress(at coordinate: CLLocationCoordinate2D) -> Bool {
        // A point's reading and outlook are live only: in a past window the
        // hold offers the cross-section alone, where the window has one.
        guard let map, map.model.capability == .radar,
              map.model.window == nil || SectionFeature.offered(on: map, at: coordinate) else { return false }
        openMenu(at: coordinate)
        return true
    }

    func windowDidChange(_ window: RadarWindow?) {
        closeMenu()
    }

    func regionWillChange() {
        // The point is under the finger that held it; once the map moves it is not.
        closeMenu()
    }

    func capabilityDidChange(_ capability: NativeMapModel.Capability) {
        closeMenu()
        if capability != .radar { compare?.close() }
        showRing(map?.model.point)
    }

    func stop() {
        closeMenu()
    }

    private func openMenu(at coordinate: CLLocationCoordinate2D) {
        guard let map else { return }
        closeMenu()
        // A storm's selection and a point's menu do not stand together.
        map.model.selectedStorm = nil
        let point = map.mapView.convert(coordinate, toPointTo: map.view)
        let live = map.model.window == nil
        let arAvailable = map.host?.arAvailable == true && live
        let section = SectionFeature.offered(on: map, at: coordinate)
        // Laid out once in a throwaway host for its height at this text size.
        let reading = map.model.site.read(coordinate)
        let probeMenu = PointMenuModel(placement: .init(below: false, side: .center, lean: 0), shareAvailable: live,
                                       onRadar: {}, onForecast: {}, onShare: {}, onAR: arAvailable ? {} : nil,
                                       onSection: section ? {} : nil, pointRows: live)
        probeMenu.siteReading = reading
        let probe = UIHostingController(rootView: PointMenuView(menu: probeMenu).chromeTypeSize())
        // Without the map's safe area, which would otherwise count in its height.
        probe.safeAreaRegions = []
        probe.view.frame = map.view.bounds
        map.view.addSubview(probe.view)
        let menuHeight = probe.sizeThatFits(in: CGSize(width: PointMenuLayout.maxWidth, height: map.view.bounds.height)).height
        probe.view.removeFromSuperview()
        let safe = map.view.safeAreaInsets
        // The map's foot: the top of the player or a radar's tray, which set
        // the map's bottom margin 8 pt above themselves.
        let foot = map.view.bounds.height - safe.bottom - max(0, map.mapView.layoutMargins.bottom - 8)
        let placement = PointMenuLayout.placement(x: point.x, y: point.y, width: map.view.bounds.width, shareAvailable: live,
                                                  menuHeight: menuHeight, safeTop: safe.top, bottom: foot)
        let menu = PointMenuModel(placement: placement, shareAvailable: live,
                                  onRadar: { [weak self] in self?.inspect(coordinate) },
                                  onForecast: { [weak self] in
                                      self?.closeMenu()
                                      self?.openCompare(at: coordinate, hours: 24)
                                  },
                                  onShare: { [weak self] in self?.sharePoint(coordinate) },
                                  onAR: arAvailable ? { [weak self] in self?.openAR(at: coordinate) } : nil,
                                  onSection: section ? { [weak self] in self?.startSection(at: coordinate) } : nil,
                                  pointRows: live)
        menu.siteReading = reading
        let overlay = PointMenuOverlay(frame: map.view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onClose = { [weak self] in self?.closeMenu() }
        let host = UIHostingController(rootView: PointMenuView(menu: menu).chromeTypeSize().environment(\.colorScheme, map.model.isDark ? .dark : .light))
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        map.view.addSubview(overlay)
        overlay.place(host.view, at: point, placement: placement)
        overlay.becomeFirstResponder()
        self.overlay = overlay
        self.menu = menu
        menuAt = coordinate
        // The app's buttons in the top corner can be under it; they go while it is up.
        map.model.covers.insert("pointMenu")
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
        let language = CoreStrings.language
        Task { [weak self, weak menu] in
            let name = await ReverseGeocoder.shared.name(latitude: coordinate.latitude, longitude: coordinate.longitude, language: language)
            guard let self, let menu, self.menu === menu else { return }
            menu.place = name
        }
    }

    private func closeMenu() {
        guard let overlay else { return }
        self.overlay = nil
        menu = nil
        menuAt = nil
        map?.model.covers.remove("pointMenu")
        UIView.animate(withDuration: 0.12, animations: { overlay.alpha = 0 }) { _ in overlay.removeFromSuperview() }
    }

    /// "Cross-section": the line starts here, and the next tap ends it (`startSectionAt`).
    private func startSection(at coordinate: CLLocationCoordinate2D) {
        closeMenu()
        WhatsNewStore.shared.seen(.section)
        map?.model.sectionStart.send(coordinate)
    }

    // MARK: - The inspected point

    /// "Radar": the bars and the readings are for the point now (`inspectLatLon`).
    private func inspect(_ coordinate: CLLocationCoordinate2D) {
        closeMenu()
        guard let map else { return }
        map.model.point = coordinate
        map.radar.selectPoint(coordinate)
    }

    private func showRing(_ point: CLLocationCoordinate2D?) {
        guard let mapView = map?.mapView else { return }
        let wanted = point != nil && map?.model.capability == .radar
        if let point { ring.coordinate = point }
        if wanted != ringShown {
            ringShown = wanted
            if wanted { mapView.addAnnotation(ring) } else { mapView.removeAnnotation(ring) }
        }
    }

    func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        annotation === ring ? mapView.dequeueReusableAnnotationView(withIdentifier: InspectRingView.reuse, for: annotation) : nil
    }

    /// "View in AR": the AR view, with a marker standing on the point.
    private func openAR(at coordinate: CLLocationCoordinate2D) {
        closeMenu()
        map?.host?.openAR(marking: ARMarker(latitude: coordinate.latitude, longitude: coordinate.longitude,
                                            altitude: nil, source: .map))
    }

    // MARK: - Links

    /// A link to the map on the point, with its precipitation open, as
    /// "Radar" opens it here.
    private func sharePoint(_ coordinate: CLLocationCoordinate2D) {
        guard let map else { return }
        let source = overlay?.card
        let place = menu?.place
        map.shareMap(title: place.map { CoreStrings.t("share.title_about", ["subject": $0]) } ?? CoreStrings.t("share.title"),
                     source: source, center: coordinate,
                     extra: ["point": PointLink.pair(latitude: coordinate.latitude, longitude: coordinate.longitude)])
        closeMenu()
    }

    func open(_ link: [String: String]) -> Bool {
        guard let map else { return false }
        if let pair = PointLink.parsePair(link["point"]) {
            let coordinate = CLLocationCoordinate2D(latitude: pair.latitude, longitude: pair.longitude)
            map.model.point = coordinate
            map.radar.selectPoint(coordinate)
        }
        // The model comparison's drawer, on whichever map it was opened over;
        // a storm's sheet is the one it would take, so not beside one.
        let selection = link["storm"] != nil || link["cell"] != nil || link["cloud"] != nil
        if let pair = PointLink.parsePair(link["compare"]), !selection {
            whenOnScreen { [weak self] in
                self?.openCompare(at: CLLocationCoordinate2D(latitude: pair.latitude, longitude: pair.longitude), hours: 24)
            }
        }
        return false
    }

    /// Runs once the map is in a window: a link opens before it is, and a
    /// phone's drawer is a sheet that cannot be presented from off screen.
    private func whenOnScreen(tries: Int = 60, _ action: @escaping @MainActor () -> Void) {
        guard let map else { return }
        if map.view.window != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated(action) }
        } else if tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated { self?.whenOnScreen(tries: tries - 1, action) }
            }
        }
    }

    func linkParameters() -> [String: String] {
        var out: [String: String] = [:]
        if let point = map?.model.point { out["point"] = PointLink.pair(latitude: point.latitude, longitude: point.longitude) }
        if let at = compare?.at, map?.model.selectedStorm == nil { out["compare"] = PointLink.pair(latitude: at.latitude, longitude: at.longitude) }
        return out
    }

    // MARK: - Model comparison

    private func openCompare(at coordinate: CLLocationCoordinate2D, hours: Int) {
        guard let map else { return }
        map.model.selectedStorm = nil
        map.model.sheetOpened.send("compare")
        compare?.open(latitude: coordinate.latitude, longitude: coordinate.longitude, hours: hours)
    }

    func wake() {
        compare?.wake()
        outlook?.wake()
    }

    func tick() { wake() }

    func stepDidChange(_ step: RadarStep) {
        outlook?.update()
    }
}
