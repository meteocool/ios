import ImageIO
import MapKit
import UIKit
import UniformTypeIdentifiers

/// Uses real MapKit snapshots and HTTP fixtures for weather. Opt in with
/// MC_NATIVE_WIDGET_CHECK=1; Apple basemap rendering requires network access.
enum NativeWidgetMapCheck {
    @MainActor static func check(in directory: URL) async -> [String] {
        var failures: [String] = []
        let suite = "NativeWidgetMapCheck.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initiallyNative = MapStyle.stored(dark: false, defaults: defaults).native
#if BETTERRAIN
        if !initiallyNative { failures.append("Better Rain must default to native maps") }
#else
        if initiallyNative { failures.append("Meteocool must preserve its web map default") }
#endif
        defaults.set(true, forKey: "nativeMap")
        defaults.set("dmax", forKey: "nativeMap.radarProduct")
        defaults.set("turbo", forKey: "radarColorMapping")
        let light = MapStyle.stored(dark: false, defaults: defaults)
        let dark = MapStyle.stored(dark: true, defaults: defaults)
        if !light.native || light.baseLayer != "light" || dark.baseLayer != "dark"
            || light.product != "dmax" || light.colormap != "turbo" || light.key == dark.key {
            failures.append("The widget must follow the app's map settings and separate its appearance caches")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WidgetRadarProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let card = PreviewCard(latitude: 48.1372, longitude: 11.5755, zoom: 9.5, wide: false)
        let pixels = CGSize(width: 660, height: 1248)
        func style(dark: Bool) -> MapStyle { MapStyle(baseLayer: dark ? "dark" : "light", colormap: "classic", native: true) }
        func render(_ mode: String, styles: [MapStyle], at selected: PreviewCard? = nil) async -> [NativeWidgetMap.Picture?] {
            let origin = URL(string: "https://widget-check.invalid/\(mode)/")!
            return await NativeWidgetMap.render(card: selected ?? card, pixels: pixels, styles: styles,
                endpoints: NativeMapEndpoints(api: origin, data: origin, tiles: origin), session: session)
        }
        func render(_ mode: String, dark: Bool = false, at selected: PreviewCard? = nil) async -> NativeWidgetMap.Picture? {
            await render(mode, styles: [style(dark: dark)], at: selected)[0]
        }
        guard let dry = await render("dry"), let rain = await render("rain"),
              let night = await render("rain", dark: true),
              let dryImage = UIImage(data: dry.data)?.cgImage,
              let rainImage = UIImage(data: rain.data)?.cgImage,
              let nightImage = UIImage(data: night.data)?.cgImage else {
            return failures + ["MapKit with valid radar tiles must produce light and dark portrait snapshots"]
        }
        try! dry.data.write(to: directory.appendingPathComponent("native-dry.png"))
        try! rain.data.write(to: directory.appendingPathComponent("native-radar.png"))
        try! night.data.write(to: directory.appendingPathComponent("native-radar-dark.png"))
        if rainImage.height > 1200 || abs(Double(rainImage.width) / Double(rainImage.height) - pixels.width / pixels.height) > 0.002 {
            failures.append("Native maps must preserve portrait proportions and bound decoded image memory")
        }
        let dryPixels = rgba(dryImage), rainPixels = rgba(rainImage), nightPixels = rgba(nightImage)
        var radarPixels = 0, darkPixels = 0
        for index in stride(from: 0, to: rainPixels.count, by: 4) {
            if abs(Int(rainPixels[index]) - Int(dryPixels[index])) > 30
                || abs(Int(rainPixels[index + 1]) - Int(dryPixels[index + 1])) > 30 { radarPixels += 1 }
            if abs(Int(rainPixels[index]) - Int(nightPixels[index])) > 30 { darkPixels += 1 }
        }
        if radarPixels < rainImage.width * rainImage.height / 4 {
            failures.append("The native snapshot must include the weather tiles, not just the basemap")
        }
        if darkPixels < rainImage.width * rainImage.height / 10 {
            failures.append("Dark appearance must render a dark Apple basemap")
        }
        let center = rain.projection.position(of: CLLocationCoordinate2D(latitude: card.latitude, longitude: card.longitude),
                                              image: pixels, frame: pixels)
        if abs(center.x - pixels.width / 2) > 2 || abs(center.y - pixels.height / 2) > 2 {
            failures.append("The native marker projection must agree with MapKit's center")
        }
        let restored = try! JSONDecoder().decode(NativeWidgetMap.Picture.self, from: JSONEncoder().encode(rain))
        if restored.data != rain.data || restored.projection.width != rain.projection.width {
            failures.append("The native cache must retain its image and marker projection")
        }
        // Light and dark together: one series and one fetch per tile, both drawn.
        let single = WidgetRadarProtocol.requests(of: "shared")
        _ = await render("shared", styles: [style(dark: false)])
        let perAppearance = WidgetRadarProtocol.requests(of: "shared") - single
        let both = await render("shared", styles: [style(dark: false), style(dark: true)])
        let together = WidgetRadarProtocol.requests(of: "shared") - single - perAppearance
        if together != perAppearance || both.count != 2 || both.contains(where: { $0 == nil }) {
            failures.append("Both appearances must share the series and tiles (\(together) requests, \(perAppearance) for one)")
        } else if let light = both[0].flatMap({ UIImage(data: $0.data)?.cgImage }), let dark = both[1].flatMap({ UIImage(data: $0.data)?.cgImage }) {
            let a = rgba(light), b = rgba(dark), r = rgba(rainImage), n = rgba(nightImage)
            let differs = stride(from: 0, to: min(a.count, b.count), by: 4).filter { abs(Int(a[$0]) - Int(b[$0])) > 30 }.count
            let offLight = stride(from: 0, to: min(a.count, r.count), by: 4).filter { abs(Int(a[$0]) - Int(r[$0])) > 30 }.count
            let offDark = stride(from: 0, to: min(b.count, n.count), by: 4).filter { abs(Int(b[$0]) - Int(n[$0])) > 30 }.count
            if differs < light.width * light.height / 10 || offLight > light.width * light.height / 100
                || offDark > dark.width * dark.height / 100 {
                failures.append("Shared light and dark maps must match the ones drawn alone")
            }
        } else {
            failures.append("Shared map images must both decode")
        }
        if await render("failure") != nil { failures.append("A failed radar tile must not produce a dry-looking map") }
        if await render("corrupt") != nil { failures.append("An invalid radar tile must not produce a dry-looking map") }
        if await render("zero") != nil { failures.append("An empty HTTP 200 tile must not produce a dry-looking map") }
        if await render("absent") == nil { failures.append("An unpublished 404 tile must remain a valid empty radar tile") }
        let us = PreviewCard(latitude: 40.7, longitude: -74, zoom: 9.5, wide: false)
        if let dry = await render("us-dry", at: us), let rain = await render("us-rain", at: us),
           let dryImage = UIImage(data: dry.data)?.cgImage, let rainImage = UIImage(data: rain.data)?.cgImage {
            try! rain.data.write(to: directory.appendingPathComponent("native-us-radar.png"))
            let a = rgba(dryImage), b = rgba(rainImage)
            let changed = stride(from: 0, to: a.count, by: 4).filter { abs(Int(a[$0]) - Int(b[$0])) > 30 }.count
            if changed < rainImage.width * rainImage.height / 10 { failures.append("US radar must cover the New York snapshot") }
        } else { failures.append("US MapKit snapshots must render measured radar") }
        // Barcelona's radar is Spain's; a backend without it draws France's there.
        let barcelona = PreviewCard(latitude: 41.39, longitude: 2.17, zoom: 9.5, wide: false)
        if let dry = await render("older-dry", at: barcelona), let rain = await render("older-rain", at: barcelona),
           let dryImage = UIImage(data: dry.data)?.cgImage, let rainImage = UIImage(data: rain.data)?.cgImage {
            let a = rgba(dryImage), b = rgba(rainImage)
            let changed = stride(from: 0, to: a.count, by: 4).filter { abs(Int(a[$0]) - Int(b[$0])) > 30 }.count
            if changed < rainImage.width * rainImage.height / 10 { failures.append("A backend without Spain's radar must have France's drawn over Barcelona") }
        } else { failures.append("A backend without Spain's radar must still give Barcelona a map") }
        if await render("older-silent", at: barcelona) != nil {
            failures.append("Ground the backend has not been heard on must not produce a dry-looking map")
        }
        print("Native MapKit snapshots: \(radarPixels) radar pixels, \(darkPixels) appearance pixels")
        return failures
    }

    private static func rgba(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}

private final class WidgetRadarProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "widget-check.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    static func requests(of mode: String) -> Int { lock.withLock { counts[mode] ?? 0 } }

    override func startLoading() {
        let url = request.url!
        let mode = url.pathComponents[1]
        Self.lock.withLock { Self.counts[mode, default: 0] += 1 }
        let data: Data
        var status = 200
        if url.pathExtension == "png" {
            if mode == "failure" { status = 503; data = Data() }
            else if mode == "absent" { status = 404; data = Data() }
            else if mode == "zero" { data = Data() }
            else if mode == "corrupt" { data = Data("invalid PNG".utf8) }
            else { data = Self.tile(rain: mode == "rain" || mode == "us-rain" || mode == "older-rain" || mode == "shared") }
        } else if url.path.hasSuffix("/radar/coverage") {
            if mode == "older-silent" { status = 503; data = Data() }
            else { data = Self.olderCoverage }
        } else {
            let now = Int(Date().timeIntervalSince1970) / 300 * 300
            let frame = """
            {"processed_time":\(now),"tile_id":"unused","source":"observation",
             "values":{"tile_id":"fixture","encoding":"rvp6-u8"}}
            """
            let network = mode.hasPrefix("us-") ? "us" : mode.hasPrefix("older-") ? "fr" : nil
            let networks = network.map { ",\"networks\":{\"\($0)\":{\"\(now)\":\(frame)}}" } ?? ""
            data = Data("{\"server_time\":\(now),\"frames\":{\"\(now)\":\(frame)}\(networks)}".utf8)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    /// The app's own coverage as a backend without Spain has it: the ground is France's.
    private static let olderCoverage: Data = {
        let url = Bundle.main.url(forResource: "radar-coverage", withExtension: "json")!
        var document = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var domains = document["domains"] as! [String: [String: Any]]
        let spain = domains.removeValue(forKey: "es")!
        for key in ["exclusive", "dwd_hole"] { domains["fr"]![key] = (domains["fr"]![key] as! [Any]) + (spain[key] as! [Any]) }
        document["domains"] = domains
        return try! JSONSerialization.data(withJSONObject: document)
    }()

    private static func tile(rain: Bool) -> Data {
        let values = Data(repeating: rain ? 135 : 0, count: 512 * 512)
        let image = CGImage(width: 512, height: 512, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 512,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: values as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
