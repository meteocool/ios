//
//  RadarEngine.swift
//  meteocool
//
//  The radar composite on the native map: the series, its steps, and the
//  tiles and pictures each step needs, and the radar draped on the 3D map's
//  ground with the flat map's cuts (core's `layers/maskedTiles.ts`).
//

import MapKit
import UIKit

/// Loads `/v3/radar/timeseries`, turns it into steps (`RadarTimeline`),
/// and keeps the overlay on the step the player is on, each step's pictures
/// prepared before it is shown (`RadarCompositor`).
@MainActor
final class RadarEngine {
    let player: RadarPlayer
    let overlay: RadarOverlay
    private(set) var coverage: RadarCoverage
    /// Called after a step was put on screen.
    var onStep: ((Int) -> Void)?
    var onDisplay: (() -> Void)?
    /// Called when the series was loaded again.
    var onSeries: ((RadarSeries) -> Void)?
    /// Called when the backend turned out to have other networks than were
    /// taken for granted, which moves the ground between them.
    var onCoverage: (() -> Void)?
    /// Called when the chosen product has no frame at all (`givesUpChoice`).
    var onGaveUp: ((RadarProduct) -> Void)?
    /// Called when the archive refused a window (not kept, too long).
    var onWindowRefused: ((RadarWindow) -> Void)?
    /// The radar is out of date: drawn fainter (`STALE_OPACITY`).
    var stale = false { didSet { updateOpacity() } }
    /// A storm is selected: the radar steps back (`INSPECT_OPACITY`).
    var dimmed = false { didSet { updateOpacity() } }
    /// A slow or data-saving connection: less is fetched ahead (`preloadMode`).
    var slow = false {
        didSet { if slow != oldValue { prefetch() } }
    }
    /// A radar is open in its own sweep: the composites step back under it.
    var siteDimmed = false { didSet { updateOpacity() } }
    /// The newest observation's build time and the learned cadence, for the
    /// pill's "publish cadence" rule.
    private(set) var processedTimes: (newest: Int?, cadence: Int?) = (nil, nil)

    private weak var mapView: MKMapView?
    private var endpoints: NativeMapEndpoints
    private let store: RadarTileStore
    private let compositor: RadarCompositor
    private let scene: RadarScene

    /// The observed picture chosen (`radarProduct`): its past comes with the
    /// series, asked for by name.
    var product = RadarProduct.hx {
        didSet {
            guard product != oldValue else { return }
            if requestedProducts != seriesProducts || player.loading { load() } else { compose() }
        }
    }
    private var seriesProducts: [String] = []
    /// The point the series' readings are for: the user's position or a
    /// long-pressed point (that wins, as in core).
    private(set) var point: CLLocationCoordinate2D?

    func updateLocation(_ location: CLLocationCoordinate2D?) {
        guard let location else {
            if point != nil { selectPoint(nil) }
            return
        }
        point = location
        guard window == nil else { return }
        if let reference = requestedPoint ?? seriesPoint,
           CLLocation(latitude: reference.latitude, longitude: reference.longitude)
            .distance(from: CLLocation(latitude: location.latitude, longitude: location.longitude)) <= 2000 { return }
        player.loading = true
        load()
    }

    func selectPoint(_ point: CLLocationCoordinate2D?) {
        self.point = point
        guard window == nil else { return }
        player.loading = true
        load()
    }

    private(set) var series: RadarSeries?
    /// The past window shown, nil live; and the one the series held is of.
    private(set) var window: RadarWindow?
    private var seriesWindow: RadarWindow?
    private var seriesTask: URLSessionDataTask?
    private var requestID = 0
    private(set) var seriesLoaded = Date.distantPast
    private var seriesPoint: CLLocationCoordinate2D?
    /// The point of the request on its way.
    private var requestedPoint: CLLocationCoordinate2D?
    private var seriesNetwork: String?
    /// The network of the last request, named or not.
    private var requestedNetwork: String?
    private var coverageTask: URLSessionDataTask?
    private var seriesRetry: Timer?
    private var refreshAt: Date?
    private var refreshTimer: Timer?
    private var pendingTime: Int?
    private var running = false

    /// The tiles of the step on screen, whose arrival redraws.
    private var shownTiles = Set<String>()
    /// A step asked for whose pictures are not all ready: the step on
    /// screen stays until they are, then the whole map changes at once.
    private var heldFrame: RadarFrameRef?
    private var heldIndex: Int?
    private var holdTimer: Timer?
    /// The needle came to a step while a hand is on the timeline: its own
    /// tiles wait for it to rest there (`PreviewTileRules.rest`).
    private var restTimer: Timer?
    private var prepareScheduled = false

    init(mapView: MKMapView, endpoints: NativeMapEndpoints, palette: String) {
        self.mapView = mapView
        self.endpoints = endpoints
        player = RadarPlayer()
        store = RadarTileStore(base: endpoints.tiles, palette: palette)
        let coverage = RadarCoverage.bundled
        self.coverage = coverage
        compositor = RadarCompositor(store: store, coverage: coverage)
        scene = RadarScene(compositor: compositor)
        overlay = RadarOverlay(scene: scene)
        player.palette = RadarLUT(palette: palette).name
        paletteChoice = palette

        store.onTile = { [weak self] key in self?.tileArrived(key) }
        store.onOutcome = { ok in NetworkLog.shared.tileOutcome(ok) }
        player.onStep = { [weak self] step in self?.showStep(step) }
        player.isReady = { [weak self] step in self?.isReady(step) ?? true }
        player.preloadMode = { [weak self] in self?.preloadMode ?? .none }
        player.isMoving = { [weak self] in self?.moving ?? false }
        compositor.onPrepared = { [weak self] in self?.prepared() }
        compositor.onBuilt = { [weak self] frame, rect in
            guard let self, self.scene.frames.current == frame else { return }
            self.renderer?.setNeedsDisplay(rect)
        }
    }

    var renderer: RadarRenderer? { mapView?.renderer(for: overlay) as? RadarRenderer }

    /// The radar's renderer, for the map's delegate.
    func makeRenderer() -> RadarRenderer {
        let renderer = RadarRenderer(radar: overlay)
        renderer.alpha = opacity
        return renderer
    }

    /// The layers on screen, for credits and the readings.
    var shownLayers: [RadarLayer] { scene.frames.current.layers }

    // MARK: - Lifecycle

    func start() {
        running = true
        store.setPaused(false)
    }

    func stop() {
        running = false
        player.pause()
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshAt = nil
        seriesRetry?.invalidate()
        requestID += 1
        seriesTask?.cancel()
        seriesTask = nil
        holdTimer?.invalidate()
        holdTimer = nil
        restTimer?.invalidate()
        restTimer = nil
        heldFrame = nil
        heldIndex = nil
        scene.rested = true
        store.setPaused(true)
        compositor.stop()
    }

    func wake() {
        guard running else { return }
        load()
        loadCoverage()
    }

    func tick() {
        // The socket's pokes keep the series fresh; this is for when it is
        // down. A window's past does not change.
        if window == nil, Date().timeIntervalSince(seriesLoaded) > 180 { load() }
        if !coverage.confirmed { loadCoverage() }
        updateOpacity()
    }

    func setEndpoints(_ next: NativeMapEndpoints) {
        guard next != endpoints else { return }
        endpoints = next
        store.setBase(next.tiles)
        series = nil
        // Another backend may have other networks: until it says so, the app's own ground.
        coverageTask?.cancel()
        coverageTask = nil
        // Pictures without a tile the last backend lacked may be whole here.
        compositor.clear()
        renderer?.setNeedsDisplay()
        schedulePrepare()
        adopt(.bundled)
        if running { wake() }
    }

    func setPalette(_ palette: String) {
        paletteChoice = palette
        applyPalette()
    }

    /// Under an open radar's sweep the composites are drawn in grey.
    var ink: RadarLUT.Ink? {
        didSet { if ink != oldValue { applyPalette() } }
    }
    private var paletteChoice = "classic"

    private func applyPalette() {
        let lut = RadarLUT(palette: paletteChoice, ink: ink)
        guard lut.id != store.paletteName else { return }
        store.setPalette(paletteChoice, ink: ink)
        compositor.clear()
        player.palette = lut.name
        renderer?.setNeedsDisplay()
        schedulePrepare()
    }

    /// Opens a past window, on `time` or its first step; nil goes back to
    /// live. The steps on screen stay until the new ones land.
    func open(window next: RadarWindow?, at time: Int? = nil) {
        if next == window {
            if let time { show(time: time) }
            return
        }
        window = next
        pendingTime = time
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshAt = nil
        if next == nil { player.leaveWindow() } else { player.awaitWindow() }
        load()
    }

    /// A link's frame (core's `t=`), once the steps are there.
    func show(time: Int?) {
        guard let time else { return player.showLive() }
        if player.timeline.steps.isEmpty { pendingTime = time } else { player.show(time: time) }
    }

    /// The socket's nudges about the radar; true when handled.
    @discardableResult
    func socketEvent(_ name: String, _ data: Data) -> Bool {
        // They announce the live sky: nothing for a window.
        if window != nil { return ["poke", "nowcast", "network"].contains(name) }
        switch name {
        case "poke":
            let refresh = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["refresh"] as? String
            if refresh == "radar" || refresh == "nowcast" { scheduleRefresh(after: 1) }
        case "nowcast":
            scheduleRefresh(after: 2)
        case "network":
            // A network's new composite: the live step's, fetched with the
            // next series rather than on its own.
            scheduleRefresh(after: 30)
        default:
            return false
        }
        return true
    }

    /// The map is being zoomed or panned, between MapKit's will and did change.
    private(set) var moving = false

    func regionWillChange() {
        moving = true
        player.mapStartedMoving()
    }

    func regionDidChange() {
        moving = false
        prefetch()
        prepareAhead()
    }

    /// Rain in the visible, fully loaded reflectivity frame (lib/echoShare.ts).
    /// Missing pixels leave the default undecided, rather than saying dry.
    func echoInView() -> Double? {
        guard let mapView, let step = player.step, isReady(frame(for: step)) else { return nil }
        let layers = player.timeline.layers[step] ?? []
        guard !layers.isEmpty, layers.allSatisfy({ $0.encoding == ValueEncoding.rvp6 }) else { return nil }
        let view = mapView.visibleMapRect
        var decoded: [RadarTileKey: GreyPNG.Image] = [:]
        var rainy = 0
        for row in 0 ..< 24 {
            for column in 0 ..< 24 {
                let point = MKMapPoint(x: view.minX + view.width * (Double(column) + 0.5) / 24,
                                       y: view.minY + view.height * (Double(row) + 0.5) / 24)
                let cgPoint = CGPoint(x: point.x, y: point.y)
                guard let layer = layers.last(where: { layer in
                    guard coverage.bounds(of: layer.clip).contains(point) else { return false }
                    switch layer.clip {
                    case .whole: return true
                    case .exclusive(let code): return coverage.domains[code]?.exclusive.contains(cgPoint, using: .evenOdd) == true
                    case .allNetworks: return coverage.allNetworks.contains(cgPoint, using: .evenOdd)
                    case .dwd(let holes): return !holes.contains { coverage.domains[$0]?.dwdHole.contains(cgPoint, using: .evenOdd) == true }
                    }
                }) else { return nil }
                let z = min(drawZoom, layer.maxZoom)
                let size = MKMapSize.world.width / Double(1 << z)
                let key = RadarTileKey(layer, z: z, x: Int(point.x / size), y: Int(point.y / size))
                if !layer.index.has(z: z, x: key.x, y: key.y) { continue }
                guard let image = decoded[key] ?? store.loadedValues(key) else { return nil }
                decoded[key] = image
                let x = min(image.width - 1, Int((point.x / size - Double(key.x)) * Double(image.width)))
                let y = min(image.height - 1, Int((point.y / size - Double(key.y)) * Double(image.height)))
                let value = image.pixels[y * image.width + x]
                if value == 255 { return nil }
                if value >= 79 { rainy += 1 }
            }
        }
        return Double(rainy) / (24 * 24)
    }

    // MARK: - Series

    private var requestedProducts: [String] {
        series?.networks?["us"] != nil ? product.allTimeseriesProducts : product.timeseriesProducts
    }

    /// The network drawing at `point`, where a request may name it (core's
    /// `getPosition`).
    private var servedNetwork: String? {
        point.flatMap { coverage.network(at: MKMapPoint($0)) }.flatMap { coverage.serves($0) ? $0 : nil }
    }

    func load() {
        guard running else { return }
        let point = self.point
        let network = servedNetwork
        let products = requestedProducts
        let window = self.window
        let url = window.map { endpoints.timeseries(window: $0, network: network, products: products) }
            ?? endpoints.timeseries(latitude: point?.latitude, longitude: point?.longitude, network: network, products: products)
        // The same question already on its way (a wake, a reconnect, a fix
        // a few metres on) is left to answer rather than asked again: asked
        // again and again, as a flapping socket would, it never answers.
        if let seriesTask, seriesTask.state == .running, seriesTask.originalRequest?.url == url { return }
        seriesTask?.cancel()
        seriesRetry?.invalidate()
        requestID += 1
        let id = requestID
        seriesLoaded = Date()
        requestedPoint = point
        requestedNetwork = network
        // A stalled answer is asked again soon rather than after a minute.
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        seriesTask = URLSession.meteocool.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode
            let series = Self.forTests(status == 200 ? data.flatMap { try? RadarSeries.decode($0) } : nil)
            let cancelled = (error as? URLError)?.code == .cancelled
            Task { @MainActor in
                guard let self, self.running, !cancelled, id == self.requestID, window == self.window else { return }
                if series == nil, let window, let status, (400 ..< 500).contains(status) {
                    // The archive does not have it: no use asking again.
                    self.onWindowRefused?(window)
                    return
                }
                guard let series else {
                    // Once more soon, then the ticker keeps trying (core's recovery: 1 s, 4 s, …).
                    self.seriesRetry = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
                        Task { @MainActor in self?.load() }
                    }
                    return
                }
                self.series = series
                self.seriesWindow = window
                self.seriesPoint = point
                self.seriesNetwork = network
                self.seriesProducts = products
                // Older deployments do not accept the US products. Ask for
                // them only after their own composite establishes support.
                if self.requestedProducts != products {
                    self.seriesTask = nil
                    self.load()
                }
                // How fresh publishing is says nothing about a window.
                let built = window != nil ? [] : series.frames.values.compactMap { $0 }.filter(\.isObservation).map(\.processedTime)
                self.processedTimes = (built.max(), ConnectionRules.cadence(processedTimes: built))
                self.compose()
                self.onSeries?(series)
                // A network missing a moment ago has a frame: the backend has it now.
                if self.coverage.absent.contains(where: { series.networks?[$0]?.isEmpty == false }) { self.loadCoverage() }
                if self.product.isWhole, series.products?[self.product.rawValue]?.isEmpty ?? true {
                    self.onGaveUp?(self.product)
                }
            }
        }
        seriesTask?.resume()
    }

    /// The series as UI tests want it: without the networks' nowcasts
    /// (`MC_NO_NOWCAST`), as a run that has not come in would leave it;
    /// without any frame of some networks (`MC_STALLED_NETWORKS='pl,cz'`),
    /// as a stopped feed leaves them.
    nonisolated private static func forTests(_ series: RadarSeries?) -> RadarSeries? {
        #if DEBUG
        var series = series
        let environment = ProcessInfo.processInfo.environment
        if environment["MC_NO_NOWCAST"] != nil, let all = series {
            series = RadarSeries(frames: all.frames, networks: all.networks,
                                 products: all.products?.filter { !$0.key.hasPrefix("nowcast_") },
                                 serverTime: all.serverTime, replay: all.replay)
        }
        if let stalled = environment["MC_STALLED_NETWORKS"]?.split(separator: ",").map(String.init), let all = series {
            series = RadarSeries(frames: all.frames, networks: all.networks?.filter { !stalled.contains($0.key) },
                                 products: all.products?.filter { key, _ in !stalled.contains { key == "nowcast_\($0)" } },
                                 serverTime: all.serverTime, replay: all.replay)
        }
        #endif
        return series
    }

    private func compose() {
        // A series of another window (or live) waits for its own.
        guard let series, seriesWindow == window else { return }
        let timeline = RadarTimeline(series: series, clock: Int(Date().timeIntervalSince1970),
                                     network: seriesNetwork, product: product, window: window)
        player.setTimeline(timeline, wanted: pendingTime)
        updatePreloaded()
        if let time = pendingTime {
            pendingTime = nil
            player.show(time: time)
        }
        prefetch()
        updateOpacity()
    }

    /// Which networks the backend has, and the ground each draws on. Asked
    /// again by the ticker until it has answered.
    private func loadCoverage() {
        guard coverageTask == nil else { return }
        let endpoints = self.endpoints
        coverageTask = URLSession.meteocool.dataTask(with: endpoints.coverage) { [weak self] data, response, _ in
            let coverage = (response as? HTTPURLResponse)?.statusCode == 200
                ? data.flatMap { RadarCoverage(json: $0, confirmed: true) } : nil
            Task { @MainActor in
                guard let self, endpoints == self.endpoints else { return }
                self.coverageTask = nil
                guard let coverage else { return }
                self.adopt(coverage)
                // The point's readings were asked of another network, or of none.
                if self.running, self.requestedPoint != nil, self.servedNetwork != self.requestedNetwork { self.load() }
            }
        }
        coverageTask?.resume()
    }

    private func adopt(_ next: RadarCoverage) {
        let same = next == coverage
        let moved = next.absent != coverage.absent
        // Also when it is the same ground: it may be `confirmed` now.
        coverage = next
        guard !same else { return }
        compositor.setCoverage(next)
        if let step = player.step { display(frame(for: step)) }
        renderer?.setNeedsDisplay()
        schedulePrepare()
        if moved { onCoverage?() }
    }

    /// Several nudges in a row fetch the series once.
    private func scheduleRefresh(after delay: TimeInterval) {
        let due = Date().addingTimeInterval(delay)
        if let refreshAt, refreshAt <= due { return }
        refreshAt = due
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAt = nil
                self?.load()
            }
        }
    }

    // MARK: - Steps

    /// The longest the step on screen stands in for one whose pictures do
    /// not all come: an empty map is worse than one a step behind, but not
    /// for ever (core's `LINGER_MS`).
    static let linger: TimeInterval = 5

    private func showStep(_ step: Int) {
        let frame = frame(for: step)
        let showing = scene.frames.current
        // The picture moves to a step only once every tile of it in view is
        // ready (`FrameSwitchRules.settled`), or its preview covers the
        // rest, blurred but of the time asked for, each tile replacing the
        // blur as it comes: until then the step before stays whole, never two
        // times in one picture, whether played to (the player waits for it a
        // moment, `RadarPlayer.isReady`) or scrubbed to.
        if showing.layers.isEmpty || frame == showing || isReady(frame) || isPreviewed(frame) || standsIn(frame) {
            display(frame)
        } else {
            heldFrame = frame
            heldIndex = player.index
            // From the first step held: a hand moving on does not put it off.
            if holdTimer == nil {
                holdTimer = Timer.scheduledTimer(withTimeInterval: Self.linger, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let held = self.heldFrame else { return }
                        self.display(held)
                    }
                }
            }
        }
        askedAt = CACurrentMediaTime()
        rest(frame)
        updateOpacity()
        prepareAhead()
        prefetch()
        onStep?(step)
    }

    /// When the step on screen, or the one held for, was asked for.
    private var askedAt: CFTimeInterval = 0

    /// How much longer, in seconds, the step asked for waits before its own
    /// tiles are asked for. Shown at once from its preview under a hand on
    /// the timeline, `PreviewTileRules.rest`: the needle may only be passing
    /// over it. Held with nothing of it to show, the rest as well, and up to
    /// `PreviewTileRules.previewWait` in all while its preview is on its way
    /// (`FrameSwitchRules.waitsToAsk`).
    private func restLeft(_ frame: RadarFrameRef) -> TimeInterval {
        let waited = (CACurrentMediaTime() - askedAt) * 1000
        let rest = PreviewTileRules.rest * 1000
        guard heldFrame == frame else { return player.grabbed ? max(0, rest - waited) / 1000 : 0 }
        return FrameSwitchRules.waitsToAsk(waited, showsAnother: !scene.frames.current.layers.isEmpty,
                                           previewDue: compositor.awaitsPreview(frame), rest: rest,
                                           previewWait: PreviewTileRules.previewWait * 1000) / 1000
    }

    /// A step the needle crosses has its preview drawn and its own tiles
    /// asked for only once it has stayed on it a moment (`restLeft`): the
    /// steps it only passed over are not in the way of the one it stopped
    /// on, nor of the previews still coming.
    private func rest(_ frame: RadarFrameRef) {
        guard running else { return }
        restTimer?.invalidate()
        restTimer = nil
        let left = restLeft(frame)
        guard left > 0 else {
            if !scene.rested {
                scene.rested = true
                renderer?.setNeedsDisplay()
                prepareAhead()
                prefetch()
            }
            return
        }
        scene.rested = false
        restTimer = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.rest(frame) }
        }
    }

    /// Puts a step on screen: every tile of it in one redraw.
    private func display(_ frame: RadarFrameRef) {
        heldFrame = nil
        heldIndex = nil
        holdTimer?.invalidate()
        holdTimer = nil
        shownTiles = Set(frame.layers.map(\.tileId))
        if scene.show(frame) { renderer?.setNeedsDisplay() }
        onDisplay?()
    }

    /// The step on screen (the newest when there is none yet) as one
    /// picture of `rect`, `pixels` square, for the 3D map's ground. Nil while
    /// tiles it needs are still loading: they are asked for, so try again.
    func drape(_ rect: MKMapRect, pixels: Int, completion: @escaping @MainActor (CGImage?) -> Void) {
        guard let step = player.step ?? player.timeline.now, rect.width > 0, rect.width.isFinite, rect.minX.isFinite, rect.minY.isFinite
        else { return completion(nil) }
        let frame = self.frame(for: step)
        let compositor = self.compositor
        // As many tiles across as the picture has room for at their own size.
        let wanted = Int((log2(MKMapSize.world.width * Double(pixels) / (512 * rect.width))).rounded())
        let z = frame.zoom(for: max(RadarLayer.minZoom, wanted))
        DispatchQueue.global(qos: .userInitiated).async {
            var images: [(CGImage, MKMapRect)] = []
            var pending = false
            for tile in frame.tiles(z: z, in: rect) {
                switch compositor.picture(frame, z: z, x: tile.x, y: tile.y, priority: 1) {
                case .image(let image): images.append((image, RadarTileKey.mapRect(z: z, x: tile.x, y: tile.y)))
                case .empty: break
                case .pending: pending = true
                }
            }
            var picture: CGImage?
            if !pending, let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                // Map points, rows down, as the overlay draws them.
                let scale = Double(pixels) / rect.width
                context.translateBy(x: 0, y: CGFloat(pixels))
                context.scaleBy(x: scale, y: -scale)
                context.translateBy(x: -rect.minX, y: -rect.minY)
                context.interpolationQuality = .none
                for (image, tileRect) in images { RadarCompositor.drawTile(image, in: tileRect, context: context) }
                picture = context.makeImage()
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(picture) } }
        }
    }

    func frame(for step: Int) -> RadarFrameRef {
        RadarFrameRef(layers: player.timeline.layers[step] ?? [], coverage: coverage)
    }

    /// The tile zoom the map is drawn at. A map launched in the background
    /// is not laid out yet: no width, no scale.
    private var drawZoom: Int {
        guard let mapView, mapView.visibleMapRect.width > 0, mapView.bounds.width > 0 else { return 6 }
        return scene.zoom ?? RadarTileKey.zoom(forScale: Double(mapView.bounds.width) / mapView.visibleMapRect.width)
    }

    private func isReady(_ frame: RadarFrameRef) -> Bool {
        guard let mapView else { return true }
        return compositor.isReady(frame, zoom: drawZoom, in: mapView.visibleMapRect)
    }

    private func isReady(_ step: Int) -> Bool {
        isReady(frame(for: step))
    }

    /// Whether a step's preview, with what pictures of it are ready, covers the view.
    private func isPreviewed(_ frame: RadarFrameRef) -> Bool {
        guard let mapView else { return false }
        return compositor.isPreviewed(frame, zoom: drawZoom, in: mapView.visibleMapRect)
    }

    /// While the map is being zoomed or panned, a step is moved to on less: a
    /// preview that covers only part of the view will do, as the ground at
    /// the edges is new to every step alike; so will its own pictures of
    /// the zoom next to the one drawn, coarser or finer.
    private func standsIn(_ frame: RadarFrameRef) -> Bool {
        guard moving, let mapView else { return false }
        let visible = mapView.visibleMapRect, zoom = drawZoom
        return compositor.isPreviewed(frame, zoom: zoom, in: visible, partly: true)
            || compositor.isReady(frame, zoom: zoom - 1, in: visible) || compositor.isReady(frame, zoom: zoom + 1, in: visible)
    }

    /// Pictures were put together: a held step may be ready now, and the
    /// one asked for no longer waiting for its preview.
    private func prepared() {
        guard running else { return }
        if let held = heldFrame, isReady(held) || isPreviewed(held) { display(held) }
        if !scene.rested { rest(heldFrame ?? scene.frames.current) }
        updatePreloaded()
    }

    /// Which steps are ready to show, for the strip's preload fill.
    private func updatePreloaded() {
        let timeline = player.timeline
        let ready = Set(timeline.steps.filter { timeline.isPlayable($0) && !(timeline.layers[$0]?.isEmpty ?? true) && isReady($0) })
        if ready != player.preloaded { player.preloaded = ready }
    }

    /// What is fetched and put together ahead (core's `preloadMode`): every
    /// step, as the native map always has; on a slow or data-saving
    /// connection only the next few while playing, the previews alone under
    /// a hand, and otherwise the step on screen alone. All but the last load
    /// every step's preview too, before the steps' own tiles.
    var preloadMode: PlaybackRules.PreloadMode {
        let shown = visible && !player.timeline.steps.isEmpty
        guard slow else { return shown ? .all : .none }
        return PlaybackRules.preloadMode(setting: true, radarShown: shown, browsing: player.playing || player.grabbed || !player.isLive,
                                         playing: player.playing, slow: true)
    }

    /// The steps whose pictures are put together ahead, the one on screen
    /// first: while playing, in the order playing reaches them (core's
    /// `playOrder`); while paused, nearest first either side, for scrubbing.
    private func stepsAhead(from start: Int) -> [Int] {
        let steps = player.timeline.steps
        switch preloadMode {
        case .none, .previews:
            return [start]
        case .ahead:
            return player.playing ? PlaybackRules.playOrder(from: start, next: player.nextIndex(after:), max: PlaybackRules.aheadOnSlow + 1)
                : [start] + Array((start + 1 ..< steps.count).prefix(PlaybackRules.aheadOnSlow))
        case .all:
            if player.playing { return PlaybackRules.playOrder(from: start, next: player.nextIndex(after:), max: 10) }
            var order = [start]
            for distance in 1 ..< steps.count where order.count < 14 {
                for i in [start + distance, start - distance] where steps.indices.contains(i) { order.append(i) }
            }
            return order
        }
    }

    /// Puts the pictures of the steps coming up together ahead of time.
    private func prepareAhead() {
        guard running else { return }
        let steps = player.timeline.steps
        guard !steps.isEmpty, let mapView, mapView.bounds.width > 0 else { return }
        let start = heldIndex ?? player.index
        var order = stepsAhead(from: start)
        // A step the needle may only be passing over waits for it to rest.
        if !scene.rested { order.removeAll { $0 == start } }
        var seen = Set<String>()
        let frames = order.map { frame(for: steps[$0]) }.filter { seen.insert($0.key).inserted }
        // A margin around the view: MapKit draws a little past its edges.
        let visible = mapView.visibleMapRect
        compositor.prepare(frames, zoom: drawZoom, in: visible.insetBy(dx: -visible.width / 4, dy: -visible.height / 4))
        compositor.preparePreviews(previewSteps.map { frame(for: steps[$0]) }, zoom: drawZoom, view: visible)
    }

    /// The steps whose previews are kept, nearest the needle first: every
    /// one the needle can reach (`preloadPreviews`); playing, in the order
    /// the loop shows them first.
    private var previewSteps: [Int] {
        guard preloadMode != .none else { return [] }
        let timeline = player.timeline
        let reachable = timeline.steps.indices.filter { timeline.isPlayable(timeline.steps[$0]) }
        let start = heldIndex ?? player.index
        let near = PlaybackRules.preloadOrder(reachable, from: start)
        guard player.playing else { return near }
        return PlaybackRules.playOrder(from: start, next: player.nextIndex(after:), max: reachable.count) + near
    }

    /// Several arrivals in a row prepare once.
    private func schedulePrepare() {
        guard running, !prepareScheduled else { return }
        prepareScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                self?.prepareScheduled = false
                self?.prepareAhead()
            }
        }
    }

    private func tileArrived(_ key: RadarTileKey) {
        guard running else { return }
        schedulePrepare()
        guard shownTiles.contains(key.tileId) else { return }
        renderer?.setNeedsDisplay(key.mapRect)
    }

    /// The step on screen's tiles first (once the needle rests on it), then
    /// every step's preview, then the others' own nearest first (core's
    /// `precacheForecast`), at the zoom MapKit draws.
    private func prefetch() {
        let timeline = player.timeline
        // Stopped: a tile landing or the map moving offscreen plans nothing; `wake` plans again.
        guard running, !timeline.steps.isEmpty, let mapView, mapView.bounds.width > 0 else { return }
        let visible = mapView.visibleMapRect
        let zoom = drawZoom
        var plan: [RadarTileKey: Int] = [:]
        func add(_ step: Int, zoom: (RadarLayer) -> Int?, priority: Int) {
            for layer in timeline.layers[step] ?? [] {
                guard let z = zoom(layer),
                      let range = RadarTileKey.range(z: z, covering: coverage.bounds(of: layer.clip).intersection(visible)) else { continue }
                for x in range.x {
                    for y in range.y where layer.index.has(z: z, x: x, y: y) {
                        let key = RadarTileKey(layer, z: z, x: x, y: y)
                        plan[key] = min(plan[key] ?? .max, priority)
                    }
                }
            }
        }
        // The previews' tiles: a few zooms up, one or two a layer.
        let preview = RadarCompositor.previewPriority
        for i in previewSteps {
            let frame = frame(for: timeline.steps[i])
            guard let pz = PreviewTileRules.previewZoom(frame.zoom(for: zoom), minZ: RadarLayer.minZoom) else { continue }
            add(timeline.steps[i], zoom: { max(RadarLayer.minZoom, min(pz, $0.maxZoom)) }, priority: preview)
        }
        let order = preloadMode == .all ? timeline.steps.indices.sorted { abs($0 - player.index) < abs($1 - player.index) }
            : stepsAhead(from: player.index)
        for i in order {
            let distance = abs(i - player.index)
            add(timeline.steps[i], zoom: { max(RadarLayer.minZoom, min(zoom, $0.maxZoom)) },
                priority: distance == 0 && scene.rested ? 0 : preview + 1 + distance)
            if plan.count > 1200 { break }
        }
        // Under a hand, every step's preview before any other step's tiles.
        store.replacePlan(plan, holdBehind: PlaybackRules.previewsFirst(playing: player.playing) ? preview : nil)
    }

    // MARK: - Look

    /// 0.75 as core draws the radar; fainter while it is behind (core's
    /// `lib/freshness.ts`), so an old picture does not pass for the weather now.
    private var opacity: CGFloat {
        guard visible || underlay else { return 0 }
        // Under the lightning map's strikes (`RAIN_UNDERLAY_OPACITY`).
        if !visible { return 0.3 }
        return 0.75 * (stale ? 0.45 : 1) * (dimmed ? 0.55 : 1) * (siteDimmed ? SiteSweeps.compositeDim : 1)
    }

    private func updateOpacity() {
        renderer?.alpha = opacity
    }

    /// Hides or shows the radar, for maps that draw something else.
    var visible = true {
        didSet { updateOpacity() }
    }

    /// Faint, under another map (the lightning map's rain).
    var underlay = false {
        didSet { updateOpacity() }
    }

    /// Core's credit per network (`layers/attributions.ts`). The United
    /// States' is public domain, so it carries no ©; its mosaic takes in
    /// southern Canada, credited in the words Environment Canada asks for.
    static let noaaCredit = "NOAA/NWS, NOAA/NSSL MRMS. Canadian radar data was provided courtesy of Environment Canada"
    private static let networkCredits = [
        "ch": "© MeteoSwiss", "fr": "© Météo-France", "cz": "© ČHMÚ", "pl": "© IMGW-PIB", "be": "© RMI, © VMM",
        "sk": "© SHMÚ", "lt": "© LHMT", "ee": "© Keskkonnaagentuur", "ie": "© Met Éireann (CC BY 4.0)", "hr": "© DHMZ",
        "dk": "© DMI", "nl": "© KNMI", "fi": "© FMI", "se": "© SMHI", "no": "© MET Norway",
        "hu": "© HungaroMet", "is": "© Icelandic Meteorological Office", "mt": "© Malta MET Office",
        "at": "© GeoSphere Austria, Meteopress", "ro": "© ANM", "es": "© AEMET", "us": noaaCredit,
    ]

    /// Who a network's radar is from.
    static func credit(network: String) -> String? {
        network == "de" ? "© DWD" : networkCredits[network]
    }

    /// Who the radar on screen is from, as core credits each visible layer.
    func credits(in visible: MKMapRect) -> [String] {
        var names: [String] = []
        for layer in shownLayers where coverage.bounds(of: layer.clip).intersects(visible) {
            if layer.key == "de" { names.insert("© DWD", at: 0) } else if let name = Self.networkCredits[layer.key] { names.append(name) }
        }
        return names
    }
}
