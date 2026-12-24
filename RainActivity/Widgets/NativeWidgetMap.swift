import ImageIO
import MapKit
import UIKit

/// A MapKit basemap with the same value tiles, palette and coverage clipping
/// as the app. Only one radar tile is composed at a time, and drawn into
/// every appearance's canvas; the interactive map's large playback caches
/// are never created in the widget extension.
enum NativeWidgetMap {
    struct Projection: Codable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        func position(of coordinate: CLLocationCoordinate2D, image: CGSize, frame: CGSize) -> CGPoint {
            let point = MKMapPoint(coordinate)
            let scale = max(frame.width / image.width, frame.height / image.height)
            return CGPoint(x: frame.width / 2 + ((point.x - x) / width - 0.5) * image.width * scale,
                           y: frame.height / 2 + ((point.y - y) / height - 0.5) * image.height * scale)
        }
    }

    struct Picture: Codable, Sendable {
        let data: Data
        let projection: Projection
        let rendered: Date
    }

    /// One picture per style, in order, nil where its basemap failed. The
    /// styles share the series, the radar tiles and their decoding: only
    /// the basemap differs between the light and the dark map. All nil when
    /// the radar is incomplete: a partial picture must not look like dry weather.
    @MainActor static func render(card: PreviewCard, pixels: CGSize, styles: [MapStyle],
                                  endpoints: NativeMapEndpoints, session: URLSession) async -> [Picture?] {
        let blank = [Picture?](repeating: nil, count: styles.count)
        guard pixels.width > 0, pixels.height > 0, let colormap = styles.first?.colormap,
              styles.allSatisfy({ $0.product == styles[0].product && $0.colormap == colormap }) else { return blank }
        // Each further appearance's snapshot may take its 8 s before the tiles are asked for.
        let deadline = Date().addingTimeInterval(20 + 8 * Double(styles.count - 1))
        let product = RadarProduct(setting: styles[0].product)
        let seriesURL = endpoints.timeseries(latitude: nil, longitude: nil, network: nil,
                                              products: product.timeseriesProducts)
        guard let data = await fetch(seriesURL, session: session, deadline: deadline),
              var series = try? RadarSeries.decode(data) else { return blank }
        if series.networks?["us"] != nil, product.unitedStatesProduct != nil {
            let usURL = endpoints.timeseries(latitude: nil, longitude: nil, network: nil, products: product.allTimeseriesProducts)
            guard let data = await fetch(usURL, session: session, deadline: deadline),
                  let complete = try? RadarSeries.decode(data) else { return blank }
            series = complete
        }
        let timeline = RadarTimeline(series: series, clock: series.serverTime, product: product)
        guard let now = timeline.now, let layers = timeline.layers[now], !layers.isEmpty,
              series.replay == true || abs(Int(Date().timeIntervalSince1970) - now) < RadarTimeline.networkFreshness else {
            return blank
        }

        // Match the preview card's geographic extent after its center crop.
        // Native snapshots use the widget's aspect ratio, including portrait XL.
        let crop = max(pixels.width / card.size.width, pixels.height / card.size.height)
        let units = MKMapSize.world.width / (256 * pow(2, card.zoom))
        let center = MKMapPoint(CLLocationCoordinate2D(latitude: card.latitude, longitude: card.longitude))
        let width = pixels.width / crop * units, height = pixels.height / crop * units
        let rect = MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        let reduction = min(1, 1200 / max(pixels.width, pixels.height))
        let size = CGSize(width: (pixels.width * reduction).rounded() / 2,
                          height: (pixels.height * reduction).rounded() / 2)
        // Each style's basemap drawn into its own canvas; the snapshot is let
        // go at once, so only the canvases stay in the extension's memory.
        var canvases: [Canvas?] = []
        for style in styles {
            canvases.append(await canvas(rect: rect, size: size, style: style))
        }
        guard let first = canvases.lazy.compactMap({ $0 }).first else { return blank }
        let visible = MKMapRect(x: first.projection.x, y: first.projection.y,
                                width: first.projection.width, height: first.projection.height)
        // Without the clipping document, adjacent countries would be missing.
        guard let coverage = await coverage(of: series, in: visible, endpoints: endpoints, session: session, deadline: deadline),
              !coverage.domains.isEmpty else { return blank }
        let frame = RadarFrameRef(layers: layers, coverage: coverage)
        let z = frame.zoom(for: RadarTileKey.zoom(forScale: Double(first.context.width) / visible.width))
        let tiles = frame.tiles(z: z, in: visible)
        guard !tiles.isEmpty, tiles.count <= 36 else { return blank }
        for tile in tiles {
            let area = RadarTileKey.mapRect(z: z, x: tile.x, y: tile.y)
            var sources: [(RadarLayer, RadarTileKey, CGImage)] = []
            for layer in layers where coverage.bounds(of: layer.clip).intersects(area) {
                let palette = RadarLUT(encoding: layer.encoding, palette: colormap)
                let sourceZ = min(z, layer.maxZoom)
                let key = RadarTileKey(layer, z: sourceZ, x: tile.x >> (z - sourceZ), y: tile.y >> (z - sourceZ))
                guard layer.index.has(z: key.z, x: key.x, y: key.y) else { continue }
                guard let png = await fetch(key.url(base: endpoints.tiles), session: session, deadline: deadline) else {
                    return blank // A partial picture must not look like dry weather.
                }
                if png.isEmpty { continue } // A 404 is an unpublished, empty tile.
                guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      properties[kCGImagePropertyPixelWidth] as? Int == 512,
                      properties[kCGImagePropertyPixelHeight] as? Int == 512,
                      let grey = GreyPNG.decode(png) else { return blank }
                if let image = palette.colour(grey) { sources.append((layer, key, image)) }
            }
            if sources.isEmpty { continue }
            guard let image = RadarCompositor.compose(sources, into: area, coverage: coverage) else { return blank }
            for canvas in canvases.compactMap({ $0 }) { canvas.draw(image, over: area) }
        }
        guard !Task.isCancelled else { return blank }
        return canvases.map { canvas in
            guard let canvas, let image = canvas.context.makeImage(), let png = UIImage(cgImage: image).pngData() else { return nil }
            return Picture(data: png, projection: canvas.projection, rendered: Date(timeIntervalSince1970: Double(now)))
        }
    }

    /// The ground each network draws on: the copy in the app, unless the map
    /// reaches a recent network the series has no frame of. A backend older
    /// than the app still draws that network's neighbours there, so it is
    /// asked, and nil when it does not say.
    private static func coverage(of series: RadarSeries, in visible: MKMapRect, endpoints: NativeMapEndpoints,
                                 session: URLSession, deadline: Date) async -> RadarCoverage? {
        let bundled = RadarCoverage.bundled()
        let unheard = RadarCoverage.recentNetworks.contains { code in
            series.networks?[code]?.isEmpty ?? true && bundled.domains[code]?.exclusiveBounds.intersects(visible) == true
        }
        guard unheard else { return bundled }
        return await fetch(endpoints.coverage, session: session, deadline: deadline).flatMap { RadarCoverage(json: $0, confirmed: true) }
    }

    /// A style's basemap, drawn and waiting for the radar over it.
    private struct Canvas {
        let context: CGContext
        let projection: Projection

        /// The radar over `area`, where MapKit's snapshot puts it: Mercator
        /// is linear, so the projection places it as `snapshot.point(for:)` does.
        func draw(_ image: CGImage, over area: MKMapRect) {
            let width = Double(context.width), height = Double(context.height)
            let left = (area.minX - projection.x) / projection.width * width
            let right = (area.maxX - projection.x) / projection.width * width
            let top = (area.minY - projection.y) / projection.height * height
            let bottom = (area.maxY - projection.y) / projection.height * height
            context.draw(image, in: CGRect(x: left, y: height - bottom, width: right - left, height: bottom - top))
        }
    }

    @MainActor private static func canvas(rect: MKMapRect, size: CGSize, style: MapStyle) async -> Canvas? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = size
        options.scale = 2
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = style.isDark ? .dark : .light
            traits.displayScale = 2
        }
        let busy = style.baseLayer == "osm" || style.baseLayer == "cyclosm"
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: busy ? .default : .muted)
        configuration.pointOfInterestFilter = style.baseLayer == "cyclosm"
            ? MKPointOfInterestFilter(including: [.park, .nationalPark, .campground, .beach]) : .excludingAll
        options.preferredConfiguration = configuration
        let snapshotter = MKMapSnapshotter(options: options)
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            snapshotter.cancel()
        }
        defer { timeout.cancel() }
        guard let snapshot = try? await snapshotter.start(), let base = snapshot.image.cgImage,
              !Task.isCancelled else { return nil }
        timeout.cancel()
        // MapKit can return the device's scale despite the requested scale.
        let outputScale = min(1, 1200 / Double(max(base.width, base.height)))
        let outputWidth = Int((Double(base.width) * outputScale).rounded())
        let outputHeight = Int((Double(base.height) * outputScale).rounded())

        // Derive the projection from MapKit's actual output, which can adjust
        // the requested extent. Use it for both the radar and the place marker.
        let top = snapshot.point(for: rect.origin.coordinate)
        let bottom = snapshot.point(for: MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate)
        let sx = (bottom.x - top.x) / rect.width, sy = (bottom.y - top.y) / rect.height
        guard sx > 0, sy > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: outputWidth, height: outputHeight,
                                      bitsPerComponent: 8, bytesPerRow: outputWidth * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let projection = Projection(x: rect.minX - top.x / sx, y: rect.minY - top.y / sy,
                                    width: snapshot.image.size.width / sx, height: snapshot.image.size.height / sy)
        context.draw(base, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        context.interpolationQuality = .none
        context.setAlpha(0.75)
        return Canvas(context: context, projection: projection)
    }

    private static func fetch(_ url: URL, session: URLSession, deadline: Date) async -> Data? {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0, !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = min(5, remaining)
        request.setValue(UserAgent.value, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404, url.pathExtension == "png" { return Data() }
        return http.statusCode == 200 && !data.isEmpty ? data : nil
    }
}
