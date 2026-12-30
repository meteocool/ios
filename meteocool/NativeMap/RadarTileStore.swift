//
//  RadarTileStore.swift
//  meteocool
//
//  Fetches, decodes and colours the radar's value tiles for the native map
//  (core's `layers/valueTiles.ts` without OpenLayers).
//

import Foundation
import MapKit

/// One value tile: `{tiles}/{bucket}/{tile_id}/{z}/{x}/{-y}.png` (core's
/// `layers/dwd.ts`), 512 px, Web Mercator, TMS y in the URL.
struct RadarTileKey: Hashable, Sendable {
    let bucket: String
    let tileId: String
    let z: Int
    let x: Int
    /// XYZ, top row 0.
    let y: Int
    /// What its bytes mean, which it is coloured by.
    let encoding: String

    init(_ layer: RadarLayer, z: Int, x: Int, y: Int) {
        (bucket, tileId, self.z, self.x, self.y, encoding) = (layer.bucket, layer.tileId, z, x, y, layer.encoding)
    }

    func url(base: URL) -> URL {
        base.appendingPathComponent("\(bucket)/\(tileId)/\(z)/\(x)/\((1 << z) - 1 - y).png")
    }

    var mapRect: MKMapRect { Self.mapRect(z: z, x: x, y: y) }

    static func mapRect(z: Int, x: Int, y: Int) -> MKMapRect {
        let size = MKMapSize.world.width / Double(1 << z)
        return MKMapRect(x: Double(x) * size, y: Double(y) * size, width: size, height: size)
    }

    /// The tiles of zoom `z` that `rect` touches.
    static func range(z: Int, covering rect: MKMapRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        guard !rect.isNull, !rect.isEmpty else { return nil }
        let n = 1 << z
        let size = MKMapSize.world.width / Double(n)
        let x0 = max(0, Int(floor(rect.minX / size))), x1 = min(n - 1, Int(floor((rect.maxX - 1e-6) / size)))
        let y0 = max(0, Int(floor(rect.minY / size))), y1 = min(n - 1, Int(floor((rect.maxY - 1e-6) / size)))
        guard x0 <= x1, y0 <= y1 else { return nil }
        return (x0 ... x1, y0 ... y1)
    }

    /// The zoom whose 512 px tiles come closest to one tile pixel per point
    /// at `zoomScale` (points per map point), as OpenLayers picks it.
    /// A scale of zero or less, or none at all, is zoom 0, not a trap.
    static func zoom(forScale zoomScale: Double) -> Int {
        let zoom = log2(MKMapSize.world.width * zoomScale / 512)
        guard zoom.isFinite else { return 0 }
        return Int(zoom.rounded())
    }
}

/// Tiles for the native radar map: fetched a few at a time, nearest frame
/// first; kept compressed, and decoded and coloured on demand, from the
/// renderer's drawing threads.
final class RadarTileStore: @unchecked Sendable {
    enum Lookup {
        case image(CGImage)
        /// Nothing to draw there: blank, or not published (404).
        case empty
        case pending
    }

    /// Called on the main queue when a tile has arrived or turned out empty.
    var onTile: (@MainActor (RadarTileKey) -> Void)?
    /// A tile asked for landed (true, a blank one too) or failed, on the
    /// fetch's own queue: the map's `tile-errors` criterion counts them
    /// (core's `radarTileOutcome`). Set before the first fetch.
    var onOutcome: (@Sendable (Bool) -> Void)?

    private let lock = NSLock()
    private let session: URLSession
    private var base: URL
    /// The reader's palette and the ink, and each encoding's table in them.
    private var lut: RadarLUT
    private var luts: [String: RadarLUT] = [:]
    /// Compressed PNGs, small: what the network delivered.
    private let pngs = NSCache<NSString, NSData>()
    /// Coloured tiles, a megabyte each, in the current palette.
    private let images = NSCache<NSString, ImageBox>()
    private var missing = Set<RadarTileKey>()
    private var pending: [RadarTileKey: Int] = [:]
    /// What is being fetched, with the priority it was asked for at.
    private var running: [RadarTileKey: (priority: Int, task: URLSessionDataTask)] = [:]
    private var generation = 0
    private var paused = false
    /// Asked for later than this priority waits while anything at it is
    /// still to come (`PlaybackRules.nextToFetch`); nil holds nothing.
    private var holdBehind: Int?
    private static let concurrency = 8

    private final class ImageBox {
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }

    init(base: URL, palette: String) {
        self.base = base
        lut = RadarLUT(palette: palette)
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = Self.concurrency
        // A tile's URL names its frame, so what was fetched once never changes.
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NativeRadarTiles")
        configuration.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 128 << 20, directory: cacheDirectory)
        configuration.timeoutIntervalForRequest = 20
        configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.value]
        session = URLSession(configuration: configuration)
        pngs.totalCostLimit = 48 << 20
        // Only on their way into a step's picture (`RadarCompositor`).
        images.totalCostLimit = 48 << 20
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// The palette and its ink, as the caches key them.
    var paletteName: String { lock.withLock { lut.id } }

    /// Already loaded values only; the stations' default never fetches weather.
    func loadedValues(_ key: RadarTileKey) -> GreyPNG.Image? {
        guard let png = lock.withLock({ pngs.object(forKey: cacheName(key, palette: false)) }) else { return nil }
        return GreyPNG.decode(png as Data)
    }

    func setPalette(_ palette: String, ink: RadarLUT.Ink? = nil) {
        let changed = lock.withLock { () -> Bool in
            let next = RadarLUT(palette: palette, ink: ink)
            guard next.id != lut.id else { return false }
            lut = next
            luts = [:]
            return true
        }
        if changed { images.removeAllObjects() }
    }

    private func cancelRequests() {
        generation += 1
        pending.removeAll()
        for request in running.values { request.task.cancel() }
        running.removeAll()
        holdBehind = nil
    }

    func setPaused(_ paused: Bool) {
        lock.withLock {
            self.paused = paused
            if paused { cancelRequests() }
        }
    }

    func setBase(_ url: URL) {
        lock.withLock {
            guard url != base else { return }
            cancelRequests()
            base = url
            missing.removeAll()
            images.removeAllObjects()
            pngs.removeAllObjects()
        }
    }

    /// The table a tile is coloured with: the palette's, or its encoding's own.
    private func table(_ encoding: String) -> RadarLUT {
        if encoding == lut.encoding { return lut }
        if let known = luts[encoding] { return known }
        let made = RadarLUT(encoding: encoding, palette: lut.name, ink: lut.ink)
        luts[encoding] = made
        return made
    }

    /// The tile as it can be drawn now, without waiting for the network.
    func lookup(_ key: RadarTileKey) -> Lookup {
        let (name, lut, isMissing, png, version) = lock.withLock {
            (cacheName(key), table(key.encoding), missing.contains(key), pngs.object(forKey: cacheName(key, palette: false)), generation)
        }
        if isMissing { return .empty }
        if let box = images.object(forKey: name) { return box.image.map(Lookup.image) ?? .empty }
        guard let png, let decoded = GreyPNG.decode(png as Data) else { return .pending }
        let image = lut.colour(decoded)
        lock.withLock {
            guard version == generation else { return }
            images.setObject(ImageBox(image), forKey: name, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
        }
        return image.map(Lookup.image) ?? .empty
    }

    /// Fetches what is missing of `keys`, sooner for a lower `priority`.
    func request(_ keys: [RadarTileKey], priority: Int) {
        lock.withLock {
            guard !paused else { return }
            for key in keys where !missing.contains(key) && running[key] == nil {
                guard pngs.object(forKey: cacheName(key, palette: false)) == nil else { continue }
                pending[key] = min(pending[key] ?? .max, priority)
            }
        }
        pump()
    }

    /// Replaces what waits to be fetched by a new plan (a moved map, another
    /// frame); fetches already under way finish. With `holdBehind`, what is
    /// asked for later than that priority waits until nothing at it is left
    /// to fetch: the steps' tiles behind the previews'.
    func replacePlan(_ plan: [RadarTileKey: Int], holdBehind: Int? = nil) {
        lock.withLock {
            guard !paused else { return }
            self.holdBehind = holdBehind
            pending = plan.filter { key, _ in
                !missing.contains(key) && running[key] == nil && pngs.object(forKey: cacheName(key, palette: false)) == nil
            }
        }
        pump()
    }

    private func pump() {
        lock.withLock {
            while !paused, running.count < Self.concurrency,
                  let key = PlaybackRules.nextToFetch(pending, running: running.values.map(\.priority), holdBehind: holdBehind),
                  let priority = pending.removeValue(forKey: key) {
                let request = URLRequest(url: key.url(base: base), cachePolicy: .returnCacheDataElseLoad)
                let version = generation
                let task = session.dataTask(with: request) { [weak self] data, response, error in
                    let status = (response as? HTTPURLResponse)?.statusCode
                    let absent = status == 404 || status == 403
                    let png = status == 200 && error == nil ? data : nil
                    let valid = png.flatMap(GreyPNG.decode) != nil
                    if status == 200, !valid { self?.session.configuration.urlCache?.removeCachedResponse(for: request) }
                    self?.finished(key, version: version, data: valid ? png : nil, absent: absent)
                }
                running[key] = (priority, task)
                task.resume()
            }
        }
    }

    private func finished(_ key: RadarTileKey, version: Int, data: Data?, absent: Bool) {
        let current = lock.withLock {
            guard version == generation else { return false }
            running[key] = nil
            if absent {
                if missing.count > 20_000 { missing.removeAll() }
                missing.insert(key)
            } else if let data {
                pngs.setObject(data as NSData, forKey: cacheName(key, palette: false), cost: data.count)
            }
            return true
        }
        guard current else { return }
        pump()
        onOutcome?(absent || data != nil)
        guard absent || data != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onTile?(key) }
        }
    }

    private func cacheName(_ key: RadarTileKey, palette: Bool = true) -> NSString {
        "\(palette ? table(key.encoding).id : "png")/\(key.bucket)/\(key.tileId)/\(key.z)/\(key.x)/\(key.y)" as NSString
    }
}
