import CoreGraphics
import Foundation

/// Checks the clouds map's rules: the kinds' and the heights' colours and
/// legends (core's `lib/cloudMap.ts`), the pictures an answer puts on the
/// map and whom they credit (`caps/CloudsCapability.ts`), where a tile is,
/// the map's name in a link, and a tile's bytes read through the palette a
/// CDN may have stored them in.
@main
struct NativeMapCloudsCheck {
    static func main() throws {
        kinds()
        heights()
        tiles()
        answer()
        links()
        try palette()
        print("NativeMapCloudsCheck: all checks passed")
    }

    /// Red, green, blue and alpha of a pixel of the table the tiles are drawn with.
    static func rgba(_ product: CloudMap.Product, _ byte: Int) -> [Int] {
        let pixel = CloudMap.luts[product]![byte]
        return [Int(pixel & 0xFF), Int(pixel >> 8 & 0xFF), Int(pixel >> 16 & 0xFF), Int(pixel >> 24)]
    }

    // MARK: Kinds of cloud

    static func kinds() {
        typealias T = CloudMap.CloudType
        // The bytes are the API's, each for good.
        precondition(T.veryLow.rawValue == 5 && T.low.rawValue == 6 && T.medium.rawValue == 7 && T.high.rawValue == 8 && T.veryHigh.rawValue == 9)
        precondition(T.thinVeil.rawValue == 10 && T.thickVeil.rawValue == 12 && T.veilOverCloud.rawValue == 13 && T.fractional.rawValue == 14)
        precondition(T.dustInCloud.rawValue == 15 && T.dust.rawValue == 16 && T.ashInCloud.rawValue == 17 && T.ash.rawValue == 18)
        // No cloud draws nothing: unclassified, clear ground and sea, snow, sea ice, and a byte that is no class.
        for byte in [0, 1, 2, 3, 4, 19, 100, 255] { precondition(rgba(.type, byte) == [0, 0, 0, 0], "byte \(byte)") }
        // Every class of cloud is opaque and has a colour of its own.
        let clouds = (5 ... 18).map { rgba(.type, $0) }
        precondition(clouds.allSatisfy { $0[3] == 255 } && Set(clouds).count == 14)
        precondition(rgba(.type, 6) == [0xDC, 0xC0, 0x4A, 255] && rgba(.type, 5) == [0xC9, 0xA2, 0x27, 255])
        precondition(rgba(.type, 9) == [0x1F, 0x3A, 0x93, 255] && rgba(.type, 13) == [0xE3, 0x77, 0xC2, 255] && rgba(.type, 18) == [0x4A, 0x4A, 0x4A, 255])
        // The legend, in the order it is drawn, each group in a colour one of its classes has.
        precondition(CloudMap.legend.map(\.key) == ["low", "medium", "high", "very_high", "veil", "veil_over_cloud", "broken", "dust", "ash"])
        let drawn = Set(CloudMap.typeColours.values)
        precondition(CloudMap.legend.allSatisfy { drawn.contains($0.rgb) })
        precondition(CloudMap.typeColours[.low] == CloudMap.legend[0].rgb && CloudMap.typeColours[.meanVeil] == CloudMap.legend[4].rgb)
        precondition(CloudMap.typeColours[.fractional] == CloudMap.legend[6].rgb)
        // A tile: nil with no cloud in it, a picture otherwise.
        precondition(CloudMap.colour(.type, width: 2, height: 2, pixels: [0, 1, 2, 4]) == nil)
        precondition(CloudMap.colour(.type, width: 2, height: 2, pixels: [0, 1, 6, 4])?.width == 2)
        precondition(CloudMap.colour(.type, width: 2, height: 2, pixels: [6]) == nil)
        precondition(CloudMap.Product.allCases.map(\.rawValue) == ["type", "height"])
    }

    // MARK: Heights

    static func heights() {
        precondition(CloudMap.topScale.step == 0.064 && CloudMap.topScale.unit == "km")
        // No top draws nothing; every other byte is a height, opaque down to the lowest.
        precondition(rgba(.height, 0) == [0, 0, 0, 0])
        precondition((1 ... 255).allSatisfy { rgba(.height, $0)[3] == 255 })
        // The echo tops' colours: 8 km is their fifth stop, 16 km and above their last.
        precondition(rgba(.height, 125) == [0x22, 0xA8, 0x84, 255])
        precondition(rgba(.height, 250) == [0xFD, 0xE7, 0x25, 255] && rgba(.height, 255) == [0xFD, 0xE7, 0x25, 255])
        // 64 m: next to the lowest stop, not faded as an echo top is.
        let lowest = rgba(.height, 1)
        precondition(abs(lowest[0] - 0x41) <= 1 && abs(lowest[1] - 0x44) <= 1 && abs(lowest[2] - 0x87) <= 1)
        precondition(ColumnScale.echoTop.colour(0).a == 128, "The echo tops keep their fade")
        // The legend: 0 to 16 km, a tick every 4 km, evenly spaced.
        precondition(CloudMap.topRange.min == 0 && CloudMap.topRange.max == 16)
        let legend = CloudMap.topScale.legend()
        precondition(legend.ticks.map(\.value) == [0, 4, 8, 12, 16] && legend.ticks.map(\.at) == [0, 0.25, 0.5, 0.75, 1])
        precondition(legend.colours.allSatisfy { $0.colour.a == 255 })
        precondition(CloudMap.colour(.height, width: 1, height: 2, pixels: [0, 0]) == nil)
        precondition(CloudMap.colour(.height, width: 1, height: 2, pixels: [0, 40])?.height == 2)
    }

    // MARK: Tiles

    static func tiles() {
        // TMS rows, on the asset host's `meteoradar`.
        precondition(CloudMap.tilePath("b", z: 5, x: 16, y: 10) == "meteoradar/b/5/16/21.png")
        precondition(CloudMap.tilePath("b", z: 3, x: 4, y: 2) == "meteoradar/b/3/4/5.png")
        precondition(CloudMap.minZoom == 3 && CloudMap.maxZoom == 5 && CloudMap.opacity == 0.8 && CloudMap.refresh == 120)
    }

    // MARK: The API's answer

    static func picture(_ id: String, values: String? = nil, tiles: String = "") -> String {
        let value = values.map { #","values":{"tile_id":"\#($0)","encoding":"x"}"# } ?? ""
        return #"{"processed_time":9,"upstream_time":8,"tile_id":"\#(id)","source":"observation","dbz":null\#(value)\#(tiles)}"#
    }

    static func answer() {
        // Europe at zoom 3: columns 3 and 4, TMS rows 4 to 6; of the six, the two southernmost are missing.
        let europe = #","tiles":{"3":{"x":3,"y":4,"w":2,"h":3,"bits":"PA=="}}"#
        let json = #"""
        {"frames":[
          {"domain":"eu","upstream_time":100,"source":"a","credit":"Tops of Europe",
           "top":\#(picture("eu-top", values: "eu-top-values", tiles: europe)),"cover":\#(picture("eu-cover")),
           "kind":{"upstream_time":90,"source":"b","credit":"Kinds of Europe","type":\#(picture("eu-type", tiles: europe)),"phase":\#(picture("eu-phase"))}},
          {"domain":"us","upstream_time":200,"source":"c","credit":"Tops of America",
           "top":\#(picture("us-top")),"cover":\#(picture("us-cover")),"kind":null}
        ]}
        """#
        let cover = CloudMap.Cover.decode(Data(json.utf8))!
        precondition(cover.frames.map(\.domain) == ["eu", "us"])
        // By height: every area's tops, the value tiles' id where there is one, each with its own credit.
        let heights = CloudMap.pictures(.height, cover)
        precondition(heights.map(\.tilesId) == ["eu-top-values", "us-top"])
        precondition(heights.map(\.credit) == ["Tops of Europe", "Tops of America"] && heights.map(\.seen) == [100, 200])
        precondition(CloudMap.key(.height, heights) == "height:eu-top-values,us-top" && CloudMap.newest(heights) == 200)
        // By kind: an area without one draws nothing, and the kind's own credit and time are the ones used.
        let kinds = CloudMap.pictures(.type, cover)
        precondition(kinds.map(\.tilesId) == ["eu-type"] && kinds.map(\.credit) == ["Kinds of Europe"] && CloudMap.newest(kinds) == 90)
        precondition(CloudMap.key(.type, kinds) == "type:eu-type" && CloudMap.key(.type, kinds) != CloudMap.key(.height, kinds))
        // Nothing drawn: no pictures, no time.
        precondition(CloudMap.key(.type, []) == "type:" && CloudMap.newest([]) == nil)
        // The index: a tile the picture lacks is not asked for (XYZ rows here).
        let index = kinds[0].index
        precondition(index.has(z: 3, x: 3, y: 1) && index.has(z: 3, x: 4, y: 2) && !index.has(z: 3, x: 3, y: 3) && !index.has(z: 3, x: 2, y: 2))
        precondition(index.has(z: 4, x: 0, y: 0), "A zoom the index says nothing about is asked for")
        // Where it lies: from 3/8 of the way across, between 1/8 and 4/8 down.
        precondition(kinds[0].bounds == CGRect(x: 0.375, y: 0.125, width: 0.25, height: 0.375))
        precondition(heights[1].bounds == nil)
        // Credits: the pictures in view, each once; one that may be anywhere counts.
        let overEurope = CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.1), overAmerica = CGRect(x: 0.1, y: 0.3, width: 0.1, height: 0.1)
        precondition(CloudMap.credits(heights, in: overEurope) == ["Tops of Europe", "Tops of America"])
        precondition(CloudMap.credits(heights, in: overAmerica) == ["Tops of America"])
        precondition(CloudMap.credits(kinds, in: overAmerica) == [] && CloudMap.credits(kinds, in: nil) == ["Kinds of Europe"])
        precondition(CloudMap.credits(kinds + kinds, in: overEurope) == ["Kinds of Europe"])
        // Not an answer.
        precondition(CloudMap.Cover.decode(Data(#"{"detail":"Not Found"}"#.utf8)) == nil && CloudMap.Cover.decode(Data()) == nil)
        precondition(CloudMap.Cover.decode(Data(#"{"frames":[]}"#.utf8))?.frames.isEmpty == true)
    }

    // MARK: Links

    static func links() {
        // The map is named in a link as core names it; a link says nothing of the colouring, which starts at the kinds.
        precondition(CloudMap.layer == "clouds")
        let search = "?layer=clouds&latLonZ=48.14000,11.58000,5.00&from=20261222T1400Z&to=20261222T1700Z"
        let parameters = NativeMapLink.parameters(search)
        precondition(parameters["layer"] == CloudMap.layer)
        let link = NativeMapLink(search: search)!
        precondition(link.latitude == 48.14 && link.longitude == 11.58 && link.zoom == 5 && link.window != nil)
        precondition(link.search == "?latLonZ=48.14000,11.58000,5.00&from=20261222T1400Z&to=20261222T1700Z")
        precondition(CloudMap.Product.allCases.first == .type)
    }

    // MARK: A CDN's palette

    static func palette() throws {
        // One tile of kinds as rendered, a byte a pixel, and as a CDN stored it: sixteen
        // colours in a palette whose order is not the values', four bits a pixel.
        let original = try Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/clouds/original-type.png"))
        let polished = try Data(contentsOf: URL(fileURLWithPath: "tests/fixtures/clouds/polished-type.png"))
        precondition(original[25] == 0 && original[24] == 8, "Greyscale, eight bits")
        precondition(polished[25] == 3 && polished[24] == 4, "A palette, four bits")
        let plte = polished.range(of: Data("PLTE".utf8))!.upperBound
        precondition(polished[plte + 3] == 12, "Index 1 is not class 1")
        guard let grey = GreyPNG.decode(original), let indexed = GreyPNG.decode(polished) else { fatalError("Both must decode") }
        precondition(grey.width == 512 && grey.height == 512 && indexed.width == 512 && indexed.height == 512)
        precondition(indexed.pixels == grey.pixels, "Read through the palette, the classes are the rendered ones")
        precondition(Set(grey.pixels) == [0, 1, 5, 6, 7, 8, 10, 11, 12])
        // And so drawn the same.
        let a = CloudMap.colour(.type, width: 512, height: 512, pixels: grey.pixels)
        let b = CloudMap.colour(.type, width: 512, height: 512, pixels: indexed.pixels)
        precondition(a != nil && a?.dataProvider?.data as Data? == b?.dataProvider?.data as Data?)
        // A small one made here: indices 0 to 3 for the classes 9, 0, 6 and 14.
        let made = png(palette: [9, 0, 6, 14], indices: [1, 0, 2, 3, 3, 1])
        precondition(GreyPNG.decode(made)?.pixels == [0, 9, 6, 14, 14, 0])
    }

    /// A 3 by 2 palette PNG, two bits a pixel.
    private static func png(palette: [UInt8], indices: [Int]) -> Data {
        let depth = 2, width = 3, height = 2, rowBytes = (width * depth + 7) / 8
        var raw = [UInt8](repeating: 0, count: (rowBytes + 1) * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                raw[y * (rowBytes + 1) + 1 + x * depth / 8] |= UInt8(indices[y * width + x] << (8 - depth - x * depth % 8))
            }
        }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let n = body.count
            return [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + Array(type.utf8) + body + [0, 0, 0, 0]
        }
        let compressed = try! (Data(raw) as NSData).compressed(using: .zlib) as Data
        var png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        png += chunk("IHDR", [0, 0, 0, UInt8(width), 0, 0, 0, UInt8(height), UInt8(depth), 3, 0, 0, 0])
        png += chunk("PLTE", palette.flatMap { [$0, $0, $0] })
        png += chunk("IDAT", [0x78, 0x9C] + compressed + [0, 0, 0, 0])
        png += chunk("IEND", [])
        return Data(png)
    }
}
