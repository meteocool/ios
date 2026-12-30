//
//  StormFeed.swift
//  meteocool
//
//  What the AR storm view knows about the weather around the viewer.
//

import Foundation

// MARK: - Wire models

/// One storm with a radar volume built for it, from `GET /cells/volumes`.
/// Found in the column-maximum composite, not in
/// KONRAD3D, so most of them have no tracked cell.
struct StormEntry: Decodable, Sendable, Equatable {
    let code: String
    let network: String?
    /// The core's peak, and the centre of its box.
    let lon: Double
    let lat: Double
    /// The volume file's path, relative to the asset host.
    let path: String
    let tier: Int?
    let peakDbz: Double?
    let areaKm2: Double?
    let coverage: Double?
    let bytes: Int?
    let scannedAt: String?
    let referenceTime: String?
    /// The Web Mercator tile the box fills, z, x, y; nil before tiles.
    let tile: [Int]?
    /// The code of the tile holding the peak of this tile's storm: one storm's
    /// tiles share it. Nil before tiles, when a box was a storm of its own.
    let system: String?
    /// A zoom-9 tile for a map zoomed out, listed only with `?coarse=true`,
    /// which this view does not ask for.
    let coarse: Bool?
    /// Changes when the volume is replaced at its path; nil from an older backend.
    var version: String?

    /// Which contents of its path is listed: its version, or its size from a
    /// backend that gives none. A scan built again puts its volumes at the
    /// same paths, so a path alone does not say what is there. Nil when the
    /// list says neither, which replaces nothing.
    var edition: String? { version ?? bytes.map(String.init) }

    /// Whether what is held of the path is no longer what the list has there.
    static func isReplaced(_ held: String?, by edition: String?) -> Bool { edition != nil && edition != held }

    /// Whether the radars saw it well enough to cut open.
    var openable: Bool { (tier ?? 2) >= 2 }
    /// The storm it is part of: its `system`, or the box itself before tiles.
    var stormKey: String { system ?? path }
    /// The zoom-9 tile a fine tile lies in, whose coarse volume can stand in
    /// for it far away; nil for a coarse tile or a box from before tiles.
    var coarseParent: [Int]? {
        guard let tile, tile.count == 3, tile[0] > 9 else { return nil }
        let shift = tile[0] - 9
        return [9, tile[1] >> shift, tile[2] >> shift]
    }

    /// Whether a point lies in the map tile it fills; false before tiles.
    func tileContains(lat: Double, lon: Double) -> Bool {
        guard let tile, tile.count == 3 else { return false }
        let n = pow(2, Double(tile[0]))
        let φ = lat * .pi / 180
        guard let x = Int(exactly: ((lon + 180) / 360 * n).rounded(.down)),
              let y = Int(exactly: ((1 - log(tan(φ) + 1 / cos(φ)) / .pi) / 2 * n).rounded(.down)) else { return false }
        return x == tile[1] && y == tile[2]
    }

    /// Whether it is the tile its storm is named after, the one holding the peak.
    var isStormPeak: Bool { system == nil || system == code }
    /// Its 3D texture's bytes before it has loaded, as the volume files are
    /// built: 104 voxels across a zoom-10 tile, 52 for a
    /// zoom-11 core tile or a coarse zoom-9 one, a voxel of apron each side,
    /// 32 levels; 160 x 160 x 32 for a box from before tiles.
    var estimatedTextureBytes: Int {
        guard let zoom = tile?.first else { return 160 * 160 * 32 * 2 }
        let across = zoom == 10 ? 104 : 52
        return (across + 2) * (across + 2) * 32 * 2
    }
    /// The newest sweep in the box, falling back to the composite's scan.
    var scanDate: Date? { ISODate.parse(scannedAt) ?? ISODate.parse(referenceTime) }
}

struct VolumeIndex: Decodable, Sendable {
    let referenceTime: String?
    let volumes: [StormEntry]?
}

/// A KONRAD3D cell from `GET /cells/current`: what DWD
/// measured about a tracked storm.
struct TrackedCell: Decodable, Sendable {
    struct VolumeRef: Decodable, Sendable { let path: String }
    struct ForecastPoint: Decodable, Sendable {
        let t: String
        let lon: Double
        let lat: Double
        let majorKm: Double?
        let minorKm: Double?
        let angleDeg: Double?
    }

    let code: String
    let t: String?
    let lon: Double
    let lat: Double
    let maxDbz: Double?
    let echoTopM: Double?
    let echoBottomM: Double?
    let headingDeg: Double?
    let speedKmh: Double?
    let severity: Int?
    let hailFlag: Int?
    let gustFlag: Int?
    let heavyRainFlag: Int?
    let gustKmh: Double?
    let lightningRate: Int?
    let lightningJumps: Int?
    let mesoSeverity: Int?
    let mesoRotMs: Double?
    let vil: Double?
    let areaKm2: Double?
    let forecast: [ForecastPoint]?
    /// The box this cell's centroid stands in, if one was built.
    let volume: VolumeRef?
    /// Its outline, `[lon, lat]`, and each threshold's area, top and volume:
    /// what the 3D map's cell solids are built from (`CellVolume`).
    let polygon: [[Double]]?
    let structure: [CellThreshold]?
}

struct CellIndex: Decodable, Sendable {
    let referenceTime: String?
    let cells: [TrackedCell]?
}

/// A cell's history from `GET /cells/tracks`: the path
/// its centroid took, and the place it is described against.
struct CellTrack: Decodable, Sendable {
    struct Placement: Decodable, Sendable {
        let place: String
        let kind: String?
        let distanceKm: Double
        let direction: String?
        let bearingDeg: Double?
    }
    struct Properties: Decodable, Sendable {
        let code: String
        let active: Bool?
        let placement: Placement?
    }

    let properties: Properties
    /// `[lon, lat]` centroids, oldest first. A one-step track is a single point.
    let path: [[Double]]

    enum CodingKeys: String, CodingKey { case properties, geometry }
    enum GeometryKeys: String, CodingKey { case type, coordinates }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        properties = try container.decode(Properties.self, forKey: .properties)
        let geometry = try container.nestedContainer(keyedBy: GeometryKeys.self, forKey: .geometry)
        if let line = try? geometry.decode([[Double]].self, forKey: .coordinates) {
            path = line.allSatisfy { $0.count >= 2 } ? line : []
        } else if let point = try? geometry.decode([Double].self, forKey: .coordinates), point.count >= 2 {
            path = [point]
        } else {
            path = []
        }
    }
}

struct TrackCollection: Decodable, Sendable {
    let features: [CellTrack]?
}

/// A strike from `GET /lightning_cache`. `lon` and `lat` are EPSG:3857
/// metres despite their names; `time` is epoch milliseconds.
private struct WireStrike: Decodable { let lat: Double; let lon: Double; let time: Double }
/// A detection from `GET /mesocyclones/all/`, in the same projected metres.
private struct WireMesocyclone: Decodable { let lat: Double; let lon: Double; let diameter: Double?; let intensity: Int?; let time: Double? }

struct LightningStrike: Sendable {
    let lat: Double
    let lon: Double
    let time: Date
}

struct Mesocyclone: Sendable {
    let lat: Double
    let lon: Double
    let diameterM: Double
    let intensity: Int
}

enum ISODate {
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        // BSON keeps no offset, and an older wire format sent naive UTC.
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.date(from: value)
    }
}

// MARK: - The feed

/// Polls the data service for the storms around a point, and keeps the
/// volumes of the ones worth drawing in memory.
///
/// The volume list is one small request for the whole continent; each volume is 1.6 MB once inflated, so only the nearest few, the
/// ones in front of the camera first, are held. The rest are listed with
/// their position, which is enough for a label.
@MainActor
final class StormFeed {
    enum Status: Equatable {
        case loading
        case ready
        case failed
    }

    /// Storms further than this are not drawn: past it a storm is below the
    /// horizon or a sliver on it.
    static let rangeMetres = 180_000.0
    /// 3D texture held at once, in bytes. A storm is as many tiles as it
    /// needs, so the budget is bytes rather than boxes: about 46 zoom-10 tiles,
    /// or 20 of the 40 km boxes from before tiles. Core's 3D map holds 39 MB.
    static let residentBytes = 32 * 1024 * 1024
    /// Beyond this, a storm is drawn from its coarse tiles: at 90 km a 250 m
    /// voxel is a sixth of a degree, finer than the half-resolution pass can
    /// show, and a coarse tile costs a sixteenth of the fine ones it covers.
    static let coarseBeyondMetres = 90_000.0
    /// Held beyond the budget before anything is let go, so turning round
    /// does not refetch what was just dropped.
    static let spareBytes = 8 * 1024 * 1024

    /// Bumped whenever what the storms are placed and drawn from changes:
    /// the boxes, their volumes and cells, or where they are seen from.
    private(set) var revision = 0
    private(set) var status: Status = .loading
    /// The storms' fine tiles, or their boxes from before tiles.
    private(set) var entries: [StormEntry] = [] { didSet { if entries != oldValue { revision &+= 1 } } }
    /// Coarse zoom-9 tiles, by `tile`: about 1 km a voxel, drawn in place of
    /// the fine tiles inside them for storms far away (see `drawUnit`).
    private(set) var coarse: [[Int]: StormEntry] = [:] { didSet { if coarse != oldValue { revision &+= 1 } } }
    private(set) var volumes: [String: StormVolume] = [:] {
        didSet {
            if volumes.count != oldValue.count
                || volumes.contains(where: { path, volume in oldValue[path] == nil || oldValue[path]?.edition != volume.edition }) { revision &+= 1 }
        }
    }
    private(set) var cellsByPath: [String: TrackedCell] = [:] {
        didSet { if cellsByPath.mapValues({ $0.code + ($0.t ?? "") }) != oldValue.mapValues({ $0.code + ($0.t ?? "") }) { revision &+= 1 } }
    }
    /// The cells as last read, linked to boxes by `linkCells`.
    private(set) var cells: [TrackedCell] = [] {
        didSet { if cells.map({ $0.code + ($0.t ?? "") }) != oldValue.map({ $0.code + ($0.t ?? "") }) { revision &+= 1 } }
    }
    private(set) var tracks: [String: CellTrack] = [:]
    private(set) var strikes: [LightningStrike] = []
    private(set) var mesocyclones: [Mesocyclone] = []
    /// When the volume list was last read; nil until it has been.
    private(set) var listedAt: Date?

    /// Called on the main actor whenever anything above changes.
    var onChange: (() -> Void)?

    /// Where the viewer stands. Storms are filtered and ranked from here.
    var viewer: (lat: Double, lon: Double)? {
        didSet {
            revision &+= 1
            reconcile()
            // Tracks are asked for around the viewer; the poll's first round
            // may have gone by before there was one.
            if oldValue == nil, viewer != nil, !polls.isEmpty {
                Task { [weak self] in await self?.loadTracks() }
            }
        }
    }
    /// Where the camera looks, true azimuth in degrees; storms in front load first.
    var lookAzimuth: Double?

    /// A past window's step the storms are for (unix seconds), nil for the
    /// newest. The boxes and cells are listed again for each step; the
    /// strikes, mesocyclones and tracks are the live sky's, so none are
    /// held while it is set.
    var at: Int? {
        didSet {
            guard at != oldValue else { return }
            cancelLoads()
            pinnedScan = nil
            incoming = nil
            latestIndex = nil
            listedAt = nil
            status = .loading
            retryAfter = [:]
            volumes = [:]
            entries = []
            coarse = [:]
            cells = []
            cellsByPath = [:]
            if at != nil {
                strikes = []
                mesocyclones = []
                tracks = [:]
            }
            onChange?()
            guard !polls.isEmpty else { return }
            stepTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.loadVolumeIndex()
                guard !Task.isCancelled else { return }
                await self?.loadCells()
            }
        }
    }

    /// `at` as the boxes and cells are asked for it, after `separator`.
    private static func query(at: Int?, _ separator: String) -> String {
        at.map { separator + "at=" + RadarWindow.at($0) } ?? ""
    }

    private var stopped = false
    private var inflight: [String: Task<Void, Never>] = [:]
    private var stepTask: Task<Void, Never>?
    private var generation = 0
    private var retryAfter: [String: Date] = [:]
    /// A newer scan's list, held back until the volumes replacing the ones
    /// drawn have loaded, so a new scan replaces the storms on screen at once
    /// instead of their vanishing until it has loaded; `swapAfter` at most.
    private var incoming: VolumeIndex?
    private var incomingSince = Date.distantPast
    static let swapAfter: TimeInterval = 25
    /// An earlier scan shown in place of the newest (the 3D map's picker),
    /// and the newest list, kept for when it goes back.
    private(set) var pinnedScan: Int?
    private var scanSelection = 0
    private var latestIndex: VolumeIndex? {
        didSet { newestScan = (latestIndex?.volumes ?? []).compactMap { ScanHistory.scan(ofPath: $0.path) }.max() }
    }
    private var polls: [Task<Void, Never>] = []
    private let session: URLSession
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    var sceneTime: Date {
        at.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
    }

    func reconnect() {
        stopPolling()
        start()
    }

    func start() {
        guard polls.isEmpty else { return }
        stopped = false
        polls = [
            poll(every: .seconds(60)) { await $0.loadVolumeIndex() },
            poll(every: .seconds(60)) { await $0.loadCells() },
            poll(every: .seconds(120)) { await $0.loadTracks() },
            poll(every: .seconds(20)) { await $0.loadLightning() },
            poll(every: .seconds(60)) { await $0.loadMesocyclones() },
            // Residency follows the camera. The check is cheap and sends no request.
            poll(every: .seconds(2)) { feed in feed.reconcile() },
        ]
    }

    private func cancelLoads() {
        scanSelection += 1
        generation += 1
        stepTask?.cancel()
        stepTask = nil
        for task in inflight.values { task.cancel() }
        inflight.removeAll()
    }

    func stop() {
        stopped = true
        cancelLoads()
        stopPolling()
    }

    private func stopPolling() {
        polls.forEach { $0.cancel() }
        polls.removeAll()
    }

    /// Storms within range of the viewer, nearest first.
    var nearbyEntries: [StormEntry] {
        guard let viewer else { return entries }
        var ranked: [(entry: StormEntry, metres: Double)] = []
        for entry in entries {
            let metres = Geo.distanceBearing(fromLat: viewer.lat, lon: viewer.lon, toLat: entry.lat, lon: entry.lon).metres
            if metres <= Self.rangeMetres { ranked.append((entry, metres)) }
        }
        ranked.sort { $0.metres < $1.metres }
        return ranked.map(\.entry)
    }

    /// What is drawn for a fine tile: the coarse tile it lies in when that is
    /// listed and its middle is far away, otherwise the tile itself. Decided
    /// by the coarse tile, so all the tiles inside it go one way and the
    /// coarse tile never overlaps a fine one drawn beside it.
    func drawUnit(for entry: StormEntry) -> StormEntry {
        guard let viewer, let parent = entry.coarseParent, let coarse = coarse[parent] else { return entry }
        let metres = Geo.distanceBearing(fromLat: viewer.lat, lon: viewer.lon, toLat: coarse.lat, lon: coarse.lon).metres
        return metres > Self.coarseBeyondMetres ? coarse : entry
    }

    /// What to draw this frame, nearest storms' units first: each fine tile's
    /// draw unit, once. A coarse unit not yet loaded falls back to the fine
    /// tiles inside it that are, so a storm does not vanish while it loads.
    func drawPlan() -> [StormEntry] {
        var plan: [StormEntry] = []
        var seen: Set<String> = []
        for entry in nearbyEntries {
            var unit = drawUnit(for: entry)
            if unit.path != entry.path, volumes[unit.path] == nil { unit = entry }
            if seen.insert(unit.path).inserted { plan.append(unit) }
        }
        return plan
    }

    /// The tracked cell standing in a storm's box, if any.
    func cell(for entry: StormEntry) -> TrackedCell? { cellsByPath[entry.path] }

    func track(for entry: StormEntry) -> CellTrack? {
        guard let code = cellsByPath[entry.path]?.code else { return nil }
        return tracks[code]
    }

    private func poll(every interval: Duration, _ work: @escaping @MainActor (StormFeed) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await work(self)
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, base: URL = NetworkHelper.dataURL) async -> T? {
        guard let url = URL(string: path, relativeTo: base) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func loadVolumeIndex() async {
        let request = generation
        let index = await get(VolumeIndex.self, "cells/volumes?coarse=true" + Self.query(at: at, "&"))
        guard generation == request, !stopped, !Task.isCancelled else { return }
        guard let index else {
            if listedAt == nil { status = .failed; onChange?() }
            return
        }
        latestIndex = index
        if pinnedScan != nil {
            // An earlier scan is on show; the newest waits for "Latest".
            listedAt = Date()
            status = .ready
            onChange?()
            return
        }
        let listed = Set(entries.map(\.path) + coarse.values.map(\.path))
        if volumes.isEmpty || Set((index.volumes ?? []).map(\.path)) == listed {
            ingest(index)
            incoming = nil
        } else {
            if incoming == nil { incomingSince = Date() }
            incoming = index
        }
        listedAt = Date()
        status = .ready
        reconcile()
        onChange?()
    }

    // MARK: Earlier scans

    /// The newest scan listed, unix seconds.
    /// Kept as the list arrives: read by the 3D map's tray several times a
    /// second, and parsing every path's scan each time stalled its frames.
    private(set) var newestScan: Int?

    /// Asks the bucket for `scan`'s storms around where they are now, and
    /// shows them in place of the newest; false when it found none.
    func showScan(_ scan: Int, progress: @escaping @MainActor (Double) -> Void) async -> (found: Bool, failed: Bool) {
        guard !Task.isCancelled, !stopped else { return (false, false) }
        scanSelection += 1
        let selection = scanSelection
        let listed = latestIndex?.volumes ?? (entries + Array(coarse.values))
        let template = listed.first?.path ?? ScanHistory.fallbackTemplate
        var known: [String: Int] = [:]
        for entry in listed {
            if let network = entry.network, known[network] == nil, let at = ScanHistory.scan(ofPath: entry.path) { known[network] = at }
        }
        let session = session
        let result = await ScanHistory.find(scan: scan, places: ScanHistory.places(from: listed, viewer: viewer), template: template,
                                            knownScans: known, fetch: { path in
                                                guard let url = URL(string: path, relativeTo: NetworkHelper.assetURL) else { return nil }
                                                var request = URLRequest(url: url)
                                                request.timeoutInterval = 30
                                                let (data, response) = try await session.data(for: request)
                                                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                                                if status == 403 || status == 404 { return nil }
                                                guard (200 ..< 300).contains(status) else { throw URLError(.badServerResponse) }
                                                return try StormVolume.decode(data)
                                            }, progress: { share in
                                                if selection == self.scanSelection, !Task.isCancelled { progress(share) }
                                            })
        guard selection == scanSelection, !Task.isCancelled, result.entries.contains(where: { $0.coarse != true }) else {
            return (false, result.failed > 0)
        }
        pinnedScan = scan
        incoming = nil
        for (path, volume) in result.volumes { volumes[path] = volume }
        ingest(VolumeIndex(referenceTime: nil, volumes: result.entries))
        reconcile()
        onChange?()
        return (true, false)
    }

    /// Back to the newest scan.
    func showLatest() {
        scanSelection += 1
        guard pinnedScan != nil else { return }
        pinnedScan = nil
        if let latestIndex { ingest(latestIndex) }
        reconcile()
        onChange?()
    }

    /// The incoming list's entries that take over from volumes now drawn: the
    /// same map tile in the newer scan.
    private func replacements(in index: VolumeIndex) -> [StormEntry] {
        let shown = Set((entries + Array(coarse.values)).compactMap { volumes[$0.path] != nil ? $0.tile : nil })
        return (index.volumes ?? []).filter { entry in entry.tile.map(shown.contains) ?? false }
    }

    /// Swaps the incoming list in once its replacements are here (or have
    /// failed, or it has waited long enough).
    private func swapIfReady() {
        guard let incoming else { return }
        let waiting = replacements(in: incoming).contains { volumes[$0.path] == nil && retryAfter[$0.path] == nil }
        guard !waiting || Date().timeIntervalSince(incomingSince) > Self.swapAfter else { return }
        self.incoming = nil
        ingest(incoming)
        onChange?()
    }

    /// Take a volume list: fine tiles (and boxes from before tiles) as the
    /// storms, coarse tiles kept aside by their tile.
    func ingest(_ index: VolumeIndex) {
        let listed = index.volumes ?? []
        entries = listed.filter { $0.coarse != true }
        coarse = Dictionary(listed.compactMap { entry in entry.coarse == true ? entry.tile.map { ($0, entry) } : nil },
                            uniquingKeysWith: { first, _ in first })
        linkCells()
    }

    /// For the checks: cells as `/cells/current` would deliver them.
    func ingest(cells: [TrackedCell]) {
        self.cells = cells
        linkCells()
    }

    private func loadCells() async {
        let request = generation
        guard let index = await get(CellIndex.self, "cells/current" + Self.query(at: at, "?")), request == generation, !stopped, !Task.isCancelled else { return }
        cells = index.cells ?? []
        linkCells()
        onChange?()
    }

    /// Give each cell the box it stands in: the one its `volume` names, or,
    /// when that is not in the list held (the cells and the volumes are
    /// polled apart, and a cell names the newest scan's tile before the list
    /// has caught up), the listed tile its centroid falls in.
    func linkCells() {
        guard pinnedScan == nil else {
            cellsByPath = [:]
            return
        }
        let listed = Set(entries.map(\.path))
        var byPath: [String: TrackedCell] = [:]
        for cell in cells {
            var path = cell.volume?.path
            if path.map({ !listed.contains($0) }) ?? true {
                path = entries.first { $0.tileContains(lat: cell.lat, lon: cell.lon) }?.path
            }
            guard let path else { continue }
            // Two cells in one box: the stronger one speaks for it.
            if let other = byPath[path], (other.maxDbz ?? 0) >= (cell.maxDbz ?? 0) { continue }
            byPath[path] = cell
        }
        cellsByPath = byPath
    }

    private func loadTracks() async {
        guard let viewer, at == nil else { return }
        // About 180 km each way, which is the range storms are drawn at.
        let dLat = 1.7, dLon = 1.7 / max(cos(viewer.lat * .pi / 180), 0.2)
        let bbox = String(format: "%.3f,%.3f,%.3f,%.3f", viewer.lon - dLon, viewer.lat - dLat, viewer.lon + dLon, viewer.lat + dLat)
        guard let collection = await get(TrackCollection.self, "cells/tracks?bbox=\(bbox)"), at == nil else { return }
        var byCode: [String: CellTrack] = [:]
        for track in collection.features ?? [] where track.properties.active != false {
            byCode[track.properties.code] = track
        }
        tracks = byCode
        onChange?()
    }

    private func loadLightning() async {
        guard at == nil, let wire = await get([WireStrike].self, "lightning_cache"), at == nil else { return }
        let cutoff = Date().addingTimeInterval(-10 * 60)
        strikes = wire.compactMap { strike in
            let time = Date(timeIntervalSince1970: strike.time / 1000)
            guard time > cutoff else { return nil }
            let (lon, lat) = Geo.lonLat(mercatorX: strike.lon, y: strike.lat)
            if let viewer, Geo.distanceBearing(fromLat: viewer.lat, lon: viewer.lon, toLat: lat, lon: lon).metres > Self.rangeMetres {
                return nil
            }
            return LightningStrike(lat: lat, lon: lon, time: time)
        }
        onChange?()
    }

    private func loadMesocyclones() async {
        guard at == nil, let wire = await get([WireMesocyclone].self, "mesocyclones/all/"), at == nil else { return }
        mesocyclones = wire.map { meso in
            let (lon, lat) = Geo.lonLat(mercatorX: meso.lon, y: meso.lat)
            return Mesocyclone(lat: lat, lon: lon, diameterM: meso.diameter ?? 2000, intensity: meso.intensity ?? 0)
        }
        onChange?()
    }

    /// Fetch the volumes worth holding, and let go of the rest.
    ///
    /// Storms in front of the camera rank first, then by distance: a storm
    /// behind the viewer can wait until they turn round.
    func reconcile() {
        guard !stopped else { return }
        swapIfReady()
        // The newer scan's tiles for the ones drawn, first: they are what
        // is shown next.
        let next = incoming.map(replacements(in:)) ?? []
        // Whole storms, in front of the camera first, then nearest, until the
        // budget is spent: half a storm's tiles draws a storm with holes.
        var wanted: [StormEntry] = []
        var bytes = 0
        var ranked: [StormEntry] = []
        var seen: Set<String> = []
        for entry in rankedForResidency() {
            let unit = drawUnit(for: entry)
            if seen.insert(unit.path).inserted { ranked.append(unit) }
        }
        for entry in ranked {
            let cost = volumes[entry.path]?.textureBytes ?? entry.estimatedTextureBytes
            if bytes + cost > Self.residentBytes { break }
            bytes += cost
            wanted.append(entry)
        }
        let wantedPaths = Set(wanted.map(\.path) + next.map(\.path))
        var held = volumes.values.reduce(0) { $0 + $1.textureBytes }
        if held > Self.residentBytes + Self.spareBytes {
            for path in volumes.keys where !wantedPaths.contains(path) {
                held -= volumes[path]?.textureBytes ?? 0
                volumes[path] = nil
                if held <= Self.residentBytes { break }
            }
        }
        // A new scan replaces every path; drop volumes no longer listed at all.
        let listed = Set(entries.map(\.path) + coarse.values.map(\.path) + next.map(\.path))
        for path in volumes.keys where !listed.contains(path) { volumes[path] = nil }

        let now = Date()
        // One replaced at its path is fetched too, and stays drawn until it
        // has come. As the incoming list has it, where both name it.
        let nextPaths = Set(next.map(\.path))
        for entry in next + wanted.filter({ !nextPaths.contains($0.path) }) where inflight[entry.path] == nil {
            if let held = volumes[entry.path], !StormEntry.isReplaced(held.edition, by: entry.edition) { continue }
            if let after = retryAfter[entry.path], after > now { continue }
            // Four at a time, as core's VOLUME_FETCHES.
            guard inflight.count < 4 else { break }
            load(entry)
        }
    }

    /// Storm by storm: each ranked by its nearest tile, a storm behind the
    /// camera after every storm in front of it, and its tiles nearest first.
    private func rankedForResidency() -> [StormEntry] {
        guard let viewer else { return entries }
        let look = lookAzimuth
        let scored = nearbyEntries.map { entry -> (entry: StormEntry, score: Double) in
            let (metres, bearing) = Geo.distanceBearing(fromLat: viewer.lat, lon: viewer.lon, toLat: entry.lat, lon: entry.lon)
            var score = metres
            if let look, abs(Geo.angleDifference(bearing, look)) > 70 { score += 1_000_000 }
            return (entry, score)
        }
        var stormScore: [String: Double] = [:]
        for (entry, score) in scored { stormScore[entry.stormKey] = min(stormScore[entry.stormKey] ?? .infinity, score) }
        return scored
            .sorted { a, b in
                let sa = stormScore[a.entry.stormKey]!, sb = stormScore[b.entry.stormKey]!
                return sa != sb ? sa < sb : a.score < b.score
            }
            .map(\.entry)
    }

    private func load(_ entry: StormEntry) {
        guard let url = URL(string: entry.path, relativeTo: NetworkHelper.assetURL) else { return }
        let session = session
        inflight[entry.path] = Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let result: Result<StormVolume, Error>
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 403 || status == 404 {
                    result = .failure(VolumeGone())
                } else if !(200 ..< 300).contains(status) {
                    result = .failure(URLError(.badServerResponse))
                } else {
                    // Off the main actor: the decoder walks all 820k voxels once.
                    result = await Task.detached(priority: .userInitiated) { Result { try StormVolume.decode(data) } }.value
                }
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.inflight[entry.path] = nil
            switch result {
            case .success(var volume):
                volume.edition = entry.edition
                self.volumes[entry.path] = volume
                self.retryAfter[entry.path] = nil
            case .failure(let error) where error is VolumeGone:
                // Past its retention, or not built yet for a scan just listed;
                // core retries the latter, and so does the next index poll.
                self.retryAfter[entry.path] = Date().addingTimeInterval(20)
            case .failure:
                self.retryAfter[entry.path] = Date().addingTimeInterval(20)
            }
            self.onChange?()
            self.reconcile()
        }
    }

    private struct VolumeGone: Error {}
}
