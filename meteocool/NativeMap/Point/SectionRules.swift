//
//  SectionRules.swift
//  meteocool
//
//  A vertical cross-section of reflectivity along a line the reader drew
//  (core's `lib/section.ts`): its wire format, the query, which moments
//  and windows have one, and the picture and axes the panel draws.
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
    /// How long a handle must rest before the section is asked for again (`SETTLE_MS`).
    static let settleSeconds = 0.15
    /// How far east of a placed first end the warming line reaches, km (`WARM_KM`).
    static let warmKm = 1.5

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

    /// The moment a timeline step asks the section for (`momentFor`): the
    /// step itself, or for a forecast step the newest observation, since a
    /// section is of what the radars saw. Nil without a step.
    static func moment(shown: Int?, newest: Int?) -> (at: Date, observed: Bool)? {
        guard let shown, shown > 0 else { return nil }
        let forecast = (newest ?? 0) > 0 && shown > newest!
        return (Date(timeIntervalSince1970: TimeInterval(forecast ? newest! : shown)), !forecast)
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

    /// How old the newest and oldest sweeps are against the section's
    /// moment, in whole minutes; nil without sweeps (`sweepAges`).
    static func sweepAges(_ header: SectionHeader) -> (newest: Int, oldest: Int)? {
        guard let scanned = header.scannedAt.flatMap(parse), let oldest = header.oldestScanAt.flatMap(parse),
              let at = parse(header.at) else { return nil }
        func minutes(_ date: Date) -> Int { max(0, Int((at.timeIntervalSince(date) / 60).rounded())) }
        return (minutes(scanned), minutes(oldest))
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
