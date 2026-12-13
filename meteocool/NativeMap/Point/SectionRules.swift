//
//  SectionRules.swift
//  meteocool
//
//  A vertical cross-section of reflectivity along a line the reader drew
//  (core's `lib/section.ts`): its wire format, the query, how long its
//  line gets, which steps and windows have one, and the picture and axes the
//  panel draws.
//
//  No app dependencies: scripts/check.sh compiles it with
//  tests/NativeMapSectionCheck.swift (core's `section.test.ts`).
//

import Foundation

/// What the header says of a section (`SectionHeader`).
struct SectionHeader: Decodable, Equatable, Sendable {
    /// The line's ends, `[lon, lat]`.
    let from: [Double]
    let to: [Double]
    /// The moment it is of, ISO.
    let at: String
    let lengthM: Double
    /// Columns along the line, and levels up.
    let n: Int
    let nz: Int
    /// A column's length along the line, and a level's height, in metres.
    let stepM: [Double]
    let dbzFloor: Double
    let dbzScale: Double
    /// The radars that reached the line, by node code.
    let sites: [String]
    /// Mean confidence over the whole section, 0 to 1.
    let coverage: Double
    let scannedAt: String?
    let oldestScanAt: String?

    enum CodingKeys: String, CodingKey {
        case from, to, at, n, nz, sites, coverage
        case lengthM = "length_m", stepM = "step_m", dbzFloor = "dbz_floor", dbzScale = "dbz_scale"
        case scannedAt = "scanned_at", oldestScanAt = "oldest_scan_at"
    }

    /// The section's ceiling in kilometres: its levels times a level's height.
    var ceilingKm: Double { Double(nz) * (stepM.count > 1 ? stepM[1] : 250) / 1000 }
}

/// One section: its header and `nz × n` cells, two bytes each (reflectivity,
/// confidence), levels outermost from the ground up.
struct CrossSection: Equatable, Sendable {
    let header: SectionHeader
    let cells: [UInt8]
}

enum SectionRules {
    /// How far back the backend keeps the radars' own sweeps a section is
    /// sampled from: a day (`SECTION_PAST_S`). An older step has none, and
    /// the backend says so with a 410.
    static let pastSeconds = 24 * 60 * 60
    /// The answer for a moment whose sweeps are no longer kept.
    static let gone = 410
    /// The answers that say "not just now" (`BUSY`).
    static let busy: Set<Int> = [429, 502, 503, 504]
    /// How long a handle must rest before the section is asked for again (`SETTLE_MS`).
    static let settleSeconds = 0.15
    /// How long an end must rest before its place is looked up (`NAME_REST_MS`).
    static let nameSeconds = 0.3
    /// How far east of a placed first end the warming line reaches, km (`WARM_KM`).
    static let warmKm = 1.5
    /// The longest and the shortest line a section is drawn along, in metres
    /// (`SECTION_MAX_M`, `SECTION_MIN_M`).
    static let maxM = 400_000.0
    static let minM = 1_000.0
    /// How far short of the longest line the app stops (`SLACK_M`): more than
    /// rounding the ends to five decimals and `distanceM` are out by together.
    private static let slackM = 100.0

    enum DecodeError: Error, Equatable {
        case notASection
        case unknownVersion(UInt32)
        case wrongLength(Int, wanted: Int)
    }

    /// "MCXS", little-endian.
    private static let magic: UInt32 = 0x5358_434D

    /// Unpacks one object, already gunzipped by URLSession (`decodeSection`).
    static func decode(_ data: Data) throws -> CrossSection {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { throw DecodeError.notASection }
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        guard u32(0) == magic else { throw DecodeError.notASection }
        let version = u32(4)
        guard version == 1 else { throw DecodeError.unknownVersion(version) }
        let headerLength = Int(u32(8))
        guard bytes.count >= 12 + headerLength,
              let header = try? JSONDecoder().decode(SectionHeader.self, from: Data(bytes[12 ..< 12 + headerLength])) else {
            throw DecodeError.notASection
        }
        let cells = Array(bytes[(12 + headerLength)...])
        let wanted = header.n * header.nz * 2
        guard cells.count == wanted else { throw DecodeError.wrongLength(cells.count, wanted: wanted) }
        return CrossSection(header: header, cells: cells)
    }

    /// The query `/sections` takes for a line at a moment (`sectionQuery`):
    /// `from`, `to` as `lon,lat` to five places, `at` as ISO with milliseconds.
    static func query(from: (lon: Double, lat: Double), to: (lon: Double, lat: Double), at: Date) -> [(String, String)] {
        func point(_ p: (lon: Double, lat: Double)) -> String { String(format: "%.5f,%.5f", p.lon, p.lat) }
        return [("from", point(from)), ("to", point(to)), ("at", iso(at))]
    }

    /// `at` as JavaScript's `toISOString` writes it.
    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// Metres along the ground between two points, on WGS84 (Lambert's
    /// formula, `distanceM`): within some metres over a section's lengths.
    static func distanceM(_ a: (lon: Double, lat: Double), _ b: (lon: Double, lat: Double)) -> Double {
        let flattening = 1 / 298.257223563
        func reduced(_ lat: Double) -> Double { atan((1 - flattening) * tan(lat * .pi / 180)) }
        func squared(_ x: Double) -> Double { x * x }
        let beta1 = reduced(a.lat), beta2 = reduced(b.lat)
        let half = squared(sin((beta2 - beta1) / 2)) + cos(beta1) * cos(beta2) * squared(sin((b.lon - a.lon) * .pi / 360))
        let angle = 2 * asin(min(1, half.squareRoot()))
        guard angle > 0 else { return 0 }
        let mean = (beta1 + beta2) / 2, apart = (beta2 - beta1) / 2
        let x = (angle - sin(angle)) * squared(sin(mean) * cos(apart) / cos(angle / 2))
        let y = (angle + sin(angle)) * squared(cos(mean) * sin(apart) / sin(angle / 2))
        return equatorM * (angle - flattening / 2 * (x + y))
    }

    private static let equatorM = 6_378_137.0

    /// Whether a line from `from` may end at `to`: no longer than a section goes (`withinReach`).
    static func withinReach(from: (lon: Double, lat: Double), to: (lon: Double, lat: Double)) -> Bool {
        distanceM(from, to) <= maxM - slackM
    }

    /// Whether a section can be drawn along the line at all: neither too long nor too short (`sectionFits`).
    static func fits(from: (lon: Double, lat: Double), to: (lon: Double, lat: Double)) -> Bool {
        withinReach(from: from, to: to) && distanceM(from, to) >= minM
    }

    /// A latitude's height on the Mercator map, in radians, and back.
    private static func mercator(_ lat: Double) -> Double { log(tan(.pi / 4 + lat * .pi / 360)) }
    private static func latitude(_ y: Double) -> Double { (2 * atan(exp(y)) - .pi / 2) * 180 / .pi }

    /// The furthest a line from `from` gets towards `to` (`reachTowards`):
    /// `to` itself within reach, else the point on the straight line the map
    /// draws between them where the longest section ends.
    static func reachTowards(from: (lon: Double, lat: Double), to: (lon: Double, lat: Double)) -> (lon: Double, lat: Double) {
        if withinReach(from: from, to: to) { return to }
        let y0 = mercator(from.lat), y1 = mercator(to.lat)
        func along(_ t: Double) -> (lon: Double, lat: Double) {
            (from.lon + (to.lon - from.lon) * t, latitude(y0 + (y1 - y0) * t))
        }
        var inside = 0.0, outside = 1.0
        for _ in 0 ..< 32 {
            let middle = (inside + outside) / 2
            if withinReach(from: from, to: along(middle)) { inside = middle } else { outside = middle }
        }
        return along(inside)
    }

    /// The ring a line from `from` can end within, closed (`reachRing`).
    static func reachRing(_ from: (lon: Double, lat: Double), points: Int = 96) -> [(lon: Double, lat: Double)] {
        let y0 = mercator(from.lat)
        // Well past the limit on the map, whose scale grows with the latitude.
        let far = 2 * maxM / equatorM / cos(from.lat * .pi / 180)
        return (0 ... points).map { i in
            let bearing = 2 * .pi * Double(i % points) / Double(points)
            return reachTowards(from: from, to: (from.lon + far * sin(bearing) * 180 / .pi, latitude(y0 + far * cos(bearing))))
        }
    }

    /// Whether the radars' sweeps for `at` are still kept, `now` being now (`sectionKept`).
    static func kept(_ at: Date, now: Date) -> Bool {
        at.timeIntervalSince1970 >= now.timeIntervalSince1970 - Double(pastSeconds)
    }

    /// Whether a cross-section can be drawn in this window at all
    /// (`windowHasSections`): always live (`end` nil), and in a past window
    /// only while its last step is within the day the sweeps are kept.
    static func windowHasSections(end: Int?, now: Date) -> Bool {
        guard let end else { return true }
        return Double(end) >= now.timeIntervalSince1970 - Double(pastSeconds)
    }

    /// How far back the panel's own player goes live, in seconds: as far as the map's (`REEL_SPAN_S`).
    static let reelSeconds = 2 * 60 * 60
    /// The grid the steps are on.
    static let stepSeconds = 300

    /// The steps the panel's player has, unix seconds, oldest first
    /// (`sectionSteps`): live, the two hours up to the newest observation,
    /// and in a past window its own steps, as far as their sweeps are kept.
    /// Never a forecast step: a section is of what the radars saw.
    static func steps(window: (start: Int, end: Int)?, newest: Int?, now: Date) -> [Int] {
        guard let span = window ?? newest.flatMap({ $0 > 0 ? (start: $0 - reelSeconds, end: $0) : nil }) else { return [] }
        return stride(from: span.start, through: span.end, by: stepSeconds)
            .filter { kept(Date(timeIntervalSince1970: TimeInterval($0)), now: now) }
    }

    /// The step a new line's section opens at (`openingStep`): the map's, or
    /// the nearest there is. Nil without steps.
    static func openingStep(_ steps: [Int], shown: Int?) -> Int? {
        guard let shown, shown > 0 else { return steps.last }
        return steps.last { $0 <= shown } ?? steps.first
    }

    /// The distance axis' labels: every tick but those under A's or B's own,
    /// the last with the unit, where the axis is read off.
    static func axisLabels(_ ticks: [(km: Int, at: Double)]) -> [(text: String, at: Double)] {
        let labelled = ticks.filter { $0.at > 0.06 && $0.at < 0.9 }
        return labelled.enumerated().map { ($1.km.description + ($0 == labelled.count - 1 ? " km" : ""), $1.at) }
    }

    /// The ink the unseen cells are hatched in: light on a dark panel, dark on a light one.
    enum Ink { case light, dark }

    /// A palette as core's `rvp6Table` builds it, straight RGBA packed
    /// `0xRRGGBBAA` by the section's own byte: 0 and everything below
    /// `leftPad` clear, everything past the table's end its last colour.
    static func table(rgba: [UInt32], leftPad: Int) -> [UInt32] {
        (0 ..< 256).map { value in
            value == 0 || value < leftPad || rgba.isEmpty ? 0 : rgba[min(value - leftPad, rgba.count - 1)]
        }
    }

    /// The section as straight RGBA bytes, one pixel per cell, `n` wide and
    /// `nz` tall with the top level in the first row (`paintSection`).
    /// Reflectivity through the map's palette, its alpha multiplied by the
    /// confidence; a cell no beam reached hatched, every third along a
    /// diagonal, so the unseen air never reads as clear sky.
    static func paint(_ section: CrossSection, table: [UInt32], ink: Ink) -> [UInt8] {
        let n = section.header.n, nz = section.header.nz
        var pixels = [UInt8](repeating: 0, count: n * nz * 4)
        let hatch: [UInt8] = ink == .light ? [255, 255, 255, 64] : [0, 0, 0, 48]
        for level in 0 ..< nz {
            let row = nz - 1 - level
            for column in 0 ..< n {
                let cell = (level * n + column) * 2
                let out = (row * n + column) * 4
                let confidence = section.cells[cell + 1]
                if confidence == 0 {
                    if (row + column) % 3 == 0 {
                        for i in 0 ..< 4 { pixels[out + i] = hatch[i] }
                    }
                    continue
                }
                let colour = Int(section.cells[cell]) < table.count ? table[Int(section.cells[cell])] : (table.last ?? 0)
                pixels[out] = UInt8(colour >> 24 & 0xFF)
                pixels[out + 1] = UInt8(colour >> 16 & 0xFF)
                pixels[out + 2] = UInt8(colour >> 8 & 0xFF)
                pixels[out + 3] = UInt8((Double(colour & 0xFF) * Double(confidence) / 255).rounded())
            }
        }
        return pixels
    }

    /// Where round kilometres fall along an axis `lengthM` long, 0 at its
    /// start and 1 at its end (`axisTicks`).
    static func axisTicks(lengthM: Double, everyKm: Int) -> [(km: Int, at: Double)] {
        guard lengthM > 0, everyKm > 0 else { return [] }
        var ticks: [(km: Int, at: Double)] = []
        var km = 0
        while Double(km) * 1000 <= lengthM {
            ticks.append((km, Double(km) * 1000 / lengthM))
            km += everyKm
        }
        return ticks
    }

    /// A tick spacing that gives a few labels: 10, 20, 50 or 100 km (`tickSpacingKm`).
    static func tickSpacingKm(lengthM: Double) -> Int {
        let km = lengthM / 1000
        if km <= 60 { return 10 }
        if km <= 150 { return 20 }
        if km <= 350 { return 50 }
        return 100
    }

    /// The distance along the line in whole kilometres (`lengthKm`).
    static func lengthKm(_ header: SectionHeader) -> Int { Int((header.lengthM / 1000).rounded()) }

    /// One end of the line in the panel: "Kassel (A)", or the letter alone
    /// where no place is known (core's `endLabel`).
    static func endLabel(_ name: String?, _ letter: String) -> String {
        name.map { "\($0) (\(letter))" } ?? letter
    }

    /// When the newest of its scans was made, unix seconds; nil without any.
    static func latestScan(_ header: SectionHeader) -> Int? {
        header.scannedAt.flatMap(parse).map { Int($0.timeIntervalSince1970) }
    }

    /// An ISO time with or without fractions.
    static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// The point `km` east of `point`, for the warming request (`warm`).
    static func eastOf(_ point: (lon: Double, lat: Double), km: Double) -> (lon: Double, lat: Double) {
        (point.lon + km / (111.32 * cos(point.lat * .pi / 180)), point.lat)
    }
}
