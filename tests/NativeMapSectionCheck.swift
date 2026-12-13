import Foundation

/// Core's `section.test.ts`, against SectionRules.swift.
@main
struct NativeMapSectionCheck {
    /// A section object as the server writes it, already unwrapped: magic, version, header, cells.
    static func encode(_ overrides: [String: Any] = [:], _ cells: [UInt8]) -> Data {
        var header: [String: Any] = [
            "from": [11, 48], "to": [12, 48], "at": "2026-11-05T14:35:00+00:00", "length_m": 74_000,
            "n": 2, "nz": 2, "step_m": [250, 250], "dbz_floor": -32, "dbz_scale": 2, "sites": ["deisn"],
            "coverage": 0.5, "scanned_at": "2026-11-05T14:33:00+00:00", "oldest_scan_at": "2026-11-05T14:25:00+00:00",
        ]
        header.merge(overrides) { $1 }
        let json = try! JSONSerialization.data(withJSONObject: header.mapValues { $0 is NSNull ? NSNull() : $0 })
        var out = Data([0x4D, 0x43, 0x58, 0x53])
        func u32(_ value: Int) { out.append(contentsOf: (0 ..< 4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        u32(1)
        u32(json.count)
        out.append(json)
        out.append(contentsOf: cells)
        return out
    }

    // Two columns, two levels: [dbz, confidence] per cell, ground level first.
    static let cells: [UInt8] = [
        144, 255, 0, 0, // ground: 40 dBZ seen; nothing reached
        100, 128, 144, 0, // up: 18 dBZ half seen; a byte left in an unseen cell
    ]

    static func main() {
        // A section unpacks to its header and cells.
        let section = try! SectionRules.decode(encode([:], cells))
        precondition(section.header.n == 2 && section.header.nz == 2 && section.cells == cells)

        // Anything that is not a section is refused.
        precondition((try? SectionRules.decode(Data(count: 4))) == nil)
        do {
            _ = try SectionRules.decode(encode(["n": 3], cells))
            preconditionFailure("a short body is refused")
        } catch SectionRules.DecodeError.wrongLength { } catch { preconditionFailure("\(error)") }
        var wrong = encode([:], cells)
        wrong[0] = 0x58
        precondition((try? SectionRules.decode(wrong)) == nil)

        // The pixels are the palette's colours, faded by confidence, top level first.
        let red = (0 ..< 256).map { UInt32($0) << 24 | 200 }
        let pixels = SectionRules.paint(section, table: red, ink: .dark)
        precondition(Array(pixels[0 ..< 4]) == [100, 0, 0, 100], "\(Array(pixels[0 ..< 4]))")
        precondition(Array(pixels[8 ..< 12]) == [144, 0, 0, 200])

        // A cell no beam reached is hatched, never drawn as what its byte says.
        let grey = [UInt32](repeating: 0x0909_09FF, count: 256)
        let hatched = SectionRules.paint(section, table: grey, ink: .dark)
        precondition(hatched[4] != 9 && hatched[12] != 9)
        let wide = SectionRules.paint(try! SectionRules.decode(encode(["n": 4, "nz": 1], [1, 0, 1, 0, 1, 0, 1, 0])), table: grey, ink: .light)
        let alphas = [wide[3], wide[7], wide[11], wide[15]]
        precondition(alphas.contains { $0 > 0 } && alphas.contains { $0 == 0 })

        // The query names both ends and the moment.
        let query = SectionRules.query(from: (11.5812345, 48.14), to: (11.08, 49.45), at: Date(timeIntervalSince1970: 1_762_353_300))
        precondition(query.map { "\($0.0)=\($0.1)" } == ["from=11.58123,48.14000", "to=11.08000,49.45000", "at=2025-11-05T14:35:00.000Z"],
                     "\(query)")

        // A forecast step asks for the newest observation and says so.
        let observed = SectionRules.moment(shown: 1_762_353_000, newest: 1_762_353_600)!
        precondition(observed.at == Date(timeIntervalSince1970: 1_762_353_000) && observed.observed)
        let forecast = SectionRules.moment(shown: 1_762_354_200, newest: 1_762_353_600)!
        precondition(forecast.at == Date(timeIntervalSince1970: 1_762_353_600) && !forecast.observed)
        precondition(SectionRules.moment(shown: 0, newest: 1) == nil)

        // The axes tick at round kilometres.
        let ticks = SectionRules.axisTicks(lengthM: 30_000, everyKm: 10)
        precondition(ticks.map(\.km) == [0, 10, 20, 30] && ticks.map(\.at) == [0, 1.0 / 3, 2.0 / 3, 1])
        precondition(SectionRules.axisTicks(lengthM: 0, everyKm: 10).isEmpty)
        precondition([40_000, 120_000, 300_000, 400_000].map { SectionRules.tickSpacingKm(lengthM: Double($0)) } == [10, 20, 50, 100])

        // The caption's numbers come off the header.
        precondition(SectionRules.lengthKm(section.header) == 74)
        let ages = SectionRules.sweepAges(section.header)!
        precondition(ages.newest == 2 && ages.oldest == 10)
        let unscanned = try! SectionRules.decode(encode(["scanned_at": NSNull()], cells))
        precondition(SectionRules.sweepAges(unscanned.header) == nil)

        // A past step is asked for while its sweeps are kept, and not after.
        let now = SectionRules.parse("2026-11-19T12:00:00Z")!
        let day = TimeInterval(SectionRules.pastSeconds)
        precondition(SectionRules.kept(now.addingTimeInterval(-20 * 3600), now: now))
        precondition(SectionRules.kept(now.addingTimeInterval(-day), now: now))
        precondition(!SectionRules.kept(now.addingTimeInterval(-day - 300), now: now))

        // A past window is offered a cross-section only if it reaches into the kept day.
        func hours(_ h: Double) -> Int { Int(now.timeIntervalSince1970 - h * 3600) }
        precondition(SectionRules.windowHasSections(end: nil, now: now))
        precondition(SectionRules.windowHasSections(end: hours(3), now: now))
        precondition(SectionRules.windowHasSections(end: hours(23), now: now))
        precondition(!SectionRules.windowHasSections(end: hours(48), now: now))

        // A distance is the ellipsoid's, not the sphere's: against PROJ's geodesic on WGS84.
        typealias Point = (lon: Double, lat: Double)
        let munich: Point = (11.58, 48.14), hamburg: Point = (9.99, 53.55)
        let geodesics: [(Point, Point, Double)] = [
            (munich, (11.08, 49.45), 150_239), (munich, (16.5, 48.14), 366_100), (munich, (11.58, 51.7), 395_970),
            ((25, 69), (33, 67.5), 370_471), ((-80, 26), (-77, 28.5), 406_178),
        ]
        for (a, b, metres) in geodesics {
            precondition(abs(SectionRules.distanceM(a, b) - metres) < 20, "\(a) to \(b): \(SectionRules.distanceM(a, b))")
        }
        precondition(SectionRules.distanceM(munich, munich) == 0)

        // A line ends where it is asked to within reach, and at the limit on the way there past it.
        precondition(SectionRules.reachTowards(from: munich, to: (11.08, 49.45)) == (11.08, 49.45))
        precondition(!SectionRules.withinReach(from: munich, to: hamburg))
        let held = SectionRules.reachTowards(from: munich, to: hamburg)
        func atLimit(_ length: Double) -> Bool { length <= SectionRules.maxM && length > SectionRules.maxM - 200 }
        precondition(atLimit(SectionRules.distanceM(munich, held)))
        func y(_ lat: Double) -> Double { log(tan(.pi / 4 + lat * .pi / 360)) }
        let along = (held.lon - munich.lon) / (hamburg.lon - munich.lon)
        precondition(abs((y(held.lat) - y(munich.lat)) / (y(hamburg.lat) - y(munich.lat)) - along) < 1e-9)

        // The ring is the limit all the way round, and closed.
        for centre in [munich, (25, 69), (-80, 26)] as [Point] {
            let ring = SectionRules.reachRing(centre)
            precondition(ring.first! == ring.last!)
            precondition(ring.allSatisfy { atLimit(SectionRules.distanceM(centre, $0)) })
        }

        // A line too short or too long has no section.
        precondition(!SectionRules.fits(from: munich, to: (11.581, 48.14)))
        precondition(SectionRules.fits(from: munich, to: (11.6, 48.14)))
        precondition(!SectionRules.fits(from: munich, to: hamburg))
        precondition(SectionRules.fits(from: munich, to: held))
        print("NativeMapSectionCheck: ok")
    }
}
