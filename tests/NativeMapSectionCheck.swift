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

    static func main() async {
        await ReelCheck.run()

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

        // The axes tick at round kilometres.
        let ticks = SectionRules.axisTicks(lengthM: 30_000, everyKm: 10)
        precondition(ticks.map(\.km) == [0, 10, 20, 30] && ticks.map(\.at) == [0, 1.0 / 3, 2.0 / 3, 1])
        precondition(SectionRules.axisTicks(lengthM: 0, everyKm: 10).isEmpty)
        precondition([40_000, 120_000, 300_000, 400_000].map { SectionRules.tickSpacingKm(lengthM: Double($0)) } == [10, 20, 50, 100])

        // The caption's numbers come off the header.
        precondition(SectionRules.lengthKm(section.header) == 74)
        // An end is named by its place and letter, or by the letter alone.
        precondition(SectionRules.endLabel("Kassel", "A") == "Kassel (A)" && SectionRules.endLabel(nil, "B") == "B")
        precondition(SectionRules.latestScan(section.header) == Int(SectionRules.parse(section.header.scannedAt!)!.timeIntervalSince1970))
        let unscanned = try! SectionRules.decode(encode(["scanned_at": NSNull()], cells))
        precondition(SectionRules.latestScan(unscanned.header) == nil)

        // A past step is asked for while its sweeps are kept, and not after.
        let now = SectionRules.parse("2026-11-19T12:00:00Z")!
        let day = TimeInterval(SectionRules.pastSeconds)
        precondition(SectionRules.kept(now.addingTimeInterval(-20 * 3600), now: now))
        precondition(SectionRules.kept(now.addingTimeInterval(-day), now: now))
        precondition(!SectionRules.kept(now.addingTimeInterval(-day - 300), now: now))

        // The panel's steps are the observed ones: two hours live, a window's own as far as sweeps are kept.
        let newest = Int(now.timeIntervalSince1970), later = now.addingTimeInterval(120), hour = 3600
        let live = SectionRules.steps(window: nil, newest: newest, now: later)
        precondition(live.count == 25 && live.first == newest - 7200 && live.last == newest)
        precondition(SectionRules.steps(window: nil, newest: nil, now: later).isEmpty)
        precondition(SectionRules.steps(window: (newest - 3 * hour, newest - 2 * hour), newest: newest, now: later).count == 13)
        let across = SectionRules.steps(window: (newest - 25 * hour, newest - 23 * hour), newest: newest, now: later)
        precondition(across.first == newest - 24 * hour + 300 && across.last == newest - 23 * hour)
        precondition(SectionRules.steps(window: (newest - 50 * hour, newest - 48 * hour), newest: newest, now: later).isEmpty)

        // A section opens at the map's step, and never in the forecast.
        precondition(SectionRules.openingStep([300, 600, 900], shown: 600) == 600)
        precondition(SectionRules.openingStep([300, 600, 900], shown: 1500) == 900)
        precondition(SectionRules.openingStep([300, 600, 900], shown: 100) == 300)
        precondition(SectionRules.openingStep([300, 600, 900], shown: nil) == 900)
        precondition(SectionRules.openingStep([], shown: 600) == nil)

        // The distance axis says km, on its last label.
        let labels = SectionRules.axisLabels(SectionRules.axisTicks(lengthM: 41_000, everyKm: 10))
        precondition(labels.map(\.text) == ["10", "20", "30 km"], "\(labels)")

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

/// Core's `sectionReel.test.ts`, against SectionReel.swift.
@MainActor
enum ReelCheck {
    /// A reel whose steps arrive when the check says so, or at once, and what it has said.
    @MainActor
    final class Bench {
        var asked: [Int] = []
        var said: [ReelState<String>] = []
        var waiting: [Int: () -> Void] = [:]
        var last: ReelState<String> { said.last! }
        private(set) var reel: SectionReel<String>!

        init(auto: Bool = true, fails: @escaping (_ step: Int, _ tries: Int) -> ReelAnswer<String>? = { _, _ in nil }) {
            reel = SectionReel(timing: ReelTiming(frame: 0.005, last: 0.01, retry: 0.005, settle: 0.003), load: { [unowned self] step, answer in
                asked.append(step)
                let reply = fails(step, asked.filter { $0 == step }.count) ?? .frame("#\(step)")
                if auto {
                    Task { answer(reply) }
                } else {
                    waiting[step] = { answer(reply) }
                }
            }, publish: { [unowned self] in said.append($0) })
        }

        /// The steps it stood at, in order, from its `from`th word on.
        func order(from: Int = 0) -> [Int] {
            said[from...].map(\.step).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
    }

    static func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0 ..< 1000 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        preconditionFailure("never \(what)")
    }

    static func run() async {
        let steps = [1, 2, 3, 4, 5]

        // Standing still, only the step on screen is asked for.
        var bench = Bench()
        bench.reel.show(steps, at: 3)
        precondition(bench.last.waiting)
        await until("arrived") { bench.last.frame == "#3" }
        precondition(bench.asked == [3] && !bench.last.waiting)

        // It plays through, starts over, and asks for each step once.
        bench = Bench()
        bench.reel.show(steps, at: 5)
        bench.reel.play()
        precondition(bench.last.playing)
        await until("all here") { bench.last.loaded.count == 5 }
        let from = bench.said.count
        await until("came round twice") { bench.order(from: from).count >= 12 }
        bench.reel.pause()
        precondition(!bench.last.playing && bench.asked.sorted() == steps)
        let order = bench.order(from: from), start = order.firstIndex(of: 5)!
        precondition(Array(order[start ..< start + 6]) == [5, 1, 2, 3, 4, 5], "\(order)")
        for state in bench.said where state.loaded.contains(state.step) { precondition(state.frame == "#\(state.step)") }

        // Every fourth step comes first and is waited for, the ones between join as they arrive.
        bench = Bench(auto: false)
        bench.reel.show(Array(1 ... 9), at: 9)
        bench.waiting[9]!()
        bench.reel.play()
        precondition(bench.asked == [9, 1], "the one waited for alone")
        precondition(bench.last.step == 9 && bench.last.waiting)
        bench.waiting[1]!()
        precondition(bench.last.step == 1 && bench.asked == [9, 1, 5, 3], "then coarse to fine")
        bench.waiting[3]!()
        await until("went on over the one between") { bench.last.step == 3 }
        await until("waits for the coarse one") { bench.last.waiting }
        precondition(bench.last.step == 3)
        bench.waiting[5]!()
        precondition(bench.last.step == 5)
        bench.reel.clear()

        // A whole day plays at half hours and is scrubbed at every step.
        bench = Bench()
        bench.reel.show(Array(1 ... 288), at: 288)
        bench.reel.play()
        await until("asked for what it plays") { bench.asked.count == 48 }
        try? await Task.sleep(for: .milliseconds(30))
        precondition(bench.asked.count == 48 && bench.asked.allSatisfy { (288 - $0) % 6 == 0 })
        bench.reel.seek(101)
        await until("any step") { bench.last.frame == "#101" }

        // A step that failed is tried once more, and passed over if it fails again.
        bench = Bench { step, tries in step == 2 || (step == 3 && tries == 1) ? .failed : nil }
        bench.reel.show(steps, at: 1)
        bench.reel.play()
        await until("played") { bench.said.contains { $0.step == 3 } && bench.asked.filter { $0 == 2 }.count == 2 }
        await until("played to the end") { bench.last.step == 5 }
        bench.reel.pause()
        precondition(!bench.said.contains { $0.step == 2 } && bench.said.contains { $0.frame == "#3" })

        // An answer of not just now is waited out, and playing goes on.
        bench = Bench { step, tries in step == 1 && tries < 6 ? .busy : nil }
        bench.reel.show(steps, at: 5)
        bench.reel.play()
        await until("asked again") { bench.asked.filter { $0 == 1 }.count == 3 }
        precondition(bench.last.playing && bench.last.waiting && bench.last.trouble == nil)
        await until("went on") { bench.said.contains { $0.step == 1 && $0.frame == "#1" } }
        precondition(bench.last.playing)
        bench.reel.clear()

        // Two steps in a row that fail stop it, and say so.
        bench = Bench { step, _ in step == 5 ? nil : .failed }
        bench.reel.show(steps, at: 5)
        await until("arrived") { bench.last.frame == "#5" }
        bench.reel.play()
        await until("stopped") { !bench.last.playing }
        precondition(bench.last.trouble == .failed && Set(bench.asked).count == 3, "the others are not asked for")

        // A step with no picture says why, and shows none from before.
        bench = Bench { step, _ in step == 2 ? .gone : step == 3 ? .failed : nil }
        bench.reel.show(steps, at: 1)
        await until("arrived") { bench.last.frame == "#1" }
        bench.reel.seek(2)
        await until("gone") { bench.last.trouble == .gone }
        precondition(bench.last.frame == nil && bench.asked.filter { $0 == 2 }.count == 1, "what is gone is not asked for again")
        bench.reel.seek(3)
        await until("failed") { bench.last.trouble == .failed }
        bench.reel.retry()
        precondition(bench.last.trouble == nil && bench.last.waiting)

        // Scrubbing stops it, and a scrub across several asks only for the one it rests on.
        bench = Bench(auto: false)
        bench.reel.show(steps, at: 1)
        bench.reel.play()
        bench.reel.seek(4)
        precondition(!bench.last.playing && bench.last.step == 4)
        bench.waiting[1]!()
        precondition(bench.last.loaded.isEmpty, "a step scrubbed past is let go")
        bench.reel.seek(3)
        bench.reel.seek(2)
        try? await Task.sleep(for: .milliseconds(30))
        precondition(bench.asked == [1, 2], "\(bench.asked)")

        // Once played, it loads the rest paused or scrubbed, one at a time.
        bench = Bench(auto: false)
        bench.reel.show(steps, at: 5)
        bench.waiting[5]!()
        precondition(bench.asked == [5], "nothing more before it is played")
        bench.reel.play()
        bench.waiting[1]!()
        await until("two at once") { bench.asked.count == 4 }
        bench.reel.pause()
        bench.waiting[bench.asked[2]]!()
        await until("one more") { bench.last.loaded.count == 3 }
        precondition(bench.asked.count == 4, "no other beside the one on its way")
        bench.reel.seek(1)
        bench.waiting[bench.asked[3]]!()
        await until("the last") { bench.asked.count == 5 }
        bench.waiting[bench.asked[4]]!()
        await until("all here, paused") { bench.last.loaded.count == 5 }
        precondition(bench.asked.sorted() == steps && bench.last.step == 1 && !bench.last.playing)

        // With nothing left to play it stops.
        bench = Bench { step, _ in step == 1 ? nil : .gone }
        bench.reel.show(steps, at: 1)
        bench.reel.play()
        await until("stopped") { !bench.last.playing }
        await until("kept its own") { bench.last.frame == "#1" }

        // Going along with another player, it is at that one's step and asks ahead while that one runs.
        bench = Bench()
        bench.reel.show(steps, at: 5)
        await until("arrived") { bench.last.frame == "#5" }
        bench.reel.follow(2, running: true)
        precondition(bench.last.step == 2 && bench.last.playing)
        await until("all here") { bench.last.loaded.count == 5 }
        precondition(bench.asked.sorted() == steps)
        // Past its newest step, as in a forecast, it stays there.
        bench.reel.follow(9, running: true)
        precondition(bench.last.step == 5 && bench.last.frame == "#5")
        bench.reel.follow(1, running: true)
        try? await Task.sleep(for: .milliseconds(30))
        precondition(bench.last.step == 1 && bench.last.frame == "#1", "it moves only when told")
        bench.reel.follow(1, running: false)
        precondition(!bench.last.playing)

        // At the newest step it goes along with the next one; anywhere else it stays.
        bench = Bench()
        bench.reel.show(steps, at: 5)
        bench.reel.extend([2, 3, 4, 5, 6])
        precondition(bench.last.step == 6)
        bench.reel.seek(3)
        bench.reel.extend([3, 4, 5, 6, 7])
        precondition(bench.last.step == 3)
        bench.reel.extend([4, 5, 6, 7, 8])
        precondition(bench.last.step == 4, "its own step has gone off the start")
    }
}
