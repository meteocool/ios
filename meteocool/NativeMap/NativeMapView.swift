//
//  NativeMapView.swift
//  meteocool
//
//  The radar map drawn with MapKit instead of core's web map (`Map.svelte`,
//  padded by the tray): the reader's stored choices and a link's, held for
//  the visit (`lib/Settings.ts`, `settingsOverride.test.ts`), the base map
//  (`lib/baseLayers.ts`; a withdrawn one follows the system,
//  `withdrawnMaps.test.ts`; the satellite imagery of `layers/satellite.ts`
//  is Apple's), the link to what is on screen
//  (`lib/urlState.ts`), and waking (`lib/wakeup.ts`).
//

import Combine
import MapKit
import SwiftUI
import UIKit

/// core's flat radar map, native: Apple's base map, the radar composite
/// with its five-minute steps from two hours back to two ahead, and the
/// parts drawn over it (`NativeMapFeature`), kept live over core's socket.
///
/// `ViewController` keeps its controls, location button and sheets, and
/// shows this in place of the web view while the native map is on
/// (`nativeMap` in Settings).
@MainActor
final class NativeMapView: UIView, MKMapViewDelegate, NativeMapContext, UIGestureRecognizerDelegate {
    /// Where the map opens without a link or a location (core's `latLonZ` default).
    static let defaultView = NativeMapLink(latitude: 49.0, longitude: 11.0, zoom: 6)
    /// The stored switch that puts this map in place of the web view.
    static let settingKey = "nativeMap"

    let mapView = MKMapView()
    let model = NativeMapModel()
    let radar: RadarEngine
    var player: RadarPlayer { radar.player }
    private(set) var endpoints = NativeMapEndpoints.of(.current)
    weak var host: NativeMapHost?

    private let socket: RadarSocket
    private(set) var features: [NativeMapFeature] = []
    private var chrome: [UIView] = []
    /// The discs under the logo and the logbook (`addToLeftColumn`).
    private let leftColumn = UIStackView()
    /// Data Licenses' line, on Apple's Legal link's (`layoutSubviews`).
    private var licencesLine: NSLayoutConstraint?
    private var bottomChrome: UIView?
    private var stripsChrome: UIView?
    private var otherChrome: UIView?
    /// What the app's own card under the top line shares its place with (`makeRoom`).
    private weak var pillChrome: UIView?
    private weak var backFrom3DChrome: UIView?
    private weak var toastChrome: UIView?
    private var cardRoom: [NSLayoutConstraint] = []
    private var cardUnderBack: NSLayoutConstraint?
    /// The dock stands on the radar's tray, or on another map's bar.
    private var dockOnTray: NSLayoutConstraint?
    private var dockOnOther: NSLayoutConstraint?
    /// The bars above the tray, bottom up: an open radar's card, core's
    /// strips, then the parts' bars (a storm's hint), each hidden while it
    /// has nothing to say; the stations' picker over them all.
    private let dock = PassthroughStack()
    private var dockMoving = false
    /// Kept at the top of the dock: the stations' picker, which says how the
    /// map is read, over the strips and hints about the map (core's
    /// `StationPicker.svelte`).
    private weak var dockTop: UIView?
    let monitor = ConnectionMonitor()
    let notices = NoticeState()
    /// What the backend judges late (`/v3/status`), while it can be trusted.
    let statusFeed: StatusFeed
    /// The backend's verdict set the radar's staleness: when it lapses, the
    /// map's own rule judges again from what it finds then.
    private var judgedByServer = false
    /// A socket gone this long is down (core's `SOCKET_DOWN_AFTER_MS`); while
    /// it is, the map asks every minute for what it would have been told of.
    static let socketDownAfter: TimeInterval = 30
    static let socketDownRefresh: TimeInterval = 60
    private var socketDownTimer: Timer?
    private var socketDownTick: Timer?
    let productScans = ProductScans()
    private let chromeState = ChromeState()
    private let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    private var ticker: Timer?
    private var started = false
    private var placed = false
    private var pendingView: NativeMapLink?
    private var lastRotation: Bool?
    private var observers = Set<AnyCancellable>()
    /// The place the title's name was last asked for ("p" a point, "u" your
    /// own position, then three decimals), and the newest ask.
    private var placeAsked: String?
    private var placeToken = 0

    init() {
        radar = RadarEngine(mapView: mapView, endpoints: endpoints,
                            palette: UserDefaults(suiteName: "group.org.frcy.app.meteocool")?.string(forKey: "radarColorMapping") ?? "classic")
        socket = RadarSocket(host: endpoints.api)
        statusFeed = StatusFeed(url: endpoints.status)
        super.init(frame: .zero)
        configureMap()
        configureChrome()
        configureGestures()

        radar.onStep = { [weak self] _ in self?.stepChanged() }
        radar.onSeries = { [weak self] series in
            guard let self else { return }
            self.model.serverTime = Date(timeIntervalSince1970: TimeInterval(series.serverTime))
            // A fresh series answers the map's own staleness, not the backend's verdict.
            if self.statusFeed.trusted == nil {
                self.model.stale = false
                self.radar.stale = false
            }
            self.updateCoverage()
        }
        radar.onCoverage = { [weak self] in self?.stepChanged() }
        radar.onGaveUp = { [weak self] product in self?.gaveUp(product) }
        radar.onWindowRefused = { [weak self] _ in self?.windowRefused() }
        monitor.radarStale = { [weak self] in self?.model.stale ?? false }
        monitor.statusTrusted = { [weak self] in self?.statusFeed.trusted != nil }
        statusFeed.fetch = { [weak self] url, done in self?.fetch(url, done) }
        statusFeed.onChange = { [weak self] in self?.updateStatus() }
        monitor.newestProcessed = { [weak self] in self?.radar.processedTimes ?? (nil, nil) }
        // A slow or data-saving connection fetches less ahead (`preloadMode`).
        monitor.$slow.removeDuplicates().sink { [weak self] slow in self?.radar.slow = slow }.store(in: &observers)
        observeSettings()
        socket.onEvent = { [weak self] name, data in self?.socketEvent(name, data) }
        socket.onReconnect = { [weak self] in self?.wake() }
        socket.onConnection = { [weak self] connected in self?.socketConnection(connected) }

        for feature in Self.makeFeatures() { add(feature) }
        applySettings()
        #if DEBUG || FRAME_TIMING
        // A view and frame to open at, to hold the map against core's:
        // `MC_NATIVE_MAP_LINK='?latLonZ=45.8,4.6,7'` (devicectl's
        // `--environment-variables` on a phone).
        if let search = ProcessInfo.processInfo.environment["MC_NATIVE_MAP_LINK"] { open(search: search) }
        #endif
        #if DEBUG
        // And a position of the user's own (`MC_USER_LOCATION='48.14,11.58'`),
        // held whatever Core Location says: UI tests of what is shown for it.
        if let pair = ProcessInfo.processInfo.environment["MC_USER_LOCATION"]?.split(separator: ","), pair.count == 2,
           let latitude = Double(pair[0]), let longitude = Double(pair[1]) {
            heldLocation = CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), altitude: 0,
                                      horizontalAccuracy: 30, verticalAccuracy: -1, timestamp: Date())
            showLocation(heldLocation, zoom: false, focus: false)
        }
        #endif
        // Nothing to keep live in the background; `ViewController` starts
        // it again when the app is active.
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NativeMapView, _: UITraitCollection) in
            view.appearanceChanged()
        }
        model.$covers
            .sink { [weak self] covers in self?.host?.mapCovered(!covers.isEmpty, by: "nativeMap") }
            .store(in: &observers)
        model.$panels
            .sink { [weak self] panels in self?.host?.mapPanelOpen(!panels.isEmpty) }
            .store(in: &observers)
        model.site.$view
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateCredits() } }
            .store(in: &observers)
        model.$cloudCredits.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateCredits() } }
            .store(in: &observers)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The parts of the map, bottom to top.
    private static func makeFeatures() -> [NativeMapFeature] {
        let storms = StormMarks()
        // Before the storms: a tap past an open radar's reach closes it, and
        // only it, unless it lands on a storm.
        let sites = SiteSweeps(motion: { [weak storms] in
            storms?.store.selection.flatMap(StormSelect.motionOf).map { StormMotion(speedMs: $0.speedMs, headingDeg: $0.headingDeg) }
        }, stormName: { [weak storms] in
            guard let selection = storms?.store.selection else { return nil }
            let t: StormTranslate = { CoreStrings.t($0, $1) }
            if let place = StormRules.placementLabel(selection.cell?.placement ?? selection.summary?.properties.placement, t, style: .short) {
                return place
            }
            guard StormSelect.knowsSeverity(selection) else { return CoreStrings.t("storm.storm_label.unclassed") }
            return CoreStrings.t("storm.storm_label.\(StormRules.bandNames[StormSelect.severityOf(selection) ?? 0])")
        }, hitsStorm: { [weak storms] point in storms?.hits(point) ?? false })
        // A tap on a mesocyclone opens the storm it turns in.
        let mesocyclones = MesocycloneMarks(openStorm: { [weak storms] at in storms?.openStorm(atMesocyclone: at) ?? false })
        // One of the three at a time in the dock.
        let reports = ReportsLayer(), groundReports = GroundReports(), flash = FlashToBang()
        reports.onOpen = { [weak groundReports, weak flash] in groundReports?.close(); flash?.close() }
        groundReports.onOpen = { [weak reports, weak flash] in reports?.closeCard(); flash?.close() }
        flash.onOpen = { [weak reports, weak groundReports] in reports?.closeCard(); groundReports?.close() }
        return [SectionFeature(), PrecipTypesMap(), CloudsMap(), LightningMap(), SnowOverlay(), LightningMarks(), mesocyclones, StationMarks(), sites, storms, CloudHints(),
                MotionArrows(), reports, PointFeature(), groundReports, flash, RadarWash(), ThreeDMap()]
    }

    /// Adds a part; it is attached at once.
    func add(_ feature: NativeMapFeature) {
        features.append(feature)
        feature.attach(to: self)
    }

    @objc private func enteredBackground() {
        stop()
    }

    private func configureMap() {
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = self
        mapView.isPitchEnabled = false
        mapView.showsScale = false
        mapView.showsCompass = true
        mapView.pointOfInterestFilter = .excludingAll
        mapView.accessibilityIdentifier = "nativeMap"
        // Labels and roads' names above the radar, as core raises them.
        mapView.addOverlay(radar.overlay, level: .aboveRoads)
        addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: topAnchor),
            mapView.bottomAnchor.constraint(equalTo: bottomAnchor),
            mapView.leadingAnchor.constraint(equalTo: leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// The SwiftUI controls over the map, each in its own host so the map
    /// keeps every touch that misses them: the tray at the bottom, the strips
    /// above it, "Back to now" above those, the status pill on the top line,
    /// and toasts under it; under them all, a past window's frame.
    private func configureChrome() {
        // Round the map below the status bar, under every control, taking no touches.
        let frame = addChrome(ArchiveFrame(model: model))
        frame.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            frame.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            frame.bottomAnchor.constraint(equalTo: bottomAnchor),
            frame.leadingAnchor.constraint(equalTo: leadingAnchor),
            frame.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        let actions = TrayActions(showForMyLocation: { [weak self] in self?.clearPoint() },
                                  openProducts: { [weak self] in self?.openProducts() },
                                  openStormKey: { [weak self] in self?.openStormKey() },
                                  toggleStations: { [weak self] in
                                      guard let self else { return }
                                      self.setOn(.stations, !self.isOn(.stations))
                                  },
                                  openArchive: { [weak self] in self?.openArchive() })
        // Across from Apple's logo and Legal link and on their line, under the
        // other chrome; `layoutSubviews` keeps it there.
        let licences = addChrome(DataLicencesLink(model: model) { [weak self] in
            self?.host?.presentOverMap(DataLicencesViewController.sheet())
        })
        let licencesLine = licences.centerYAnchor.constraint(equalTo: bottomAnchor)
        self.licencesLine = licencesLine
        NSLayoutConstraint.activate([
            licences.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),
            licencesLine,
        ])

        let tray = addChrome(PlayerTray(player: player, model: model, actions: actions))
        // The tray sits half the home indicator's height above the bottom (`--mc-tray-bottom`).
        let trayBottom = tray.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -21)
        chromeState.trayBottom = trayBottom
        NSLayoutConstraint.activate([
            tray.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: ChromeTheme.gutter),
            tray.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -ChromeTheme.gutter),
            trayBottom,
        ])
        bottomChrome = tray

        // The other flat maps' bar, where the tray is.
        let other = addChrome(OtherMapTray(model: model))
        NSLayoutConstraint.activate([
            other.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: ChromeTheme.gutter),
            other.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -ChromeTheme.gutter),
            other.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -21),
        ])
        otherChrome = other

        dock.axis = .vertical
        dock.spacing = ChromeTheme.gutter
        dock.translatesAutoresizingMaskIntoConstraints = false
        dock.onLayout = { [weak self] in self?.dockMoved() }
        addSubview(dock)
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            dock.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
        dockOnTray = dock.bottomAnchor.constraint(equalTo: tray.topAnchor, constant: -ChromeTheme.gutter)
        dockOnOther = dock.bottomAnchor.constraint(equalTo: other.topAnchor, constant: -ChromeTheme.gutter)
        dockOnTray?.isActive = true
        // An open radar's controls, on the tray; the strips stand on them.
        let siteCard = addToDock(SiteSweepCard(state: model.site, model: model))
        siteCard.isHidden = true
        model.site.about = { [weak self] code in self?.openRadarInfo(code) }
        model.site.$mode
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak siteCard] open in
                DispatchQueue.main.async {
                    siteCard?.isHidden = !open
                    siteCard?.invalidateIntrinsicContentSize()
                }
            }
            .store(in: &observers)
        // Measured again as it grows or shrinks: the motion's editor, another
        // quantity's rows. A host keeps the size it was laid out at otherwise,
        // and what grows past it takes no touches.
        Publishers.Merge(model.site.$motionOpen.map { _ in () }, model.site.$mode.map { _ in () })
            .sink { [weak self, weak siteCard] in
                DispatchQueue.main.async {
                    siteCard?.invalidateIntrinsicContentSize()
                    self?.setNeedsLayout()
                }
            }
            .store(in: &observers)
        // The stations' parameter, over the radar's controls when both are up,
        // and over every strip and hint added after it.
        let stationCard = addToDock(StationPicker(model: model, state: model.stations,
                                                  hide: { [weak self] in self?.setOn(.stations, false) }))
        stationCard.isHidden = true
        dockTop = stationCard
        model.$layersOn.combineLatest(model.$capability)
            .map { on, capability in on.contains(.stations) && capability == .radar }
            .removeDuplicates()
            .sink { [weak stationCard] shown in
                DispatchQueue.main.async {
                    stationCard?.isHidden = !shown
                    stationCard?.invalidateIntrinsicContentSize()
                }
            }
            .store(in: &observers)
        let strips = addToDock(NoticeStrips(player: player, model: model, notices: notices))
        stripsChrome = strips
        notices.objectWillChange
            .sink { [weak self] in DispatchQueue.main.async { self?.updateChromeVisibility() } }
            .store(in: &observers)

        // Above whichever bars are up, as core counts the open strips and hints.
        let backHost = WeakView()
        let back = addChrome(BackToNowPill(player: player, model: model, site: model.site) { backHost.view?.invalidateIntrinsicContentSize() })
        backHost.view = back
        NSLayoutConstraint.activate([
            back.centerXAnchor.constraint(equalTo: centerXAnchor),
            back.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -ChromeTheme.gutter),
        ])

        let pillHost = WeakView()
        let pill = addChrome(PillHost(player: player, model: model, monitor: monitor, owner: self) {
            pillHost.view?.invalidateIntrinsicContentSize()
        })
        pillHost.view = pill
        pillChrome = pill
        // Centred, unless the logo's row of discs on the left reaches it on a
        // narrow phone: then it keeps to their right (`logoRowWidth`), and
        // left of the buttons on the right (a past window's tab, which is
        // wider): squeezed between them only then, its text cut short.
        // Centring is below its content's compression resistance, or the host
        // is squeezed to keep the centre and the capsule overflows it back to
        // the middle.
        let centred = pill.centerXAnchor.constraint(equalTo: centerXAnchor)
        centred.priority = .defaultLow
        pill.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        let clear = pill.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor,
                                                  constant: Self.logoRowWidth)
        let clearRight = pill.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor,
                                                        constant: -ChromeTheme.controlColumn)
        NSLayoutConstraint.activate([
            centred,
            clear,
            clearRight,
            pill.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: ChromeTheme.gutter),
        ])

        // The way back from a detour to the 3D map, under the top line's
        // middle: the line itself is the status pill's.
        let backFrom3D = addChrome(BackFrom3D(model: model, back: { [weak self] in self?.backFrom3D() }))
        backFrom3D.isHidden = true
        backFrom3DChrome = backFrom3D
        NSLayoutConstraint.activate([
            backFrom3D.centerXAnchor.constraint(equalTo: centerXAnchor),
            backFrom3D.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: Self.topLineHeight + ChromeTheme.gutter),
        ])
        model.$detour.map { $0 != nil }.combineLatest(model.$capability.map { $0 == .cells3d })
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { [weak self, weak backFrom3D] shown in
                DispatchQueue.main.async {
                    self?.cardUnderBack?.isActive = shown
                    backFrom3D?.isHidden = !shown
                    backFrom3D?.invalidateIntrinsicContentSize()
                }
            }
            .store(in: &observers)

        let toast = addChrome(ToastHost(model: model, state: chromeState))
        toastChrome = toast
        // Under the top line: the pill, or a window's tab and the pill under
        // it. Lower while the app has a card there (`makeRoom`).
        let toastTop = toast.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: ChromeTheme.gutter)
        toastTop.priority = .defaultHigh
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: centerXAnchor),
            toast.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -120),
            toastTop,
        ])
    }

    /// The app's own card under the top line (the storm heading for the
    /// phone), or nil once it is away. It keeps under the pill and the way
    /// back from the 3D map, and the toasts keep under it.
    func makeRoom(for card: UIView?) {
        NSLayoutConstraint.deactivate(cardRoom + [cardUnderBack].compactMap { $0 })
        cardRoom = []
        cardUnderBack = nil
        guard let card, let pillChrome, let backFrom3DChrome, let toastChrome else { return }
        cardRoom = [
            card.topAnchor.constraint(greaterThanOrEqualTo: pillChrome.bottomAnchor, constant: ChromeTheme.gutter),
            toastChrome.topAnchor.constraint(greaterThanOrEqualTo: card.bottomAnchor, constant: ChromeTheme.gutter),
        ]
        NSLayoutConstraint.activate(cardRoom)
        let underBack = card.topAnchor.constraint(greaterThanOrEqualTo: backFrom3DChrome.bottomAnchor, constant: ChromeTheme.gutter)
        underBack.isActive = !backFrom3DChrome.isHidden
        cardUnderBack = underBack
    }

    /// How far the app's row of discs beside the logo reaches in from the
    /// safe area, with a gutter after it: 12 pt in, then the logo and the
    /// bell (the Experimental Features mode's), 52 pt each with 8 pt after
    /// each. The logbook is under the logo.
    static let logoRowWidth: CGFloat = 12 + 2 * (52 + 8) + ChromeTheme.gutter

    /// Where the top line ends: 12 pt in from the top, then the logo's
    /// 52 pt disc (core's `--mc-top-stack` and `--mc-control-lg`).
    static let topLineHeight: CGFloat = 12 + 52

    /// Where the app's left column has room under the logo and the logbook
    /// (the Experimental Features mode's, as the discs of `addToLeftColumn` are): 12 pt
    /// in from the top, then two 52 pt discs with 10 pt after each.
    static let leftColumnTop: CGFloat = 12 + 2 * (52 + 10)

    /// The tray, strips and "Back to now" are the radar map's; other maps
    /// and a storm's sheet put them away.
    private func updateChromeVisibility() {
        let radar = model.capability == .radar && !model.trayHidden
        bottomChrome?.isHidden = !radar
        let other = model.capability == .lightning || model.capability == .precipitationTypes || model.capability == .clouds
        otherChrome?.isHidden = !other || model.trayHidden
        // Its content changed while it was hidden: measured again now it shows.
        otherChrome?.invalidateIntrinsicContentSize()
        // The dock stays up on the lightning map for its histogram.
        dock.isHidden = !radar && model.capability != .lightning
        let onTray = model.capability == .radar
        if dockOnTray?.isActive != onTray {
            dockOnTray?.isActive = false
            dockOnOther?.isActive = false
            (onTray ? dockOnTray : dockOnOther)?.isActive = true
        }
        // Only on a change: every set sends `notices.objectWillChange`,
        // which calls this again, so an unguarded set loops for good.
        if notices.radarShown != radar { notices.radarShown = radar }
        stripsChrome?.isHidden = notices.shown == nil
        if model.noticeShown != (notices.shown != nil) { model.noticeShown = notices.shown != nil }
        stripsChrome?.invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// Clears a long-pressed point: the bars are your own position's again
    /// (core's `returnToCurrentPosition`).
    func clearPoint() {
        model.point = nil
        if let location = model.userLocation { radar.point = location.coordinate }
        updateTitle()
    }

    /// The name of where the bars are about: the inspected point, or else
    /// your own position (core's `resolvePlace`). A new point starts over;
    /// a position that moves keeps its old name until the new one is in.
    private func resolvePlace() {
        let point = model.point
        guard let coordinate = point ?? model.userLocation?.coordinate else {
            placeAsked = nil
            placeToken += 1
            model.placeName = nil
            return
        }
        let key = String(format: "%@%.3f,%.3f", point != nil ? "p" : "u", coordinate.latitude, coordinate.longitude)
        guard key != placeAsked else { return }
        if point != nil || placeAsked?.hasPrefix("p") == true { model.placeName = nil }
        placeAsked = key
        placeToken += 1
        let token = placeToken
        let language = CoreStrings.language
        Task { [weak self] in
            let place = await ReverseGeocoder.shared.nearPlace(latitude: coordinate.latitude, longitude: coordinate.longitude,
                                                               language: language, channel: "forecast")
            guard let self, token == self.placeToken else { return }
            self.model.placeName = place?.name
        }
    }

    /// The tray's title: the place's name once known, else what the bars
    /// measure; nothing without a position or a point.
    private func updateTitle() {
        if model.point != nil {
            model.trayTitle = model.placeName ?? CoreStrings.t("precipitation_at_point")
        } else if model.userLocation != nil {
            model.trayTitle = model.placeName ?? CoreStrings.t("precipitation_here")
        } else {
            model.trayTitle = nil
        }
    }

    /// What the storm marks mean, each switchable, and the lightning's and
    /// the mesocyclones' switches (core's `StormKey`).
    func openStormKey() {
        let mesocyclones = Binding(get: { [weak self] in self?.isOn(.mesocyclones) ?? true },
                                   set: { [weak self] on in self?.setOn(.mesocyclones, on) })
        let lightning = Binding(get: { [weak self] in self?.isOn(.lightning) ?? true },
                                set: { [weak self] on in self?.setOn(.lightning, on) })
        let key = UIHostingController(rootView: StormKeyView(model: model, mesocyclones: mesocyclones, lightning: lightning,
                                                             close: { [weak self] in self?.dismissSheet() }))
        presentSheet(key, detents: [.medium(), .large()])
    }

    func openProducts() {
        productScans.load(self)
        let menu = UIHostingController(rootView: ProductMenu(player: player, model: model, scans: productScans,
                                                            close: { [weak self] in self?.dismissSheet() },
                                                            explain: { [weak self] in self?.openExplainer() }))
        presentSheet(menu, detents: [.medium(), .large()])
    }

    /// Back from a detour to the 3D map, to the map and the view it came
    /// from (core's `backFrom3D`, `returnFrom3D`), when the reader asks with
    /// `BackFrom3D`. A storm open at the time stays open, on the flat map.
    func backFrom3D() {
        guard model.capability == .cells3d, let origin = model.detour else { return }
        model.detour = nil
        setCapability(origin.capability)
        // After the tray is back: the camera's centre is the middle of the
        // map above it, as when it was saved.
        // MapKit centres the camera inside the map's margins, which the tray
        // sets as it comes back; set again once it has, or the view lands
        // half a tray off.
        if let camera = origin.camera {
            for delay in [0.0, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.layoutIfNeeded()
                    self?.mapView.setCamera(camera, animated: false)
                }
            }
        }
    }

    /// A radar's own page (core's `RadarInfo`), from the open radar's "i" or
    /// a radar the cross-section names: over its sheet on a phone, which is
    /// still there once this one is put away.
    func openRadarInfo(_ code: String) {
        let info = RadarInfoBundle.load(code, locale: CoreStrings.language)
        let sheet = SheetRef()
        let page = UIHostingController(rootView: RadarInfoPage(code: code, info: info, photoOrigin: MeteocoolEnvironment.current.mapURL,
                                                               close: { sheet.dismiss() },
                                                               explain: { [weak self] in sheet.dismiss { self?.openExplainer() } }))
        sheet.controller = page
        presentSheet(page, detents: [.medium(), .large()], onTop: true)
    }

    private func openExplainer() {
        let sheet = SheetRef()
        let explainer = UIHostingController(rootView: RadarExplainer(palette: player.palette, close: { sheet.dismiss() }))
        sheet.controller = explainer
        presentSheet(explainer, detents: [.large()], onTop: true)
    }

    /// A sheet its own content puts away, leaving whatever is under it.
    @MainActor
    private final class SheetRef {
        weak var controller: UIViewController?

        func dismiss(then: (() -> Void)? = nil) {
            guard let presenter = controller?.presentingViewController else { then?(); return }
            presenter.dismiss(animated: true, completion: then)
        }
    }

    /// What the pill sums up, in sentences, with Connection Details behind it.
    func openStatusSheet() {
        let sheet = UIHostingController(rootView: StatusSheet(player: player, model: model, monitor: monitor,
                                                              close: { [weak self] in self?.dismissSheet() }))
        presentSheet(sheet, detents: [.medium(), .large()])
    }

    /// A sheet over the map, the app's buttons hidden while it is up;
    /// `onTop`, over the map's own sheet too.
    func presentSheet(_ controller: UIViewController, detents: [UISheetPresentationController.Detent], onTop: Bool = false) {
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = detents
            sheet.prefersGrabberVisible = true
        }
        if onTop { host?.presentOnTop(controller) } else { host?.presentOverMap(controller) }
    }

    private func dismissSheet(then: (() -> Void)? = nil) {
        guard let presenter = window?.rootViewController else { then?(); return }
        presenter.dismiss(animated: true, completion: then)
    }

    /// Whether the radar or its forecast covers the view (core's notices and
    /// `canPlay`): the networks' boxes for the radar; for the forecast, a
    /// 12×12 sample of the view against DWD's reach and the nowcast runs.
    private func updateCoverage() {
        guard model.capability == .radar, mapView.bounds.width > 0 else { return }
        let visible = mapView.visibleMapRect
        let out = !radar.coverage.touchesRadar(visible)
        player.outOfRadar = out
        let timeline = player.timeline
        let anyRun = Set(timeline.nowcastDomains.values.flatMap { $0 })
        // A window has no forecast to miss.
        player.noForecast = timeline.window == nil && !out && ForecastCoverage.uncoveredShare(visible, radar: radar, domains: Array(anyRun)) >= 1
        var noForecastHere = false
        if let step = player.step, timeline.isForecast(step) {
            noForecastHere = !out && ForecastCoverage.uncoveredShare(visible, radar: radar, domains: timeline.nowcastDomains[step] ?? []) >= 1
        }
        // Where a network whose radar has stopped draws, the map's present is
        // the last picture that came and the nowcast has no run: the player
        // says the weather service's data is not coming in (`feedOutage.ts`),
        // over as much of the screen as the forecast's own notice.
        let view = viewExtent, coverage = statusCoverage
        let stalled = stalledNetworks
        let share = out || stalled.isEmpty ? 0 : StatusRules.unionShare(stalled, view: view, coverage: coverage)
        let atCentre = share > 0 && stalled.contains { StatusRules.coversCentre($0, view: view, coverage: coverage) }
        let verdict = model.statusVerdict
        // The forecast not being made where the radar is arriving: the
        // backend's status alone can tell, by the same rule.
        let forecastStopped = !out && verdict.map {
            FeedOutage.saysFeedStopped(stalledShare: $0.forecastStopped, noForecast: noForecastHere, atCentre: $0.forecastStoppedAtCentre)
        } == true
        notices.update(NoticeQueue.Candidates(ours: verdict?.notices ?? [], noCoverage: out,
                                              radarStopped: FeedOutage.saysFeedStopped(stalledShare: share, noForecast: noForecastHere,
                                                                                       atCentre: atCentre),
                                              forecastStopped: forecastStopped, noForecast: noForecastHere))
    }

    /// The domains whose radar has stopped arriving: by the backend's status,
    /// Germany's among them, else measured against DWD's newest scan (core's
    /// `refreshStalled`). None in a past window, which is the archive's and
    /// not a feed.
    private var stalledNetworks: [String] {
        let timeline = player.timeline
        guard timeline.window == nil else { return [] }
        if let verdict = model.statusVerdict { return verdict.stalled }
        let answered = radar.series?.networks != nil
        // A network the backend does not have has no feed to stop.
        let absent = radar.coverage.absent
        let feeds = RadarTimeline.networks.filter { !absent.contains($0) }.map { FeedOutage.Feed(code: $0, newestScan: timeline.liveScans[$0], answered: answered) }
        return FeedOutage.stalledNetworks(feeds, reference: timeline.liveScans["de"])
    }

    /// The view as a lon/lat box (core's `mapExtent4326`); the world before
    /// the map is laid out.
    private var viewExtent: StatusRules.Extent {
        let rect = mapView.visibleMapRect
        guard rect.width > 0, rect.height > 0, mapView.bounds.width > 0 else { return .world }
        let northWest = MKMapPoint(x: rect.minX, y: rect.minY).coordinate
        let southEast = MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate
        return StatusRules.Extent(northWest.longitude, southEast.latitude, southEast.longitude, northWest.latitude)
    }

    /// Each domain's ground, as the status is read against it.
    private var statusCoverage: StatusRules.Coverage {
        radar.coverage.statusCoverage(dwdReach: RadarReach.bundled?.dwd)
    }

    /// Which layers draw what the status judges, on the map on screen (`drawnLayers`).
    private var drawnLayers: StatusRules.DrawnLayers {
        let radarMap = model.capability == .radar
        return StatusRules.DrawnLayers(radar: radarMap,
                                       lightning: model.capability == .lightning || (radarMap && isOn(.lightning)),
                                       stations: radarMap && isOn(.stations),
                                       storms: model.capability == .cells3d || (radarMap && isOn(.storms)))
    }

    /// The trusted status read for the screen (`statusVerdict`), and what it
    /// judges: whether the radar on screen is out of date, which networks
    /// have stopped. When it lapses, the map's own rules take over from what
    /// they find now.
    private func updateStatus() {
        let verdict = statusFeed.trusted.map {
            StatusVerdict($0.status, receivedAt: $0.receivedAt.timeIntervalSince1970, view: viewExtent, layers: drawnLayers,
                          locale: CoreStrings.language, coverage: statusCoverage)
        }
        if verdict != model.statusVerdict { model.statusVerdict = verdict }
        if model.window == nil {
            if let verdict {
                judgedByServer = true
                if model.stale != verdict.radarDown {
                    model.stale = verdict.radarDown
                    radar.stale = verdict.radarDown
                }
            } else if judgedByServer {
                judgedByServer = false
                model.stale = false
                radar.stale = false
                judgeStaleness()
            }
        }
        updateCoverage()
    }

    /// The map's own rule: out of date until a new grid lands, when the
    /// newest observation is older than a period and the grace. Not while the
    /// backend's verdict judges, nor in a window, which is as old as it was
    /// chosen to be.
    private func judgeStaleness() {
        let now = Int(Date().timeIntervalSince1970)
        guard model.window == nil, statusFeed.trusted == nil,
              ConnectionRules.outdated(newestObservation: player.timeline.now, period: radar.processedTimes.cadence, now: now) else { return }
        model.stale = true
        radar.stale = true
    }

    // MARK: - The socket

    /// The socket joined or dropped: down once it has been gone a while (a
    /// blip reconnects within seconds), and from the start too, as a socket
    /// that never connects is as gone.
    private func socketConnection(_ connected: Bool) {
        model.connected = connected
        if connected {
            socketDownTimer?.invalidate()
            socketDownTimer = nil
            setSocketDown(false)
        } else {
            socketLost()
        }
    }

    private func socketLost() {
        guard started, socketDownTimer == nil, !model.socketDown else { return }
        socketDownTimer = Timer.scheduledTimer(withTimeInterval: Self.socketDownAfter, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.socketDownTimer = nil
                if !self.model.connected { self.setSocketDown(true) }
            }
        }
    }

    private func setSocketDown(_ down: Bool) {
        guard model.socketDown != down else { return }
        model.socketDown = down
        statusFeed.socketChanged(down: down)
        socketDownTick?.invalidate()
        socketDownTick = nil
        guard down else { return }
        socketDownTick = Timer.scheduledTimer(withTimeInterval: Self.socketDownRefresh, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshWithoutSocket() }
        }
    }

    /// With the socket gone, what it would have nudged is asked for: the
    /// timeline and every part's live data (the status has its own timer).
    /// Not in a past window, which nothing nudges.
    private func refreshWithoutSocket() {
        guard started, model.window == nil else { return }
        radar.load()
        for feature in features { feature.wake() }
    }

    /// Hosts a SwiftUI view over the map, sized to fit; the caller places it.
    @discardableResult
    func addChrome<Content: View>(_ content: Content) -> UIView {
        let host = UIHostingController(rootView: content.chromeTypeSize())
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = .intrinsicContentSize
        addSubview(host.view)
        chrome.append(host.view)
        return host.view
    }

    @discardableResult
    func addToDock<Content: View>(_ content: Content) -> UIView {
        let host = UIHostingController(rootView: content.chromeTypeSize())
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        let under = dockTop.flatMap { dock.arrangedSubviews.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        dock.insertArrangedSubview(host.view, at: under)
        return host.view
    }

    @discardableResult
    func addToLeftColumn<Content: View>(_ content: Content) -> UIView {
        if leftColumn.superview == nil {
            leftColumn.axis = .vertical
            leftColumn.spacing = 10
            leftColumn.translatesAutoresizingMaskIntoConstraints = false
            // Under the dock: a tall panel covers the discs, not they it.
            insertSubview(leftColumn, belowSubview: dock)
            NSLayoutConstraint.activate([
                leftColumn.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 12),
                leftColumn.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: Self.leftColumnTop),
            ])
        }
        let host = UIHostingController(rootView: content.chromeTypeSize())
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        leftColumn.addArrangedSubview(host.view)
        return host.view
    }

    private func configureGestures() {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        press.delegate = self
        mapView.addGestureRecognizer(press)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        mapView.addGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Taps on marks are the map's own (`didSelect`); a hold is the map's
        // wherever it lands, as core's is.
        if gestureRecognizer is UILongPressGestureRecognizer { return true }
        var view = touch.view
        while let current = view, current !== mapView {
            if current is MKAnnotationView { return false }
            view = current.superview
        }
        return true
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let point = recognizer.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        _ = features.first { $0.didLongPress(at: coordinate) }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        _ = features.first { $0.didTap(at: coordinate, point: point) }
    }

    /// Told after the layout pass, and once for all of its layouts.
    private func dockMoved() {
        guard !dockMoving else { return }
        dockMoving = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dockMoving = false
            self.features.forEach { $0.dockDidLayout() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dockMoved()
        if abs(chromeState.width - bounds.width) > 0.5 { chromeState.width = bounds.width }
        // Keep Apple's logo and legal link, and Data Licenses across from
        // them, clear of the controls at the bottom.
        if let bottom = [bottomChrome, otherChrome].compactMap({ $0 }).first(where: { !$0.isHidden }) ?? bottomChrome {
            let covered = bottom.isHidden ? 0 : bounds.maxY - bottom.frame.minY - safeAreaInsets.bottom + 8
            if abs(mapView.layoutMargins.bottom - covered) > 1 {
                mapView.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: max(covered, 0), right: 0)
            }
            // MapKit centres its Legal link about 15.5 pt above the margin.
            let line = -(safeAreaInsets.bottom + max(covered, 0) + 15.5)
            if let licencesLine, abs(licencesLine.constant - line) > 0.5 { licencesLine.constant = line }
        }
        if !placed, mapView.bounds.width > 0 {
            placed = true
            place(pendingView ?? Self.defaultView, animated: false)
            pendingView = nil
        }
    }

    private func appearanceChanged() {
        let dark = traitCollection.userInterfaceStyle == .dark
        if dark != model.isDark {
            model.isDark = dark
            for feature in features { feature.settingsDidChange() }
        }
    }

    // MARK: - Lifecycle

    /// Starts loading and listening; the map is on screen.
    func start() {
        player.returnedToForeground()
        model.wakes += 1
        guard !started else { return }
        started = true
        mapView.showsUserLocation = model.userLocation != nil && heldLocation == nil
        monitor.start()
        radar.start()
        socket.start()
        statusFeed.start(socketDown: model.socketDown)
        socketLost()
        wake()
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// Stops the socket and the timers; the map is off screen or the app in the background.
    func stop() {
        guard started else { return }
        started = false
        radar.stop()
        socket.stop()
        statusFeed.stop()
        socketDownTimer?.invalidate()
        socketDownTimer = nil
        setSocketDown(false)
        ticker?.invalidate()
        ticker = nil
        monitor.stop()
        // MapKit's own location updates for the dot, which nobody sees now.
        mapView.showsUserLocation = false
        for feature in features { feature.stop() }
    }

    /// Everything again: the app came back, or the socket did (core's wake).
    private func wake() {
        // On wake core judges the radar's age: out of date until a new grid
        // lands, unless the backend's verdict judges it.
        judgeStaleness()
        statusFeed.refresh()
        radar.wake()
        for feature in features { feature.wake() }
    }

    private func tick() {
        updateDefaultStations()
        radar.tick()
        for feature in features { feature.tick() }
        updateCredits()
    }

    private func stepChanged() {
        updateCoverage()
        let step = RadarStep(time: player.step, isLive: player.isLive,
                             isForecast: player.step.map(player.timeline.isForecast) ?? false, window: player.timeline.window)
        for feature in features { feature.stepDidChange(step) }
        updateCredits()
    }

    private func socketEvent(_ name: String, _ data: Data) {
        // A component's state or the notices changed: ask what.
        if name == "status" { statusFeed.refresh() }
        radar.socketEvent(name, data)
        // The socket announces the live sky: nothing for a past window.
        guard model.window == nil else { return }
        for feature in features { feature.socketEvent(name, data) }
    }

    // MARK: - The archive

    /// What `/v3/archive` last said it keeps, for links to a past frame.
    private var archiveCoverage: ArchiveCoverage?

    /// The archive's sheet: a day, a start and a length to open.
    func openArchive() {
        var controller: UIViewController?
        let picker = ArchivePicker(state: ArchivePickerState(url: endpoints.archive, fetch: { [weak self] url, done in self?.fetch(url, done) },
                                                             current: model.window),
                                   open: { [weak self] window in
                                       self?.dismissSheet { self?.openWindow(window) }
                                   },
                                   live: model.window == nil ? nil : { [weak self] in self?.dismissSheet { self?.leaveWindow() } },
                                   close: { controller?.dismiss(animated: true) })
        let host = UIHostingController(rootView: picker)
        controller = host
        presentSheet(host, detents: [.medium(), .large()])
    }

    /// Uses the map in a past window, on `time` or its first step: the
    /// timeline, the radar and what is drawn over it are the window's.
    func openWindow(_ window: RadarWindow, at time: Int? = nil) {
        let changed = model.window != window
        model.window = window
        radar.open(window: window, at: time.map(window.clamp))
        guard changed else { return }
        statusFeed.past = true
        for feature in features { feature.windowDidChange(window) }
        if started { wake() }
        updateCredits()
    }

    /// Back to live: the newest frame, followed, and everything live again.
    func leaveWindow() {
        guard model.window != nil else { return }
        model.window = nil
        statusFeed.past = false
        radar.open(window: nil)
        for feature in features { feature.windowDidChange(nil) }
        if started { wake() }
        updateCredits()
    }

    private func windowRefused() {
        model.toast = CoreStrings.t("chrome.archive.refused")
        leaveWindow()
    }

    /// A link's frame before the live strip: the two hours up to it, where
    /// the archive keeps them; otherwise the strip's nearest step.
    private func showLinked(time: Int) {
        let now = Int(Date().timeIntervalSince1970)
        guard time < RadarWindow.grid(now) - 2 * 3600 else { return radar.show(time: time) }
        let open: (ArchiveCoverage?) -> Void = { [weak self] coverage in
            guard let self else { return }
            if let window = RadarWindow.forLink(time: time, now: now, archive: coverage) {
                self.openWindow(window, at: time)
            } else {
                self.radar.show(time: time)
            }
        }
        if let archiveCoverage, archiveCoverage.until >= time { return open(archiveCoverage) }
        fetch(endpoints.archive) { [weak self] data, _ in
            let coverage = data.flatMap(ArchiveCoverage.decode)
            self?.archiveCoverage = coverage
            open(coverage)
        }
    }

    // MARK: - Settings

    private var automaticStations: Bool?
    private var stationJudgment: String?

    func isOn(_ layer: NativeMapLayer) -> Bool {
        linkOverrides[layer] ?? defaults?.object(forKey: "nativeMap.\(layer.rawValue)") as? Bool ?? (layer == .stations ? automaticStations : nil) ?? layer.defaultOn
    }

    func setOn(_ layer: NativeMapLayer, _ on: Bool) {
        // The reader's own switch wins over what a link said.
        linkOverrides[layer] = nil
        defaults?.set(on, forKey: "nativeMap.\(layer.rawValue)")
        applySettings()
    }

    /// Core's stations over a dry Germany, held for this visit until the
    /// reader makes their own choice. Only the loaded radar can say dry.
    private func updateDefaultStations() {
        guard defaults?.object(forKey: "nativeMap.stations") == nil,
              linkOverrides[.stations] == nil, model.capability == .radar,
              model.window == nil, model.site.mode == nil, !model.stale,
              player.isLive, !player.playing, !radar.moving else { return }
        let rect = mapView.visibleMapRect
        guard rect.width > 0, rect.height > 0, let step = player.step else { return }
        let position = model.userLocation?.coordinate
        let key = "\(radar.frame(for: step).key)|\(rect.origin.x),\(rect.origin.y),\(rect.width),\(rect.height)|\(position?.latitude ?? 0),\(position?.longitude ?? 0)"
        guard stationJudgment != key else { return }
        var homeSamples = 0
        for row in 0 ..< 12 {
            for column in 0 ..< 12 {
                let coordinate = MKMapPoint(x: rect.minX + rect.width * (Double(column) + 0.5) / 12,
                                            y: rect.minY + rect.height * (Double(row) + 0.5) / 12).coordinate
                if StationDefaultRules.inGermany(lon: coordinate.longitude, lat: coordinate.latitude) { homeSamples += 1 }
            }
        }
        let atHome = position.map { StationDefaultRules.inGermany(lon: $0.longitude, lat: $0.latitude) && homeSamples > 0 }
            ?? (homeSamples > 72)
        let echo = atHome ? radar.echoInView() : nil
        if atHome && echo == nil { return }
        stationJudgment = key
        let next = StationDefaultRules.shown(isOn(.stations), atHome: atHome, echo: echo)
        if !next, features.contains(where: { $0.linkParameters()["station"] != nil }) { stationJudgment = nil; return }
        guard next != isOn(.stations) else { return }
        automaticStations = next
        applySettings()
    }

    /// What a link turned on or off for this visit (core's `settings.override`),
    /// over the reader's own settings, which it leaves as they were.
    private var linkOverrides: [NativeMapLayer: Bool] = [:]

    /// Either map's overlays as links name them.
    private static let overlayLayers: [String: NativeMapLayer] = [
        "cells": .storms, "lightning": .lightning, "mesocyclones": .mesocyclones,
        "sites": .sites, "stations": .stations, "tiers": .cells3d,
    ]

    /// Set while a link's choices are applied, so they are not stored.
    private var holdingLink = false

    /// The choices a link names that are settings (core's
    /// `applyLinkedChoices`), held for this visit without being stored: the
    /// overlays it names (the rest stay the reader's own), the product, the
    /// storm marks put away, the stations' parameter, a hand's storm motion,
    /// the 3D map's storm style.
    /// A storm or a cell turns storms on, a radar its marks, a station the
    /// stations: each opens on a map that draws it.
    private func applyLinkedChoices(_ parameters: [String: String]) {
        let states = NativeMapLink.overlayStates(parameters["overlays"])
        for (name, on) in states ?? [:] {
            if let layer = Self.overlayLayers[name] { linkOverrides[layer] = on }
        }
        let selection = parameters["storm"] != nil || parameters["cell"] != nil || parameters["cloud"] != nil
        if parameters["storm"] != nil || parameters["cell"] != nil { linkOverrides[.storms] = true }
        if parameters["radar"] != nil { linkOverrides[.sites] = true }
        let station = parameters["station"].flatMap { NativeMapLink.validStation($0) && !selection ? $0 : nil }
        if station != nil { linkOverrides[.stations] = true }
        holdingLink = true
        if let product = RadarProduct(named: parameters["product"]) { model.product = product }
        // A style the map has; core's shells, which it took back off its map, are not.
        if let style = parameters["style"].flatMap(CloudStyle.init(rawValue:)) { model.cloudStyle = style }
        holdingLink = false
        if let hidden = NativeMapLink.hidden(parameters["hide"]) {
            model.holdHiddenMarks(Set(hidden.compactMap(StormMarkToggle.init(rawValue:))))
        }
        if let parameter = parameters["stationParameter"].flatMap(StationChoice.init(rawValue:)), states?["stations"] == true || station != nil {
            model.stations.hold(parameter)
        }
        if parameters["radar"] != nil, parameters["sweep"] == "srv", let motion = SrvMotionRules.linked(parameters["motion"]) {
            model.site.hold(motion)
        }
        applySettings()
    }

    /// The layers button's panel: core's maps as tiles, and what the radar
    /// map draws over the radar.
    func openLayers() {
        // The switcher drops the storm open (core's App.svelte), its panel
        // put away before the switcher can come up.
        if let marks = features.lazy.compactMap({ $0 as? StormMarks }).first, marks.store.selection != nil {
            marks.dropSelection { [weak self] in self?.presentLayers() }
        } else {
            presentLayers()
        }
    }

    private func presentLayers() {
        let fromStart = Binding<Bool>(
            get: { [weak self] in self?.defaults?.bool(forKey: "nativeMap.playbackFromStart") ?? false },
            set: { [weak self] in
                self?.defaults?.set($0, forKey: "nativeMap.playbackFromStart")
                self?.applySettings()
            })
        let view = LayerSwitcherView(model: model,
                                     isOn: { [weak self] in self?.isOn($0) ?? $0.defaultOn },
                                     setOn: { [weak self] in self?.setOn($0, $1) },
                                     fromStart: fromStart,
                                     choose: { [weak self] capability in
                                         self?.dismissSheet { self?.setCapability(capability) }
                                     },
                                     fly: { [weak self] in
                                         self?.dismissSheet { self?.host?.openMeteoair() }
                                     },
                                     close: { [weak self] in self?.dismissSheet() })
        presentSheet(UIHostingController(rootView: view), detents: [.medium(), .large()])
    }

    /// Reads the stored settings: palette, base map, rotation, deployment,
    /// layer switches.
    func applySettings() {
        radar.setPalette(defaults?.string(forKey: "radarColorMapping") ?? "classic")
        applyBaseMap(defaults?.string(forKey: "baseLayer") ?? "system")

        let rotation = defaults?.bool(forKey: "mapRotation") ?? false
        mapView.isRotateEnabled = rotation
        if !rotation, lastRotation == true, mapView.camera.heading != 0 {
            let camera = mapView.camera.copy() as! MKMapCamera
            camera.heading = 0
            mapView.setCamera(camera, animated: true)
        }
        lastRotation = rotation

        let next = NativeMapEndpoints.of(.current)
        if next != endpoints {
            endpoints = next
            radar.setEndpoints(next)
            socket.setHost(next.api)
            statusFeed.url = next.status
            statusFeed.refresh()
        }
        player.fromStart = defaults?.bool(forKey: "nativeMap.playbackFromStart") ?? false
        let on = Set(NativeMapLayer.allCases.filter(isOn))
        if model.layersOn != on { model.layersOn = on }
        for feature in features { feature.settingsDidChange() }
        updateCredits()
        // The layers drawn decide what of the status is about this screen.
        if started { updateStatus() }
    }

    /// Apple's map kept muted under the radar, as core's own base maps are.
    /// `osm` and `cyclosm` were the busier maps: Apple's full map stands in.
    /// `satellite` is Apple's imagery with its roads, borders and names over
    /// it (core's VersaTiles imagery with its coast, borders and motorways,
    /// credited by Apple's own legal link; its fallback to a coarser tile,
    /// `ancestorCrop`, is VersaTiles' own), and the chrome and the inks over
    /// it are the dark map's: forest, fields and sea are mostly darker than
    /// mid-grey.
    private func applyBaseMap(_ layer: String) {
        let satellite = layer == "satellite"
        if satellite {
            let configuration = MKHybridMapConfiguration(elevationStyle: .flat)
            configuration.pointOfInterestFilter = .excludingAll
            mapView.preferredConfiguration = configuration
        } else {
            let busy = layer == "osm" || layer == "cyclosm"
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: busy ? .default : .muted)
            configuration.pointOfInterestFilter = layer == "cyclosm"
                ? MKPointOfInterestFilter(including: [.park, .nationalPark, .campground, .beach]) : .excludingAll
            mapView.preferredConfiguration = configuration
        }
        switch layer {
        case "light": overrideUserInterfaceStyle = .light
        case "dark", "satellite": overrideUserInterfaceStyle = .dark
        default: overrideUserInterfaceStyle = .unspecified
        }
        if model.satellite != satellite { model.satellite = satellite }
        model.isDark = traitCollection.userInterfaceStyle == .dark
    }

    /// Who the data on screen is from, as core credits each visible layer.
    func updateCredits() {
        var names = model.capability == .radar ? radar.credits(in: mapView.visibleMapRect) : []
        // The open radar's own sweep, credited as its network is.
        if model.capability == .radar, model.site.view?.status == .shown, let network = model.site.view?.site.network,
           let credit = RadarEngine.credit(network: network), !names.contains(credit) {
            names.append(credit)
        }
        // The satellites' pictures in view, in the words each asks for.
        if model.capability == .clouds { names += model.cloudCredits }
        if isOn(.lightning) || model.capability == .lightning { names.append("© Blitzortung.org (CC BY-SA 4.0)") }
        model.credits = names.joined(separator: ", ")
    }

    var view: UIView { self }

    // MARK: - Data

    func fetch(_ url: URL, _ handler: @escaping @MainActor (Data?, Int?) -> Void) {
        let started = Date()
        NetworkLog.shared.started()
        URLSession.meteocool.dataTask(with: url) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            NetworkLog.shared.finished(RequestRecord(service: NetworkLog.service(of: url), endpoint: url.path, time: Date(),
                                                     status: status, duration: Date().timeIntervalSince(started),
                                                     bytes: data?.count ?? 0, cached: false))
            let body = status.map { (200 ..< 300).contains($0) } == true ? data : nil
            Task { @MainActor in handler(body, status) }
        }.resume()
    }

    /// Keeps the chrome's own settings stored, and the radar in step with them.
    private func observeSettings() {
        model.legendDBZ = defaults?.string(forKey: "nativeMap.radarLegendUnit") == "dbz"
        model.product = RadarProduct(setting: defaults?.string(forKey: "nativeMap.radarProduct"))
        radar.product = model.product
        model.$legendDBZ.dropFirst()
            .sink { [weak self] dbz in self?.defaults?.set(dbz ? "dbz" : "pictogram", forKey: "nativeMap.radarLegendUnit") }
            .store(in: &observers)
        model.$product.dropFirst()
            .sink { [weak self] product in
                // A link's product is for this visit; the reader's own stays stored.
                if self?.holdingLink == false { self?.defaults?.set(product.rawValue, forKey: "nativeMap.radarProduct") }
                self?.radar.product = product
            }
            .store(in: &observers)
        model.cloudStyle = CloudStyle.of(defaults?.string(forKey: "nativeMap.layer3dStyle"))
        model.$cloudStyle.dropFirst().removeDuplicates()
            .sink { [weak self] style in
                // A link's style is for this visit too.
                if self?.holdingLink == false { self?.defaults?.set(style.rawValue, forKey: "nativeMap.layer3dStyle") }
                DispatchQueue.main.async { self?.features.forEach { $0.settingsDidChange() } }
            }
            .store(in: &observers)
        model.$selectedStorm
            .sink { [weak self] storm in self?.radar.dimmed = storm != nil }
            .store(in: &observers)
        Publishers.CombineLatest3(model.$point, model.$userLocation, model.$placeName)
            .sink { [weak self] _, _, _ in DispatchQueue.main.async { self?.updateTitle() } }
            .store(in: &observers)
        Publishers.CombineLatest(model.$point, model.$userLocation)
            .sink { [weak self] _, _ in DispatchQueue.main.async { self?.resolvePlace() } }
            .store(in: &observers)
        Publishers.CombineLatest(model.$capability, model.$trayHidden)
            .sink { [weak self] _, _ in DispatchQueue.main.async { self?.updateChromeVisibility() } }
            .store(in: &observers)
    }

    /// The chosen product has no frame at all: back to the lowest scan, and
    /// say so (`giveUpChoice`).
    private func gaveUp(_ product: RadarProduct) {
        model.product = .hx
        model.toast = CoreStrings.t("chrome.radar_product.gave_up", [
            "product": CoreStrings.t("chrome.radar_product.\(product.rawValue)"),
            "fallback": CoreStrings.t("chrome.radar_product.hx"),
        ])
    }

    // MARK: - The host's calls

    /// A position for UI tests that Core Location does not replace.
    private var heldLocation: CLLocation?

    /// The user's position from the location button, as core's
    /// `lm.updateLocation`: `zoom` zooms in by the fix's accuracy, `focus`
    /// centres on it. Nil hides the dot.
    func showLocation(_ location: CLLocation?, zoom: Bool, focus: Bool) {
        let location = heldLocation ?? location
        mapView.showsUserLocation = started && location != nil && heldLocation == nil
        model.userLocation = location
        guard let location else { return }
        if focus {
            let level: Double? = zoom ? Self.locationZoom(accuracy: location.horizontalAccuracy) : nil
            if let level {
                place(NativeMapLink(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, zoom: level),
                      animated: true)
            } else {
                mapView.setCenter(location.coordinate, animated: true)
            }
            // The 3D map, where it is the map shown, flies its own camera.
            _ = features.first { $0.lookAt(location.coordinate, zoom: level) }
        }
        // The readings are for a long-pressed point while there is one.
        if model.point == nil { radar.point = location.coordinate }
    }

    /// The zoom the location button zooms in to: closer the better the fix.
    static func locationZoom(accuracy: CLLocationAccuracy) -> Double {
        accuracy < 800 ? 10 : accuracy < 2000 ? 9 : 8
    }

    /// Back to the live radar, as the logo does on the web map.
    func showLive() {
        // As picking the radar in the layer switcher: the other map's parts
        // hear of it and put themselves away.
        setCapability(.radar)
        if model.window != nil { leaveWindow() } else { player.showLive() }
    }

    /// A link: its map (`layer`), view and frame (`latLonZ`, `t`), and
    /// whatever its parts take from it (a storm, a point, …).
    func open(search: String) {
        let parameters = NativeMapLink.parameters(search)
        // A link shared a while ago says so (`share.stale`).
        if let shared = parameters["shared"].flatMap(NativeMapLink.frameTime),
           let ago = ShareAge.text(sharedAt: shared, now: Int(Date().timeIntervalSince1970)) {
            let key = parameters["storm"] != nil || parameters["cell"] != nil || parameters["cloud"] != nil ? "share.stale_storm" : "share.stale"
            model.toast = CoreStrings.t(key, ["ago": ago])
        }
        if let layer = parameters["layer"], let capability = NativeMapModel.Capability(rawValue: layer) {
            setCapability(capability)
        }
        applyLinkedChoices(parameters)
        let link = NativeMapLink(search: search)
        if let link {
            if placed { place(link, animated: true) } else { pendingView = link }
        }
        // A past window (`from=`, `to=`), on its frame; a link without one is
        // about live, and leaves any window open.
        let time = link?.time ?? parameters["t"].flatMap(NativeMapLink.frameTime)
        if let window = link?.window ?? NativeMapLink.window(from: parameters["from"], to: parameters["to"]) {
            openWindow(window, at: time)
        } else if link != nil {
            leaveWindow()
            // A storm's link opens on now: it is about the storm, not a frame.
            if parameters["storm"] == nil, parameters["cell"] == nil {
                if let time { showLinked(time: time) } else { radar.show(time: nil) }
            }
        }
        for feature in features { _ = feature.open(parameters) }
    }

    func openLink(_ parameters: [String: String]) {
        for feature in features { _ = feature.open(parameters) }
    }

    func setCapability(_ capability: NativeMapModel.Capability) {
        guard capability != model.capability else { return }
        if capability != .cells3d { model.detour = nil }
        model.capability = capability
        radar.visible = capability == .radar
        radar.underlay = capability == .lightning
        model.lastUpdated = nil
        updateStatus()
        updateChromeVisibility()
        for feature in features { feature.capabilityDidChange(capability) }
        for feature in features { feature.settingsDidChange() }
        updateCredits()
    }

    /// A link to what is on screen, in core's spelling, for the share sheet.
    func shareMap(title: String, source: UIView?, center: CLLocationCoordinate2D?, extra: [String: String]) {
        guard let share = share(title: title, center: center, extra: extra) else { return }
        host?.shareFromMap(share, source: source)
    }

    func share(title: String = "meteocool", center: CLLocationCoordinate2D? = nil, extra given: [String: String] = [:]) -> MapShare? {
        // The 3D map's camera where it is the map shown (core's `mapView`).
        let shown = features.lazy.compactMap { $0.linkView() }.first
        let center = center ?? shown.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? mapView.centerCoordinate
        let shared = NativeMapLink.frameLink(Int(Date().timeIntervalSince1970) / 60 * 60)
        var extra: [String: String] = model.capability == .radar ? [:] : ["layer": model.capability.rawValue]
        extra.merge(given) { _, new in new }
        for feature in features { extra.merge(feature.linkParameters()) { first, _ in first } }
        // Every overlay of the map on screen, on or off: a link says what the
        // sender saw, so a receiver's own do not stand in for it.
        if let names = NativeMapLink.mapOverlays[model.capability.rawValue] {
            var states: [String: Bool] = [:]
            for name in names { if let layer = Self.overlayLayers[name] { states[name] = isOn(layer) } }
            extra["overlays"] = NativeMapLink.overlaysValue(states)
        }
        // The product, the storm key and the stations' parameter are the radar map's.
        if model.capability == .radar {
            extra["product"] = model.product.rawValue
            extra["hide"] = NativeMapLink.hiddenValue(model.hiddenStormMarks.map(\.rawValue))
            if isOn(.stations) { extra["stationParameter"] = model.stations.choice.rawValue }
        }
        // The frame: not for a storm, which is about now, and not mid-play,
        // which would park the link on whichever frame it caught.
        let tracked = extra["storm"] != nil || extra["cell"] != nil
        // A window, and the step of it on screen, whatever else the link is about.
        let window = player.timeline.window
        let time = window != nil ? player.step : player.step != player.timeline.now && !player.playing && !tracked ? player.step : nil
        let link = NativeMapLink(latitude: center.latitude, longitude: center.longitude, zoom: shown?.zoom ?? zoomLevel, time: time,
                                 window: window)
        extra["share_lang"] = CoreStrings.language
        var components = URLComponents()
        components.queryItems = extra.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let more = extra.isEmpty ? "" : "&" + (components.percentEncodedQuery ?? "")
        let url = MeteocoolEnvironment.current.mapURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            + "/" + link.search + more + "&shared=" + shared
        guard let data = try? JSONSerialization.data(withJSONObject: ["url": url, "title": title]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return MapShare(json: json, mapHost: MeteocoolEnvironment.current.mapURL.host)
    }

    /// The map as on screen, for a screenshot's share.
    func snapshot() -> UIImage {
        UIGraphicsImageRenderer(bounds: bounds).image { _ in
            drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }

    // MARK: - View

    /// OpenLayers' zoom, which links carry: 256 points per world at zoom 0.
    var zoomLevel: Double { mapView.zoomLevel ?? Self.defaultView.zoom }

    func place(_ link: NativeMapLink, animated: Bool) {
        guard mapView.bounds.width > 0 else {
            pendingView = link
            return
        }
        mapView.place(link, animated: animated)
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if overlay === radar.overlay { return radar.makeRenderer() }
        for feature in features {
            if let renderer = feature.renderer(for: overlay) { return renderer }
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        for feature in features {
            if let view = feature.view(for: annotation, in: mapView) { return view }
        }
        return nil
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
        _ = features.first { $0.didSelect(annotation) }
    }

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        radar.regionWillChange()
        for feature in features { feature.regionWillChange() }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        #if DEBUG
        // Where the map is, for UI tests (`nativeMap.view`'s value), in a
        // link's spelling: MapKit keeps the map's own value to itself.
        accessibilityIdentifier = "nativeMap.view"
        accessibilityValue = String(format: "%.3f,%.3f,%.1f", mapView.centerCoordinate.latitude,
                                    mapView.centerCoordinate.longitude, zoomLevel)
        #endif
        radar.regionDidChange()
        // The verdict moves with the view; it updates the coverage too.
        updateStatus()
        for feature in features { feature.regionDidChange() }
        updateCredits()
    }
}

/// Holds what the chrome's hosts are laid out against.
@MainActor
private final class ChromeState: ObservableObject {
    var trayBottom: NSLayoutConstraint?
    /// The map's width, for chrome that wraps text to it (toasts).
    @Published var width: CGFloat = 0
}

/// The status pill, which opens the status sheet; in a past window the
/// frame's tab in its place, the pill under it only while the connection
/// has something to say.
private struct PillHost: View {
    @ObservedObject var player: RadarPlayer
    @ObservedObject var model: NativeMapModel
    @ObservedObject var monitor: ConnectionMonitor
    /// Weak: the map holds this host, and a strong owner kept the map alive for good.
    weak var owner: NativeMapView?
    /// The capsule changed width ("Latest", a time, a warning): the host is
    /// measured again. Left at its first size it stays a point wide, and
    /// the capsule spills out of it over the logo's row.
    let resized: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let window = model.window {
                ArchiveTab(window: window, step: player.step, theme: ChromeTheme(dark: model.isDark),
                           choose: { owner?.openArchive() }, live: { owner?.leaveWindow() })
            }
            if model.window == nil || saysSomething {
                StatusPill(player: player, model: model, monitor: monitor, open: { owner?.openStatusSheet() },
                           wakes: model.wakes)
            }
        }
        .opacity(model.capability == .radar ? 1 : 0)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in DispatchQueue.main.async { resized() } }
    }

    /// The pill has a word for the connection, which a window does not silence.
    private var saysSomething: Bool {
        monitor.pillState(live: player.isLive, shownStep: player.step, replay: player.timeline.replay, radarStale: model.stale,
                          hasTimeline: !player.timeline.steps.isEmpty, archive: model.window != nil,
                          headline: model.statusVerdict?.headline) != .none
    }
}

/// A toast under the top line, gone after fifteen seconds (`reportToast`).
private struct ToastHost: View {
    @ObservedObject var model: NativeMapModel
    @ObservedObject var state: ChromeState

    var body: some View {
        // Never empty: a host laid out at zero size does not grow back.
        ZStack {
            Color.clear.frame(width: 1, height: 1)
            if let text = model.toast {
                MapToast(text: text, symbol: "clock.arrow.circlepath", theme: ChromeTheme(dark: model.isDark)) { model.toast = nil }
                    .frame(width: min(448, max(220, state.width - 120)))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(15))
                        if !Task.isCancelled, model.toast == text { model.toast = nil }
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }
}

/// A stack that keeps none of the touches between its bars for itself.
/// A view to reach later from a closure built before it.
private final class WeakView {
    weak var view: UIView?
}

private final class PassthroughStack: UIStackView {
    var onLayout: () -> Void = {}

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

extension MKMapView {
    /// OpenLayers' zoom, which links carry: 256 points per world at zoom 0.
    /// Nil before the map is laid out.
    var zoomLevel: Double? {
        let width = visibleMapRect.width
        guard width > 0, bounds.width > 0 else { return nil }
        return log2(MKMapSize.world.width * Double(bounds.width) / (256 * width))
    }

    /// Moves the map to a link's view: its centre at its zoom.
    func place(_ link: NativeMapLink, animated: Bool) {
        let coordinate = CLLocationCoordinate2D(latitude: link.latitude, longitude: link.longitude)
        let width = MKMapSize.world.width * Double(bounds.width) / (256 * pow(2, link.zoom))
        if !animated {
            // Close enough to measure from: MapKit fits a rect inside the
            // safe area and the strip, so it lands zoomed out a little.
            let height = width * Double(bounds.height / bounds.width)
            let center = MKMapPoint(coordinate)
            setVisibleMapRect(MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
                              animated: false)
        }
        // The camera's distance sets the zoom over the whole view: the width
        // it shows grows with it, in map points per metre where it looks.
        let shown = visibleMapRect.width / MKMapPointsPerMeterAtLatitude(centerCoordinate.latitude)
        guard shown > 0, camera.centerCoordinateDistance > 0 else { return }
        let wanted = width / MKMapPointsPerMeterAtLatitude(link.latitude)
        let target = MKMapCamera(lookingAtCenter: coordinate, fromDistance: camera.centerCoordinateDistance * wanted / shown,
                                 pitch: 0, heading: camera.heading)
        setCamera(target, animated: animated)
    }
}
