//
//  CloudsMap.swift
//  meteocool
//
//  core's clouds map (`caps/CloudsCapability.ts`, `layers/clouds.ts`): what a
//  satellite saw of the clouds, coloured by their kind or by how high their
//  tops are, for every area there is a picture of; and its legends in the
//  bar where the radar's tray is (`BottomToolbar.svelte`).
//

import MapKit
import SwiftUI
import UIKit

/// One picture's value tiles in colour: 512 px grey PNGs on the asset host,
/// TMS rows, zooms 3–5 and drawn larger past 5.
final class CloudTileOverlay: MKTileOverlay, @unchecked Sendable {
    private let base: URL
    private let picture: CloudMap.Picture
    private let product: CloudMap.Product

    init(base: URL, picture: CloudMap.Picture, product: CloudMap.Product) {
        self.base = base
        self.picture = picture
        self.product = product
        super.init(urlTemplate: nil)
        tileSize = CGSize(width: 512, height: 512)
        minimumZ = CloudMap.minZoom
        maximumZ = CloudMap.maxZoom
        canReplaceMapContent = false
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        // A tile the picture does not have is not asked for.
        guard picture.index.has(z: path.z, x: path.x, y: path.y) else { return result(Self.empty, nil) }
        let url = base.appendingPathComponent(CloudMap.tilePath(picture.tilesId, z: path.z, x: path.x, y: path.y))
        let product = self.product
        URLSession.meteocool.dataTask(with: url) { data, response, _ in
            // The bytes are values: read through a palette where the CDN
            // has stored them in one (`GreyPNG`).
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data, let grey = GreyPNG.decode(data),
                  let image = CloudMap.colour(product, width: grey.width, height: grey.height, pixels: grey.pixels) else {
                // No cloud in it, or not there: nothing to draw.
                return result(Self.empty, nil)
            }
            result(UIImage(cgImage: image).pngData(), nil)
        }.resume()
    }

    /// A clear tile, for one with no cloud in it.
    private static let empty: Data? = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.pngData()
}

@MainActor
final class CloudsMap: NativeMapFeature {
    private weak var map: NativeMapContext?
    /// The pictures drawn, one an area, and what tells them apart from the
    /// next answer's.
    private var overlays: [CloudTileOverlay] = []
    private var pictures: [CloudMap.Picture] = []
    private var drawn = ""
    private var added = false
    /// Numbers each request, so an answer for a step or a picture left
    /// behind is dropped.
    private var asked = 0
    private var askedAt: Date?
    private var settle: Timer?
    private var picks: Any?

    func attach(to map: NativeMapContext) {
        self.map = map
        picks = map.model.$cloudProduct.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.added else { return }
            self.load()
        }
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        guard let overlay = overlay as? CloudTileOverlay, overlays.contains(where: { $0 === overlay }) else { return nil }
        let renderer = MKTileOverlayRenderer(tileOverlay: overlay)
        renderer.alpha = CloudMap.opacity
        return renderer
    }

    func capabilityDidChange(_ capability: NativeMapModel.Capability) {
        let wanted = capability == .clouds
        guard wanted != added else { return }
        added = wanted
        if wanted { load() } else {
            settle?.invalidate()
            asked += 1
            draw("", [])
        }
    }

    func wake() { if added { load() } }

    /// The newest picture, every other minute while the map is live.
    func tick() {
        guard added, map?.model.window == nil else { return }
        if let askedAt, Date().timeIntervalSince(askedAt) < CloudMap.refresh - 1 { return }
        load()
    }

    func windowDidChange(_ window: RadarWindow?) {
        // The other time's clouds are not this one's.
        asked += 1
        draw("", [])
    }

    /// A step of a past window, once it rests.
    func stepDidChange(_ step: RadarStep) {
        guard added, map?.model.window != nil else { return }
        settle?.invalidate()
        settle = Timer.scheduledTimer(withTimeInterval: CloudMap.settle, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.added, self.map?.model.window != nil else { return }
                self.load()
            }
        }
    }

    func regionDidChange() { if added { credit() } }

    /// `GET /v3/radar/cloudcover`; in a past window, as seen at its step.
    private func load() {
        guard let map else { return }
        asked += 1
        askedAt = Date()
        let mine = asked
        let at = map.windowStep
        let product = map.model.cloudProduct
        map.fetch(map.endpoints.cloudCover(at: at)) { [weak self] data, status in
            guard let self, mine == self.asked, self.added else { return }
            guard let data, let cover = CloudMap.Cover.decode(data) else {
                // None seen near a past step: the map shows none, not the
                // last step's. Live, what is drawn stays until the next ask.
                if at != nil, status == 404 { self.draw("", []) }
                return
            }
            let pictures = CloudMap.pictures(product, cover)
            let key = CloudMap.key(product, pictures)
            if key != self.drawn { self.draw(key, pictures, product) }
            if at == nil, let newest = CloudMap.newest(pictures) {
                self.map?.model.lastUpdated = Date(timeIntervalSince1970: TimeInterval(newest))
            }
        }
    }

    /// Puts an answer's pictures on the map in place of the ones on it.
    private func draw(_ key: String, _ pictures: [CloudMap.Picture], _ product: CloudMap.Product = .type) {
        guard let map else { return }
        let old = overlays
        overlays = pictures.map { CloudTileOverlay(base: map.endpoints.tiles, picture: $0, product: product) }
        self.pictures = pictures
        drawn = key
        // Under the labels, over the base map.
        for overlay in overlays { map.mapView.addOverlay(overlay, level: .aboveRoads) }
        map.mapView.removeOverlays(old)
        credit()
    }

    /// Whom the pictures in view are from.
    private func credit() {
        guard let map else { return }
        let world = MKMapRect.world, view = map.mapView.visibleMapRect
        let visible = CGRect(x: view.minX / world.width, y: view.minY / world.height,
                             width: view.width / world.width, height: view.height / world.height)
        let credits = CloudMap.credits(pictures, in: visible)
        if credits != map.model.cloudCredits { map.model.cloudCredits = credits }
    }
}

// MARK: - The bar

/// The clouds map's bar: what the clouds are coloured by, that picture's
/// legend, and how old it is.
struct CloudsTray: View {
    @ObservedObject var model: NativeMapModel
    let theme: ChromeTheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Picker(CoreStrings.t("chrome.clouds.pick"), selection: $model.cloudProduct) {
                    ForEach(CloudMap.Product.allCases, id: \.self) { product in
                        Text(CoreStrings.t("chrome.clouds.\(product.rawValue)")).tag(product)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityIdentifier("nativeMap.clouds.pick")
                Spacer(minLength: 0)
                LastUpdatedLabel(date: model.lastUpdated, theme: theme)
            }
            switch model.cloudProduct {
            case .type: CloudTypeLegend(theme: theme, wide: sizeClass == .regular)
            case .height:
                ColumnLegend(scale: CloudMap.topScale, theme: theme,
                             label: CoreStrings.t("chrome.scales.cloud_top", ["min": ColumnLegend.format(CloudMap.topRange.min),
                                                                               "max": ColumnLegend.format(CloudMap.topRange.max)]))
                    // The unit hangs past the strip's end.
                    .padding(.trailing, 14)
            }
        }
    }
}

/// The kinds' legend: a strip of the groups' colours, each over its name,
/// where there is room for nine names side by side; three columns of them,
/// each beside its colour, where there is not.
struct CloudTypeLegend: View {
    let theme: ChromeTheme
    let wide: Bool

    private func colour(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    var body: some View {
        Group {
            if wide { strip } else { grid }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("nativeMap.clouds.typeLegend")
    }

    private var strip: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(CloudMap.legend, id: \.key) { entry in
                VStack(spacing: 3) {
                    Rectangle().fill(colour(entry.rgb)).frame(height: 8)
                    Text(CoreStrings.t("chrome.scales.cloud_type.\(entry.key)"))
                        .scaledFont(10, weight: .semibold, relativeTo: .caption2)
                        .foregroundStyle(theme.text)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 1)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: 3), alignment: .leading, spacing: 5) {
            ForEach(CloudMap.legend, id: \.key) { entry in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(colour(entry.rgb))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(theme.edge, lineWidth: 1))
                        .frame(width: 12, height: 12)
                    Text(CoreStrings.t("chrome.scales.cloud_type.\(entry.key)"))
                        .scaledFont(11, weight: .medium, relativeTo: .caption2)
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
    }
}
