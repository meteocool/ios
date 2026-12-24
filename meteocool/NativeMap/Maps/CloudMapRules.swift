//
//  CloudMapRules.swift
//  meteocool
//
//  The clouds map's rules: what a satellite saw of the clouds, drawn as one
//  of two pictures, the kind of cloud each place has or how high its top is
//  (core's `lib/cloudMap.ts`, `lib/cloudTypes.ts`, `layers/clouds.ts` and
//  what `caps/CloudsCapability.ts` draws of an answer).
//
//  No app dependencies here: `scripts/check.sh` compiles this file with
//  ColumnValues.swift and RadarFrames.swift alone.
//

import CoreGraphics
import Foundation

enum CloudMap {
    /// The map's name in a link (`layer=clouds`).
    static let layer = "clouds"

    /// Which picture the map draws (`CloudMapProduct`): the kind first.
    enum Product: String, CaseIterable, Sendable {
        case type, height
    }

    /// Under the labels, over the base map; see through to the ground
    /// (`CLOUD_MAP_OPACITY`).
    static let opacity = 0.8
    /// Its tiles' zooms; drawn larger past the last, about 2 km a pixel in
    /// Europe, as fine as the satellite sees.
    static let minZoom = 3
    static let maxZoom = 5
    /// How often the newest picture is asked for while the map is on screen
    /// (`REFRESH_MS`): a satellite's comes every five or ten minutes.
    static let refresh: TimeInterval = 120
    /// How long a past window's step rests before its clouds are asked for.
    static let settle: TimeInterval = 0.3

    // MARK: Kinds of cloud

    /// The classes' bytes (`CLOUD_TYPE`, `values.encoding` `cloud-type-u8`).
    /// A byte keeps its class for good; one not listed is not classified.
    enum CloudType: Int, CaseIterable, Sendable {
        case none = 0, clearLand, clearSea, snowyLand, icySea
        case veryLow, low, medium, high, veryHigh
        case thinVeil, meanVeil, thickVeil
        /// A veil with low or medium cloud under it.
        case veilOverCloud
        /// Broken cloud smaller than the satellite's cell.
        case fractional
        case dustInCloud, dust, ashInCloud, ash
    }

    /// The legend's groups, in the order they are drawn (`CLOUD_TYPE_LEGEND`):
    /// low cloud in ochre, through green and blue as the top gets higher, the
    /// veils in violet, and what is no cloud of water or ice in brown and
    /// grey. The key is also its label's (`chrome.scales.cloud_type.<key>`).
    static let legend: [(key: String, rgb: UInt32)] = [
        ("low", 0xDCC04A), ("medium", 0x7FBF5A), ("high", 0x4A90D9), ("very_high", 0x1F3A93), ("veil", 0xB48AD9),
        ("veil_over_cloud", 0xE377C2), ("broken", 0xA8D8D0), ("dust", 0xD2691E), ("ash", 0x4A4A4A),
    ]

    /// Each class's colour (`CLOUD_TYPE_COLOURS`). Clear ground, snow and sea
    /// ice draw nothing: the map under them says what is there. Two classes
    /// of one group are two shades of its colour, the legend's the one between.
    static let typeColours: [CloudType: UInt32] = [
        .veryLow: 0xC9A227, .low: 0xDCC04A, .medium: 0x7FBF5A, .high: 0x4A90D9, .veryHigh: 0x1F3A93,
        .thinVeil: 0xD9C2F0, .meanVeil: 0xB48AD9, .thickVeil: 0x8A4FC7, .veilOverCloud: 0xE377C2, .fractional: 0xA8D8D0,
        .dustInCloud: 0xC98A5A, .dust: 0xD2691E, .ashInCloud: 0x7A7A7A, .ash: 0x4A4A4A,
    ]

    // MARK: Heights

    /// What one step of a top's byte is, in metres (`DECK_STEP_M`,
    /// `values.encoding` `height-64m-u8`).
    static let topStepM = 64.0

    /// A cloud top, 0 to 16 km above the sea, in the echo tops' colours: one
    /// height is one colour whichever top it is (`CLOUD_TOP_SCALE`). Not
    /// their fade over the lowest 2 km, though: a low top is a sheet of
    /// stratus, as much cloud as any.
    static let topScale = ColumnScale(step: topStepM / 1000, unit: ColumnScale.echoTop.unit,
                                      stops: ColumnScale.echoTop.stops.map { stop in
                                          (stop.value, ValueColour(stop.colour.r, stop.colour.g, stop.colour.b, 255))
                                      },
                                      ticks: ColumnScale.echoTop.ticks)

    /// The ends of the heights' legend, in kilometres (`cloudTopLegend`).
    static var topRange: (min: Double, max: Double) { (topScale.stops[0].value, topScale.stops[topScale.stops.count - 1].value) }

    // MARK: Colouring

    /// Byte to colour for a picture's tiles; a byte that is no cloud is
    /// transparent (`cloudMapTable`).
    static func table(_ product: Product) -> [ValueColour] {
        switch product {
        case .type:
            return (0 ..< 256).map { byte in
                guard let rgb = CloudType(rawValue: byte).flatMap({ typeColours[$0] }) else { return .clear }
                return ValueColour(Int(rgb >> 16 & 0xFF), Int(rgb >> 8 & 0xFF), Int(rgb & 0xFF), 255)
            }
        case .height:
            // 0 is no cloud top; every other byte is a height.
            return (0 ..< 256).map { byte in byte == 0 ? .clear : topScale.colour(Double(byte) * topScale.step) }
        }
    }

    /// A tile's byte to an RGBA pixel (R, G, B, A in memory order); every
    /// colour is opaque or clear, so premultiplied as it stands.
    static let luts: [Product: [UInt32]] = Dictionary(uniqueKeysWithValues: Product.allCases.map { product in
        (product, table(product).map { c in
            c.a == 0 ? 0 : UInt32(c.r) | UInt32(c.g) << 8 | UInt32(c.b) << 16 | 0xFF << 24
        })
    })

    /// A value tile in colour, nil for one with no cloud in it; an exact
    /// step a byte, never blended: a blend of two classes or heights is a
    /// colour neither has.
    static func colour(_ product: Product, width: Int, height: Int, pixels: [UInt8]) -> CGImage? {
        guard let lut = luts[product], width > 0, height > 0, pixels.count == width * height,
              pixels.contains(where: { lut[Int($0)] != 0 }) else { return nil }
        var rgba = [UInt32](repeating: 0, count: pixels.count)
        lut.withUnsafeBufferPointer { table in
            pixels.withUnsafeBufferPointer { src in
                rgba.withUnsafeMutableBufferPointer { dst in
                    for i in 0 ..< src.count { dst[i] = table[Int(src[i])] }
                }
            }
        }
        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: The API's answer

    /// `GET /v3/radar/cloudcover` (404 where there is none): a frame for
    /// every area there is a picture of.
    struct Cover: Decodable, Equatable, Sendable {
        let frames: [Frame]

        static func decode(_ data: Data) -> Cover? {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try? decoder.decode(Cover.self, from: data)
        }
    }

    /// One slot of one satellite over one area: its cloud tops, and what
    /// kind of cloud each place has where another product says so.
    struct Frame: Decodable, Equatable, Sendable {
        /// `eu` (Meteosat) or `us` (GOES).
        let domain: String
        let upstreamTime: Int
        let credit: String
        let top: RadarFrame
        let kind: Kind?

        struct Kind: Decodable, Equatable, Sendable {
            let upstreamTime: Int
            let credit: String
            let type: RadarFrame
        }
    }

    /// One picture on the map: where its tiles are, which of them it has,
    /// whom to credit and when the satellite saw it.
    struct Picture: Equatable, Sendable {
        let tilesId: String
        let index: TileIndex
        let credit: String
        let seen: Int

        init(_ picture: RadarFrame, credit: String, seen: Int) {
            tilesId = picture.values?.tileId ?? picture.tileId
            index = TileIndex(picture.tiles)
            self.credit = credit
            self.seen = seen
        }

        /// The ground its tiles fall on, as fractions of the world's square
        /// from its top left corner; nil without an index, when it may be
        /// anywhere.
        var bounds: CGRect? {
            guard let z = index.levels.keys.min(), let rows = index.levels[z] else { return nil }
            let n = Double(1 << z)
            // TMS rows count from the south.
            return CGRect(x: Double(rows.x) / n, y: (n - Double(rows.y + rows.h)) / n, width: Double(rows.w) / n, height: Double(rows.h) / n)
        }
    }

    /// The pictures an answer puts on the map (`show`): every area's tops,
    /// or every area's kinds. No kind of cloud for an area: nothing is drawn
    /// there, and the heights are a pick away.
    static func pictures(_ product: Product, _ cover: Cover) -> [Picture] {
        cover.frames.compactMap { frame in
            switch product {
            case .height: return Picture(frame.top, credit: frame.credit, seen: frame.upstreamTime)
            case .type: return frame.kind.map { Picture($0.type, credit: $0.credit, seen: $0.upstreamTime) }
            }
        }
    }

    /// What tells the pictures drawn apart from the next answer's.
    static func key(_ product: Product, _ pictures: [Picture]) -> String {
        "\(product.rawValue):" + pictures.map(\.tilesId).joined(separator: ",")
    }

    /// When the newest of the pictures was seen, nil without any.
    static func newest(_ pictures: [Picture]) -> Int? { pictures.map(\.seen).max() }

    /// Whom the pictures in view are from, each once, in the answer's order.
    /// `view` as `Picture.bounds`.
    static func credits(_ pictures: [Picture], in view: CGRect?) -> [String] {
        var credits: [String] = []
        for picture in pictures where !credits.contains(picture.credit) {
            if let view, let bounds = picture.bounds, !bounds.intersects(view) { continue }
            credits.append(picture.credit)
        }
        return credits
    }

    /// `{tiles}/meteoradar/{id}/{z}/{x}/{-y}.png`: TMS rows.
    static func tilePath(_ tilesId: String, z: Int, x: Int, y: Int) -> String {
        "meteoradar/\(tilesId)/\(z)/\(x)/\((1 << z) - 1 - y).png"
    }
}
