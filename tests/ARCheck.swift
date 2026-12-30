import Foundation
import Metal
import simd

/// Checks for the AR storm view's logic that runs without a device: the
/// volume decoder, the geodesy, the sun, the compass, the palettes, the map
/// link, the placement and picking of a storm, and the shaders, which are
/// compiled here with the Mac's own Metal and their uniform structs compared
/// against the Swift mirrors byte for byte.
///
/// `MC_AR_FIXTURE=/path/to/storm.mcvx` also decodes a real volume.
@main
enum ARCheck {
    @MainActor
    static func main() async throws {
        try volumes()
        try tiles()
        geodesy()
        sun()
        compass()
        palettes()
        links()
        try placementAndPicking()
        try marking()
        try shaders()
        try scanHistory()
        try await replaced()
        print("AR checks passed")
    }

    // MARK: A volume replaced at its path

    /// Answers every request with `body`, 500 for none.
    final class Bucket: URLProtocol {
        nonisolated(unsafe) static var body: Data?
        nonisolated(unsafe) static var asked = 0
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Self.asked += 1
            let answer = HTTPURLResponse(url: request.url!, statusCode: Self.body == nil ? 500 : 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// A scan built again puts its volumes at the same paths: a list that says
    /// so has the volume fetched again, the old one drawn until it has come.
    @MainActor
    static func replaced() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Bucket.self]
        let feed = StormFeed(session: URLSession(configuration: configuration))
        let path = "meteoradar/volumes/20261004T020500/de-T100054500355.mcvx"
        /// Takes the next list in: `asked` requests by now, and a volume of `dbz` drawn.
        func expect(_ dbz: Double, _ edition: String, asked: Int, _ why: String) async throws {
            let json = #"{"volumes":[{"code":"T100054500355","lon":11.58,"lat":48,"path":"\#(path)"\#(edition)}]}"#
            feed.ingest(try JSONDecoder.snake.decode(VolumeIndex.self, from: Data(json.utf8)))
            feed.reconcile()
            for _ in 0 ..< 200 where Bucket.asked < asked { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(200))
            precondition(Bucket.asked == asked, "\(why): \(Bucket.asked) requests, not \(asked)")
            precondition(feed.volumes[path]?.maxDbz == dbz, why)
        }
        Bucket.body = syntheticVolume()
        try await expect(50, #","version":"a","bytes":10"#, asked: 1, "the first list")
        Bucket.body = syntheticVolume(dbz: 40)
        try await expect(50, #","version":"a","bytes":10"#, asked: 1, "nothing replaced, nothing fetched")
        try await expect(50, "", asked: 1, "a list that does not say replaces nothing")
        let revision = feed.revision
        try await expect(40, #","version":"b","bytes":10"#, asked: 2, "another version is fetched and drawn")
        precondition(feed.revision > revision, "and the map places its storms again")
        Bucket.body = syntheticVolume(dbz: 30)
        try await expect(30, #","bytes":11"#, asked: 3, "so is another size, from a backend without versions")
        Bucket.body = nil
        try await expect(30, #","bytes":12"#, asked: 4, "one that will not come leaves the old one drawn")
    }

    // MARK: Volume

    /// A box with one storm in it: a column of 50 dBZ, 6 km across, from the
    /// floor to 9 km, in clear but well-seen air; no beam above 14 km.
    static func syntheticVolume(nx: Int = 40, ny: Int = 40, nz: Int = 32, dbz strong: Double = 50) -> Data {
        let header: [String: Any] = [
            "code": "G4800011580", "reference_time": "2026-10-04T02:05:00+00:00",
            "lon": 11.58, "lat": 48.0, "nx": nx, "ny": ny, "nz": nz,
            "step_m": [1000.0, 1000.0, 500.0], "origin_m": [-20000.0, -20000.0, 0.0],
            "dbz_floor": -32.0, "dbz_scale": 2.0, "sites": ["deisn"], "coverage": 1.0,
            "network": "de", "tier": 2, "scanned_at": "2026-10-04T02:09:00+00:00",
        ]
        let json = try! JSONSerialization.data(withJSONObject: header)
        var data = Data("MCVX".utf8)
        for value in [UInt32(1), UInt32(json.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(json)
        var voxels = [UInt8](repeating: 0, count: nx * ny * nz * 2)
        for z in 0 ..< nz {
            for y in 0 ..< ny {
                for x in 0 ..< nx {
                    let i = ((z * ny + y) * nx + x) * 2
                    let dx = Double(x) + 0.5 - Double(nx) / 2, dy = Double(y) + 0.5 - Double(ny) / 2
                    let inside = dx * dx + dy * dy <= 9 && Double(z) * 0.5 < 9
                    let dbz = inside ? strong : -10.0
                    voxels[i] = UInt8((dbz + 32) * 2)
                    voxels[i + 1] = Double(z) * 0.5 < 14 ? 255 : 0
                }
            }
        }
        data.append(contentsOf: voxels)
        return data
    }

    static func volumes() throws {
        let raw = syntheticVolume()
        let volume = try StormVolume.decode(raw)
        precondition(volume.header.nx == 40 && volume.header.nz == 32)
        precondition(volume.extentM == SIMD3(40_000, 40_000, 16_000))
        precondition(volume.originM == SIMD3(-20_000, -20_000, 0))
        precondition(abs(volume.maxDbz - 50) < 0.01, "max \(volume.maxDbz)")
        // 300 voxels of 50 dBZ remain, so the peel stops 14 dBZ below them.
        precondition(abs(volume.coreDbz - 36) < 0.01, "core \(volume.coreDbz)")
        precondition(volume.echoTopM == 9_000, "top \(String(describing: volume.echoTopM))")
        let centre = volume.sample(SIMD3(0.5, 0.5, 0.1))!
        precondition(abs(centre.dbz - 50) < 0.01 && centre.confidence == 1)
        precondition(volume.sample(SIMD3(0.5, 0.5, 0.95))!.confidence == 0)
        precondition(volume.sample(SIMD3(1.2, 0.5, 0.5)) == nil)

        // A ray along x at a quarter of the box's height meets the column at
        // the voxel its edge falls in, 3 km from the centre: x = 0.425.
        let hit = volume.firstHit(origin: SIMD3(-0.5, 0.5, 0.25), direction: SIMD3(1, 0, 0), uniforms: VolumeUniforms(), within: .infinity)
        precondition(hit.map { abs($0 - 0.925) < 0.015 } == true, "hit \(String(describing: hit))")
        precondition(volume.firstHit(origin: SIMD3(-0.5, 0.1, 0.25), direction: SIMD3(1, 0, 0), uniforms: VolumeUniforms(), within: .infinity) == nil)

        // The same bytes gzipped, as a fixture on disk would be.
        let deflated = try (raw as NSData).compressed(using: .zlib) as Data
        var gzip = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3])
        gzip.append(deflated)
        gzip.append(Data(count: 8))
        let inflated = try StormVolume.decode(gzip)
        precondition(inflated.header.code == "G4800011580")

        var wrong = raw
        wrong.removeLast(2)
        do { _ = try StormVolume.decode(wrong); preconditionFailure("short volume accepted") }
        catch StormVolume.DecodeError.wrongSize {} catch { preconditionFailure("wrong error \(error)") }
        do { _ = try StormVolume.decode(Data("NOPE".utf8) + raw.dropFirst(4)); preconditionFailure("bad magic accepted") }
        catch StormVolume.DecodeError.notAVolume {} catch { preconditionFailure("wrong error \(error)") }

        if let path = ProcessInfo.processInfo.environment["MC_AR_FIXTURE"] {
            let real = try StormVolume.decode(Data(contentsOf: URL(fileURLWithPath: path)))
            print(String(format: "fixture %@: %dx%dx%d, max %.1f dBZ, core %.1f dBZ, top %.0f m",
                         real.header.code, real.header.nx, real.header.ny, real.header.nz,
                         real.maxDbz, real.coreDbz, real.echoTopM ?? -1))
        }
    }

    /// A zoom-10 tile, 10 voxels across inside a one-voxel apron, with echo
    /// in a column in its middle and some in the apron, which is not its own.
    static func syntheticTile() -> Data {
        let nx = 12, ny = 12, nz = 8
        let header: [String: Any] = [
            "code": "T100053300356", "reference_time": "2026-10-05T01:50:00+00:00",
            "lon": 7.42, "lat": 47.9, "nx": nx, "ny": ny, "nz": nz,
            "step_m": [2600.0, 2600.0, 500.0], "origin_m": [-15600.0, -15600.0, 0.0],
            "tile": [10, 533, 356], "apron": [1, 1, 0],
            "dbz_floor": -32.0, "dbz_scale": 2.0, "coverage": 1.0, "network": "de", "tier": 2,
        ]
        let json = try! JSONSerialization.data(withJSONObject: header)
        var data = Data("MCVX".utf8)
        for value in [UInt32(1), UInt32(json.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(json)
        var voxels = [UInt8](repeating: 0, count: nx * ny * nz * 2)
        for z in 0 ..< nz {
            for y in 0 ..< ny {
                for x in 0 ..< nx {
                    let i = ((z * ny + y) * nx + x) * 2
                    let column = (5 ... 6).contains(x) && (5 ... 6).contains(y) && z <= 3
                    let apronEcho = x == 0 && y == 6 && z == 6
                    voxels[i] = UInt8(((column || apronEcho ? 45.0 : -10.0) + 32) * 2)
                    voxels[i + 1] = 255
                }
            }
        }
        data.append(contentsOf: voxels)
        return data
    }

    @MainActor
    static func tiles() throws {
        let tile = try StormVolume.decode(syntheticTile())
        precondition(tile.header.tile == [10, 533, 356] && tile.header.apron == [1, 1, 0])
        // The apron is not this tile's to draw.
        precondition(abs(tile.drawnMin.x - 1.0 / 12) < 1e-6 && abs(tile.drawnMax.y - 11.0 / 12) < 1e-6 && tile.drawnMin.z == 0)
        // Marched only round its echo, a voxel's margin each side, and never
        // into the apron. Echo in the apron still counts, as in core's
        // `echoPart`: it blends into the tile's edge.
        let bounds = tile.marchBounds!
        precondition(abs(bounds.min.x - 1.0 / 12) < 1e-6 && abs(bounds.max.x - 8.0 / 12) < 1e-6, "march x \(bounds)")
        precondition(abs(bounds.min.y - 4.0 / 12) < 1e-6 && abs(bounds.max.y - 8.0 / 12) < 1e-6, "march y \(bounds)")
        precondition(bounds.min.z == 0 && bounds.max.z == 1, "march z \(bounds)")
        // The echo top is the tile's own: the apron's higher echo does not count.
        precondition(tile.echoTopM == 2_000, "tile top \(String(describing: tile.echoTopM))")
        precondition(tile.textureBytes == 12 * 12 * 8 * 2)
        // A ray through the apron alone finds nothing; one through the column does.
        precondition(tile.firstHit(origin: SIMD3(0.04, 0.54, -1), direction: SIMD3(0, 0, 1), uniforms: VolumeUniforms(), within: .infinity) == nil)
        precondition(tile.firstHit(origin: SIMD3(0.5, 0.5, -1), direction: SIMD3(0, 0, 1), uniforms: VolumeUniforms(), within: .infinity) != nil)

        // Two tiles of one storm and a box from before tiles: two storms.
        func entry(_ json: String) throws -> StormEntry { try JSONDecoder.snake.decode(StormEntry.self, from: Data(json.utf8)) }
        let peak = try entry("""
            {"code":"T100053300356","lon":7.42,"lat":47.9,"path":"meteoradar/volumes/20261005T015000/de-T100053300356.mcvx","tier":2,"tile":[10,533,356],"system":"T100053300356","peak_dbz":55,"area_km2":120}
            """)
        let flank = try entry("""
            {"code":"T100053400356","lon":7.77,"lat":47.9,"path":"meteoradar/volumes/20261005T015000/de-T100053400356.mcvx","tier":2,"tile":[10,534,356],"system":"T100053300356","peak_dbz":40,"area_km2":80}
            """)
        let core = try entry("""
            {"code":"T110106600712","lon":7.3,"lat":47.9,"path":"meteoradar/volumes/20261005T015000/de-T110106600712.mcvx","tier":2,"tile":[11,1066,712]}
            """)
        let old = try entry("""
            {"code":"G4800011580","lon":11.58,"lat":48.0,"path":"meteoradar/volumes/20261004T020500/de-G4800011580.mcvx","tier":2}
            """)
        precondition(peak.stormKey == "T100053300356" && flank.stormKey == peak.stormKey && peak.isStormPeak && !flank.isStormPeak)
        precondition(old.stormKey == old.path && old.isStormPeak)
        precondition(peak.estimatedTextureBytes == 106 * 106 * 64 && core.estimatedTextureBytes == 54 * 54 * 64)
        precondition(old.estimatedTextureBytes == 160 * 160 * 64)

        let scene = StormScene(frame: GeoFrame(latitude: 47.5, longitude: 7.5, altitude: 300))
        let placed = scene.placeAll([flank, peak, old], volumes: [flank.path: tile]) { _ in nil }
        let groups = scene.groups(placed)
        precondition(groups.count == 2, "storms \(groups.map(\.key))")
        let storm = groups.first { $0.key == peak.stormKey }!
        precondition(storm.tiles.count == 2 && storm.reference.entry.code == peak.code)
        precondition(storm.peakDbz == 55 && storm.areaKm2 == 200 && storm.peelFloor == tile.coreDbz)
        // A tile's box spans its tile before its volume has loaded: about 26 km at 47.9N.
        let unloaded = placed.first { $0.entry.code == peak.code }!
        let width = length(SIMD3(unloaded.boxToWorld.columns.0.x, unloaded.boxToWorld.columns.0.y, unloaded.boxToWorld.columns.0.z))
        precondition(abs(width - 26_100) < 300, "tile width \(width)")
        // Selecting a storm selects every tile of it.
        scene.selectedKey = storm.key
        precondition(storm.tiles.allSatisfy { scene.modeApplies(to: $0) })
        precondition(!scene.modeApplies(to: groups.first { $0.key == old.stormKey }!.reference))
        precondition(MapLink.search(for: peak, cell: nil) == "?layer=cells3d&cloud=20261005T015000/de-T100053300356")

        // Coarse tiles: a zoom-10 tile's parent halves x and y, a zoom-11's quarters them.
        precondition(peak.coarseParent == [9, 266, 178] && core.coarseParent == [9, 266, 178] && old.coarseParent == nil)
        let parent = try entry("""
            {"code":"T090026600178","lon":7.38,"lat":48.05,"path":"meteoradar/volumes/20261005T015000/de-T090026600178.mcvx","tier":2,"tile":[9,266,178],"coarse":true}
            """)
        let feed = StormFeed()
        feed.ingest(VolumeIndex(referenceTime: nil, volumes: [peak, flank, core, parent, old]))
        precondition(feed.entries.count == 4 && feed.coarse[[9, 266, 178]]?.code == parent.code, "coarse kept aside")
        // Near, every tile draws itself; far, the coarse tile stands in for them.
        feed.viewer = (47.9, 7.5)
        precondition(feed.drawUnit(for: peak).path == peak.path)
        feed.viewer = (47.0, 7.4)
        precondition(feed.drawUnit(for: peak).path == parent.path && feed.drawUnit(for: core).path == parent.path)
        precondition(feed.drawUnit(for: old).path == old.path)
        // A cell naming a tile not listed (a newer scan's) is linked to the
        // listed tile its centroid stands in.
        let stray = try JSONDecoder.snake.decode(TrackedCell.self, from: Data("""
            {"code":"2026100502250000000000","lon":\(peak.lon),"lat":\(peak.lat),"max_dbz":56,"volume":{"path":"meteoradar/volumes/20261005T020000/de-T100053300356.mcvx"}}
            """.utf8))
        precondition(peak.tileContains(lat: peak.lat, lon: peak.lon) && !flank.tileContains(lat: peak.lat, lon: peak.lon))
        feed.ingest(cells: [stray])
        precondition(feed.cell(for: peak)?.code == stray.code, "stray cell linked by position")
        // Until the coarse tile has loaded, the plan falls back to the fine ones.
        precondition(feed.drawPlan().allSatisfy { $0.coarse != true }, "plan before the coarse tile loads")
    }

    // MARK: Geodesy

    static func geodesy() {
        let viewer = GeoFrame(latitude: 48.0, longitude: 11.0, altitude: 0)
        // A point on the ellipsoid 60 km north drops about d^2 / 2R below the
        // viewer's horizontal plane: 282 m.
        let north60 = Geo.destination(lat: 48.0, lon: 11.0, bearing: 0, metres: 60_000)
        let p = viewer.enu(latitude: north60.lat, longitude: north60.lon, altitude: 0)
        precondition(abs(p.y - 60_000) < 200, "north \(p.y)")
        precondition(p.z < -275 && p.z > -290, "drop at 60 km \(p.z)")
        let east100 = Geo.destination(lat: 48.0, lon: 11.0, bearing: 90, metres: 100_000)
        let q = viewer.enu(latitude: east100.lat, longitude: east100.lon, altitude: 0)
        precondition(q.z < -770 && q.z > -800, "drop at 100 km \(q.z)")

        let (metres, bearing) = Geo.distanceBearing(fromLat: 48, lon: 11, toLat: north60.lat, lon: north60.lon)
        precondition(abs(metres - 60_000) < 1 && abs(bearing) < 0.01)
        let r = 6_378_137.0, lat = 48.1351, lon = 11.581
        let back = Geo.lonLat(mercatorX: lon * .pi / 180 * r, y: r * log(tan(.pi / 4 + lat * .pi / 360)))
        precondition(abs(back.lon - lon) < 1e-9 && abs(back.lat - lat) < 1e-9, "mercator \(back)")
        precondition(Geo.compassPoint(247, points: Geo.englishCompassPoints) == "WSW" && Geo.compassPoint(80, points: Geo.englishCompassPoints) == "E")
        precondition(abs(Geo.angleDifference(10, 350) - 20) < 1e-9 && abs(Geo.angleDifference(350, 10) + 20) < 1e-9)
        precondition(abs(GeoFrame.horizonDip(eyeAboveGround: 100) - 0.321) < 0.005)

        let moved = DeadReckoning.advance(lat: 48, lon: 11, headingDeg: 90, speedKmh: 60, minutes: 10)
        let (km10, east) = Geo.distanceBearing(fromLat: 48, lon: 11, toLat: moved.lat, lon: moved.lon)
        precondition(abs(km10 - 10_000) < 1 && abs(east - 90) < 0.1)
    }

    static func sun() {
        // Munich on the June solstice: the sun culminates at 90 - 48.14 + 23.44
        // degrees, due south, around 11:15 UTC.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 6, day: 21))!
        var best = (elevation: -90.0, azimuth: 0.0, minute: 0)
        for minute in stride(from: 0, to: 1_440, by: 1) {
            let position = SunPosition.at(day.addingTimeInterval(Double(minute) * 60), latitude: 48.14, longitude: 11.58)
            if position.elevation > best.elevation { best = (position.elevation, position.azimuth, minute) }
        }
        precondition(abs(best.elevation - 65.3) < 0.1, "culmination \(best.elevation)")
        precondition(abs(best.azimuth - 180) < 1.5, "culmination azimuth \(best.azimuth)")
        precondition(abs(best.minute - 676) < 4, "culmination at minute \(best.minute)")
        let morning = SunPosition.at(day.addingTimeInterval(4 * 3600), latitude: 48.14, longitude: 11.58)
        precondition(morning.azimuth > 60 && morning.azimuth < 80 && morning.elevation > 5, "morning \(morning)")
        let night = SunPosition.at(day.addingTimeInterval(23 * 3600), latitude: 48.14, longitude: 11.58)
        precondition(night.elevation < -10)
    }

    static func compass() {
        // Upright in portrait: gravity down the screen. The field points north
        // and down. Device axes: x right, y up, z out of the screen.
        let gravity = SIMD3<Double>(0, -1, 0)
        let facingNorth = SIMD3<Double>(0, -40, -20)   // north is out of the back
        let facingEast = SIMD3<Double>(-20, -40, 0)    // north is to the left
        let facingSouthWest = SIMD3<Double>(20 / 2.squareRoot(), -40, 20 / 2.squareRoot())
        precondition(abs(Compass.cameraAzimuth(gravity: gravity, magneticField: facingNorth)!) < 1e-6)
        precondition(abs(Compass.cameraAzimuth(gravity: gravity, magneticField: facingEast)! - 90) < 1e-6)
        precondition(abs(Compass.cameraAzimuth(gravity: gravity, magneticField: facingSouthWest)! - 225) < 1e-6)
        // Lying flat, face up: the camera looks at the ground; no heading.
        precondition(Compass.cameraAzimuth(gravity: SIMD3(0, 0, -1), magneticField: SIMD3(0, 20, -40)) == nil)
    }

    static func palettes() {
        // classic: index (45 + 32.5) * 2 = 155, the table starting at 57.
        let packed = ColormapTables.tables["classic"]!.rgba[155 - 57]
        let rgb = Colormaps.colour(dbz: 45, palette: "classic")
        precondition(rgb == SIMD3(UInt8(packed >> 24), UInt8((packed >> 16) & 0xFF), UInt8((packed >> 8) & 0xFF)))
        precondition(Colormaps.colour(dbz: -20, palette: "classic") == SIMD3(0, 0, 0))
        precondition(Colormaps.colour(dbz: 45, palette: "no such palette") == rgb)
        for name in Colormaps.names { precondition(ColormapTables.tables[name] != nil, name) }
        precondition(Colormaps.ramp(palette: "homeyer").count == 1024)
    }

    static func links() {
        let path = "meteoradar/volumes/20261004T020500/de-G1374918628.mcvx"
        precondition(MapLink.cloudLink(path) == "20261004T020500/de-G1374918628")
        precondition(MapLink.cloudLink("meteoradar/volumes/20261004T020500/../../x.mcvx") == nil)
        precondition(MapLink.cloudLink("meteoradar/volumes/20261005T015000/de-T100053300344.mcvx") == "20261005T015000/de-T100053300344")
        precondition(MapLink.cloudLink("meteoradar/volumes/20261005T015000/de-T1000533003.mcvx") == nil)
        precondition(MapLink.isCellCode("2026100402050000012345") && !MapLink.isCellCode("20261004020500000123"))
        let entry = try! JSONDecoder.snake.decode(StormEntry.self, from: Data("""
            {"code":"G1374918628","network":"de","lon":6.28,"lat":47.49,"path":"\(path)","tier":2}
            """.utf8))
        precondition(MapLink.search(for: entry, cell: nil) == "?layer=cells3d&cloud=20261004T020500/de-G1374918628")
        // Shared links: the map's root on one of the app's hosts, with a query.
        func opening(_ link: String) -> String? { MapLink.search(opening: URL(string: link)!) }
        precondition(opening("https://app.meteocool.com/?layer=cells3d&cell=2026100612340000012345&shared=20261006T1234Z")
            == "?layer=cells3d&cell=2026100612340000012345&shared=20261006T1234Z")
        precondition(opening("https://APP.meteocool.com/?latLonZ=48.1,11.5,9") == "?latLonZ=48.1,11.5,9")
        precondition(opening("https://next.meteocool.com/?layer=radar") == "?layer=radar")
        for host in ["meteocool.com", "www.meteocool.com", "meteocool.de", "www.meteocool.de", "WWW.Meteocool.de"] {
            precondition(opening("https://\(host)/?layer=radar") == "?layer=radar", host)
        }
        precondition(!MeteocoolEnvironment.isWebHost("meteocool.com"), "A link's host, not one the map loads from")
        precondition(opening("https://demo.meteocool.com?layer=radar") == "?layer=radar", "The retired demo's links open on the live weather")
        precondition(opening("https://app.meteocool.com/?q=%3Cscript%3E") == "?q=%3Cscript%3E", "Stays percent-encoded")
        for link in ["https://app.meteocool.com/", "https://app.meteocool.com/?", "https://app.meteocool.com/ios.html?layer=radar",
                     "https://app.meteocool.com/post_location?x=1", "http://app.meteocool.com/?layer=radar",
                     "https://app.meteocool.com:8443/?layer=radar", "https://meteocool.com/", "https://meteocool.com/privacy.html?layer=radar",
                     "https://meteocool.de.evil.example/?layer=radar", "https://evil.meteocool.de/?layer=radar",
                     "https://app.meteocool.com.evil.example/?layer=radar", "https://evil.example/?layer=radar"] {
            precondition(opening(link) == nil, link)
        }
        // The 3D map's own page (core's `lib/map3dPath.ts`): a link naming no map opens the 3D one.
        precondition(opening("https://app.meteocool.com/3d.html") == "?layer=cells3d")
        precondition(opening("https://app.meteocool.com/3d?latLonZ=48.1,11.5,9") == "?layer=cells3d&latLonZ=48.1,11.5,9")
        precondition(opening("https://app.meteocool.com/3d/?layer=radar") == "?layer=radar")
        precondition(opening("https://app.meteocool.com/3d.htm") == nil && opening("https://evil.example/3d.html") == nil)
        // Other apps' links into the map, on meteocool's own scheme.
        precondition(opening("meteocool://map?latLonZ=48.1374,11.5755,9.0") == "?latLonZ=48.1374,11.5755,9.0")
        for link in ["meteocool://", "meteocool://map", "meteocool://map?", "meteocool://other?latLonZ=1,2,3",
                     "meteocool://map/ios.html?layer=radar"] {
            precondition(opening(link) == nil, link)
        }
        // A flight's link: meteoair.html on one of the app's hosts, opened in meteoair mode; the page alone too.
        func flight(_ link: String) -> String? { MapLink.flight(opening: URL(string: link)!) }
        precondition(flight("https://app.meteocool.com/meteoair.html?fly=46.3100,10.2400&alt=FL130&spd=256kt")
            == "fly=46.3100,10.2400&alt=FL130&spd=256kt")
        precondition(flight("https://demo.meteocool.com/meteoair?fly=45.1,9.2&weather=demo") == "fly=45.1,9.2&weather=demo")
        precondition(flight("https://app.meteocool.com/meteoair.html") == "", "The flight's page alone")
        for link in ["https://app.meteocool.com/?fly=1,2", "https://evil.example/meteoair.html?fly=1,2",
                     "http://app.meteocool.com/meteoair.html?fly=1,2", "https://app.meteocool.com/x/meteoair.html"] {
            precondition(flight(link) == nil, link)
        }
        precondition(opening("https://app.meteocool.com/meteoair.html?fly=1,2") == nil, "Not a map link")
        let page = MeteocoolEnvironment.app.flightURL(query: "fly=46.31,10.24&weather=demo")
        precondition(page.path == "/ios.html" && page.fragment == "meteoair", page.absoluteString)
        precondition(page.query?.hasPrefix("version=") == true && page.query?.hasSuffix("&fly=46.31,10.24&weather=demo") == true, page.absoluteString)
        precondition(MeteocoolEnvironment.app.flightURL(query: "").query?.contains("&") == false)
        // meteoair's way back to the radar map (core's radarMapHref), and the pages that are meteoair's own.
        for link in ["https://app.meteocool.com/ios.html?version=4.3.0", "https://app.meteocool.com/ios.html?layer=radar#",
                     "https://next.meteocool.com/"] {
            precondition(MapLink.leavesFlight(URL(string: link)!), link)
        }
        for link in [page.absoluteString, "https://app.meteocool.com/ios.html#MeteoAir", "https://next.meteocool.com/meteoair.html?fly=1,2",
                     "https://example.com/", "about:blank"] {
            precondition(!MapLink.leavesFlight(URL(string: link)!), link)
        }
        let script = MapLink.openScript(search: "?a=\"</script>")!
        precondition(script.contains(#"["?a=\"<\/script>"][0]"#) || script.contains(#"["?a=\"</script>"][0]"#), script)
    }

    // MARK: Scene

    @MainActor
    static func placementAndPicking() throws {
        let volume = try StormVolume.decode(syntheticVolume())
        // The storm 30 km due north of the viewer.
        let at = Geo.destination(lat: 48, lon: 11, bearing: 0, metres: 30_000)
        let entry = try JSONDecoder.snake.decode(StormEntry.self, from: Data("""
            {"code":"G1","lon":\(at.lon),"lat":\(at.lat),"path":"meteoradar/volumes/20261004T020500/de-G4800011580.mcvx","tier":2,"scanned_at":"2026-10-04T02:09:00Z"}
            """.utf8))
        let scene = StormScene(frame: GeoFrame(latitude: 48, longitude: 11, altitude: 500))
        scene.now = ISODate.parse("2026-10-04T02:15:00Z")!

        var storm = scene.place(entry, volume: volume, cell: nil)
        // North is -z in ARKit's world; the box's floor is sea level, 500 m
        // below the viewer, and the earth's curve takes another 70 m.
        precondition(abs(storm.centre.x) < 1 && abs(storm.centre.z + 30_000) < 20, "centre \(storm.centre)")
        precondition(storm.centre.y < -560 && storm.centre.y > -580, "height \(storm.centre.y)")
        precondition(abs(storm.distance - 30_000) < 1 && abs(storm.bearing) < 0.01)
        precondition(abs(storm.age! - 360) < 1)

        // A heading error of 10 degrees turns everything 10 degrees anticlockwise.
        scene.alignmentError = 10
        let turned = scene.place(entry, volume: volume, cell: nil)
        precondition(abs(StormScene.frameAzimuth(ofWorld: SIMD3<Float>(turned.centre)) - 350) < 0.05)
        scene.alignmentError = 0

        // A camera at the origin looking north, 5 degrees up: the column's
        // middle, 30 km away and 4.5 km up, is just above the screen's centre.
        let pose = lookingNorth(pitch: 5)
        let centre = pose.project(SIMD3<Float>(storm.centre + storm.up * 4_500))!
        precondition(abs(centre.x - 200) < 1 && centre.y < 300 && centre.y > 200, "projected \(centre)")
        let group = scene.groups([storm])[0]
        precondition(group.key == entry.path && group.reference.entry.code == "G1")
        precondition(scene.pick(centre, pose: pose, groups: [group])?.key == entry.path)
        precondition(scene.pick(CGPoint(x: 20, y: 300), pose: pose, groups: [group]) == nil)

        func hits(_ dbz: Double, stretch: Double = 1, pitch: Float = 5) -> Bool {
            let cloud = scene.place(entry, volume: try! StormVolume.decode(syntheticVolume(dbz: dbz)), cell: nil)
            let target = scene.groups([cloud])[0]
            return scene.pick(CGPoint(x: 200, y: 300), pose: lookingNorth(pitch: pitch), targets: [(cloud, target)],
                              stretch: simd_double4x4(diagonal: SIMD4(1, stretch, 1, 1))) != nil
        }
        scene.mode = .shells
        precondition(!hits(40), "Between shells")
        precondition(hits(35), "On the lowest shell")
        scene.mode = .live
        precondition(hits(22), "A weak cloud is visible")
        precondition(!hits(35, pitch: 20) && hits(35, stretch: 2, pitch: 20))

        // The cut for Slice faces the viewer: its normal points back at them.
        scene.mode = .slice
        scene.sliderValue = 0
        let (_, normal) = scene.cutPlane(for: group, pose: pose)!
        precondition(normal.z > 0.99, "slice normal \(normal)")
        let uniforms = scene.uniforms(for: storm, group: group, volume: volume, pose: pose,
                                      target: CGSize(width: 200, height: 300), light: SIMD3(0, 0, 1))
        precondition(uniforms.planeNormal.w == 1 && uniforms.planeNormal.y < -0.99, "box normal \(uniforms.planeNormal)")

        // Extrapolating a storm moving east at 60 km/h, measured six minutes ago.
        scene.extrapolate = true
        let cell = try JSONDecoder.snake.decode(TrackedCell.self, from: Data("""
            {"code":"2026100402050000012345","lon":\(at.lon),"lat":\(at.lat),"heading_deg":90,"speed_kmh":60}
            """.utf8))
        storm = scene.place(entry, volume: volume, cell: cell)
        precondition(abs((storm.extrapolatedMinutes ?? 0) - 6) < 0.01 && abs(storm.centre.x - 6_000) < 50, "moved \(storm.centre)")
    }

    /// A marker from a ray: on the echo it meets, else the ground below the
    /// horizon, else the assumed cloud base; and back to the map.
    @MainActor
    static func marking() throws {
        let viewer = GeoFrame(latitude: 48, longitude: 11, altitude: 500)
        let far = Geo.destination(lat: 48, lon: 11, bearing: 123, metres: 87_000)
        let enu = viewer.enu(latitude: far.lat, longitude: far.lon, altitude: 3_200)
        let back = viewer.geodetic(enu: enu)
        precondition(abs(back.latitude - far.lat) < 1e-7 && abs(back.longitude - far.lon) < 1e-7 && abs(back.altitude - 3_200) < 0.01,
                     "geodetic \(back)")

        let volume = try StormVolume.decode(syntheticVolume())
        let at = Geo.destination(lat: 48, lon: 11, bearing: 0, metres: 30_000)
        let entry = try JSONDecoder.snake.decode(StormEntry.self, from: Data("""
            {"code":"G1","lon":\(at.lon),"lat":\(at.lat),"path":"meteoradar/volumes/20261004T020500/de-G4800011580.mcvx","tier":2,"scanned_at":"2026-10-04T02:09:00Z"}
            """.utf8))
        let scene = StormScene(frame: viewer)
        let storm = scene.place(entry, volume: volume, cell: nil)
        let group = scene.groups([storm])[0]
        let targets = [(storm: storm, group: group)]

        // Through the column 4.5 km up: on its near side, about 27 km north, a little lower.
        let pose = lookingNorth(pitch: 5)
        let aim = pose.project(SIMD3<Float>(storm.centre + storm.up * 4_500))!
        let echo = scene.mark(aim, pose: pose, targets: targets)!
        let (toEcho, bearing) = Geo.distanceBearing(fromLat: 48, lon: 11, toLat: echo.latitude, lon: echo.longitude)
        precondition(echo.source == .echo && toEcho > 26_000 && toEcho < 30_000 && abs(Geo.angleDifference(bearing, 0)) < 0.5,
                     "echo \(echo) at \(toEcho)")
        precondition((echo.altitude ?? 0) > 3_800 && (echo.altitude ?? 0) < 4_500, "echo height \(echo)")

        // Clear sky 60 degrees up: a cloud 1.5 km over the ground, 866 m out.
        let up = lookingNorth(pitch: 60)
        let middle = CGPoint(x: 200, y: 300)
        let cloud = scene.mark(middle, pose: up, targets: targets)!
        let toCloud = Geo.distanceBearing(fromLat: 48, lon: 11, toLat: cloud.latitude, lon: cloud.longitude).metres
        precondition(cloud.source == .assumedBase && abs(toCloud - 866) < 5, "cloud \(cloud) at \(toCloud)")
        precondition(abs((cloud.altitude ?? 0) - (scene.groundAltitude + ARMarker.assumedBaseM)) < 2, "cloud height \(cloud)")

        // Below the horizon, the ground; just over it, nothing worth marking.
        precondition(scene.mark(middle, pose: lookingNorth(pitch: -10), targets: [])?.source == .ground)
        precondition(scene.mark(middle, pose: lookingNorth(pitch: 1), targets: []) == nil)

        let search = cloud.mapSearch
        precondition(search.hasPrefix("?layer=radar&latLonZ=") && search.contains("&point="), "search \(search)")
        let view = NativeMapLink(search: search)!
        precondition(abs(view.latitude - cloud.latitude) < 1e-4 && view.zoom == 10, "view \(view)")
        let pair = PointLink.parsePair(NativeMapLink.parameters(search)["point"])!
        precondition(abs(pair.latitude - cloud.latitude) < 1e-4 && abs(pair.longitude - cloud.longitude) < 1e-4)
    }

    static func lookingNorth(pitch: Float) -> CameraPose {
        let p = pitch * .pi / 180
        let cameraToWorld = simd_float4x4(simd_quatf(angle: p, axis: SIMD3(1, 0, 0)))
        let fovY: Float = 55 * .pi / 180, aspect: Float = 400.0 / 600, near: Float = 1, far: Float = 400_000
        let ys = 1 / tan(fovY / 2), xs = ys / aspect, zs = far / (near - far)
        let projection = simd_float4x4(columns: (SIMD4(xs, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, zs * near, 0)))
        return CameraPose(view: cameraToWorld.transpose, projection: projection, position: .zero, viewport: CGSize(width: 400, height: 600))
    }

    // MARK: Shaders

    static func shaders() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("no Metal device; shader checks skipped")
            return
        }
        // Both variants: near to far with the layer limit, and the blender's.
        // Every Mac and iPhone GPU of Apple's reads its render target; the iOS
        // simulator's claims to and its compiler refuses, so there only the
        // blender is checked (the app falls back the same way).
        #if targetEnvironment(simulator)
        let fetchVariants = [false]
        #else
        let fetchVariants = device.supportsFamily(.apple1) ? [true, false] : [false]
        #endif
        for fetch in fetchVariants {
            let options = MTLCompileOptions()
            options.preprocessorMacros = ["STORM_FETCH": NSNumber(value: fetch ? 1 : 0)]
            let library = try device.makeLibrary(source: StormShaders.source, options: options)
            for name in ["fullscreen_vertex", "camera_fragment", "sky_fragment", "volume_fragment", "composite_fragment",
                         "line_vertex", "line_fragment"] {
                precondition(library.makeFunction(name: name) != nil, "missing \(name)")
            }
            // The uniform structs, as Metal lays them out, against their mirrors.
            func fragmentBufferSize(_ fragment: String, vertex: String = "fullscreen_vertex", format: MTLPixelFormat,
                                    layers: Bool = false) throws -> Int {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = format
                if layers { descriptor.colorAttachments[1].pixelFormat = .rg16Float }
                var reflection: MTLRenderPipelineReflection?
                _ = try device.makeRenderPipelineState(descriptor: descriptor, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
                let binding = reflection?.fragmentBindings.first { $0.type == .buffer && $0.index == 0 } as? MTLBufferBinding
                return binding?.bufferDataSize ?? -1
            }
            let volume = try fragmentBufferSize("volume_fragment", format: .rgba16Float, layers: fetch)
            precondition(volume == MemoryLayout<VolumeUniforms>.size, "VolumeUniforms: Metal \(volume), Swift \(MemoryLayout<VolumeUniforms>.size)")
            let camera = try fragmentBufferSize("camera_fragment", format: .bgra8Unorm)
            precondition(camera == MemoryLayout<CameraUniforms>.size, "CameraUniforms: Metal \(camera), Swift \(MemoryLayout<CameraUniforms>.size)")
            let sky = try fragmentBufferSize("sky_fragment", format: .bgra8Unorm)
            precondition(sky == MemoryLayout<SkyUniforms>.size, "SkyUniforms: Metal \(sky), Swift \(MemoryLayout<SkyUniforms>.size)")
        }
        precondition(MemoryLayout<LineVertex>.stride == 32)
        for style in CloudStyle.allCases {
            let opacity = try threeStorms(device: device, fetch: false, style: style)
            precondition(opacity > 0.001, "\(style) must render measured voxels")
        }

        // Three storms in a row, each about 0.4 opaque: with the layer limit
        // the one behind the first two is never drawn; through the blender it is.
        let one = 1 - exp(-0.8 * 0.62)
        let two = 1 - pow(1 - one, 2), three = 1 - pow(1 - one, 3)
        let blended = try threeStorms(device: device, fetch: false)
        precondition(abs(Double(blended) - three) < 0.04, "blender: alpha \(blended), three layers would be \(three)")
        guard fetchVariants.contains(true) else {
            print(String(format: "three storms in a row: blender %.3f (three layers %.3f); no layer limit on this GPU", blended, three))
            return
        }
        let limited = try threeStorms(device: device, fetch: true)
        print(String(format: "three storms in a row: layer limit %.3f (two layers %.3f), blender %.3f (three layers %.3f)",
                     limited, two, blended, three))
        precondition(abs(Double(limited) - two) < 0.04, "layer limit: alpha \(limited), two layers would be \(two)")
        // Layers are storms, not tiles: three tiles of one storm in a row are
        // one cloud and all drawn, as are two tiles of one and one of another.
        let oneStorm = try threeStorms(device: device, fetch: true, systems: [1, 1, 1])
        precondition(abs(Double(oneStorm) - three) < 0.04, "one storm's tiles: alpha \(oneStorm), all three would be \(three)")
        let twoStorms = try threeStorms(device: device, fetch: true, systems: [1, 1, 2])
        precondition(abs(Double(twoStorms) - three) < 0.04, "two storms: alpha \(twoStorms), all three would be \(three)")
    }

    /// The alpha at the middle of a frame looking down -z through three
    /// identical 1 km deep boxes of 30 dBZ storm, 10, 12 and 14 km away.
    static func threeStorms(device: MTLDevice, fetch: Bool, systems: [Float] = [1, 2, 3], style: CloudStyle = .cloud) throws -> Float {
        let options = MTLCompileOptions()
        options.preprocessorMacros = ["STORM_FETCH": NSNumber(value: fetch ? 1 : 0)]
        let library = try device.makeLibrary(source: StormShaders.source, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "volume_fragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        if fetch {
            descriptor.colorAttachments[1].pixelFormat = .rg16Float
        } else {
            let attachment = descriptor.colorAttachments[0]!
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        let size = 8
        func target(_ format: MTLPixelFormat) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)!
        }
        let colour = target(.rgba16Float), layers = target(.rg16Float)

        let volumeDescriptor = MTLTextureDescriptor()
        volumeDescriptor.textureType = .type3D
        volumeDescriptor.pixelFormat = .rg8Unorm
        volumeDescriptor.width = 8; volumeDescriptor.height = 8; volumeDescriptor.depth = 8
        let volume = device.makeTexture(descriptor: volumeDescriptor)!
        // 30 dBZ, seen perfectly: a density of 0.8 under core's ramp.
        let voxels: [UInt8] = (0 ..< 8 * 8 * 8 * 2).map { $0 % 2 == 0 ? 124 : 255 }
        voxels.withUnsafeBytes { volume.replace(region: MTLRegionMake3D(0, 0, 0, 8, 8, 8), mipmapLevel: 0, slice: 0,
                                                withBytes: $0.baseAddress!, bytesPerRow: 16, bytesPerImage: 128) }
        let ramp = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 1, mipmapped: false))!
        let white = [UInt8](repeating: 255, count: 1024)
        white.withUnsafeBytes { ramp.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 1024) }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if fetch {
            pass.colorAttachments[1].texture = layers
            pass.colorAttachments[1].loadAction = .clear
            pass.colorAttachments[1].storeAction = .dontCare
        }
        let queue = device.makeCommandQueue()!
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(volume, index: 0)
        encoder.setFragmentTexture(ramp, index: 1)
        encoder.setFragmentTexture(ramp, index: 2)

        let ys: Float = 1 / tan(Float.pi / 6), zs: Float = 100_000 / (1 - 100_000)
        let projection = simd_float4x4(columns: (SIMD4(ys, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, zs, 0)))
        // Near to far for the layer limit, far to near for the blender.
        let order = fetch ? [0, 1, 2] : [2, 1, 0]
        for box in order {
            let nearZ = 10_000 + Float(box) * 2_000
            // World to unit cube: x, y across 10 km, z through 1 km, far face at 0.
            var worldToBox = matrix_identity_float4x4
            worldToBox.columns.0.x = 1 / 10_000
            worldToBox.columns.1.y = 1 / 10_000
            worldToBox.columns.2.z = 1 / 1_000
            worldToBox.columns.3 = SIMD4(style == .points ? 0.25 : 0.5, style == .points ? 0.25 : 0.5, (nearZ + 1_000) / 1_000, 1)
            var u = VolumeUniforms()
            u.inverseViewProjection = projection.inverse
            u.worldToBox = worldToBox
            u.camera = SIMD4(0, 0, 0, 1)
            u.earth = SIMD4(0, -1e9, 0, 1)
            u.extentKm = SIMD4(10, 10, 1, 0)
            u.light = SIMD4(0, 0, 1, 0)
            u.shells = SIMD4(35, 45, 55, 0)
            u.viewport = SIMD2(Float(size), Float(size))
            u.slab = SIMD2(-1, 2)
            u.dbzFloor = -32
            u.dbzScale = 2
            u.low = Float(style.floor)
            u.high = Float(style.floor + style.band)
            u.mode = style.shaderMode
            u.steps = style == .points ? 512 : 96
            u.stepMetres = style == .points ? 25 : 40_000 / 96
            u.dim = 1
            u.system = systems[box]
            encoder.setFragmentBytes(&u, length: MemoryLayout<VolumeUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        let readback = device.makeBuffer(length: size * size * 8, options: .storageModeShared)!
        let blit = buffer.makeBlitCommandEncoder()!
        blit.copy(from: colour, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(0, 0, 0),
                  sourceSize: MTLSizeMake(size, size, 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: size * 8, destinationBytesPerImage: size * size * 8)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        let halves = readback.contents().bindMemory(to: Float16.self, capacity: size * size * 4)
        let middle = (size / 2 * size + size / 2) * 4
        return Float(halves[middle + 3])
    }
}

extension JSONDecoder {
    static var snake: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

extension ARCheck {
    /// core's `scripts/tests/scans` and `cloudHistory`: earlier scans found in the bucket.
    static func scanHistory() throws {
        typealias H = ScanHistory
        let newest = 1_759_702_200 // 2025-10-05 22:10:00Z
        precondition(H.earlierScans(newest: newest).count == 24)
        precondition(H.earlierScans(newest: newest).first == newest - 300 && H.earlierScans(newest: newest).last == newest - 7200)
        // A network on its own clock: France's runs land at :29 and :34.
        precondition(H.scanOnClock(known: newest - 60, picked: newest - 900) == newest - 960)
        precondition(H.stamp(newest) == "20251005T221000")
        precondition(H.scan(ofPath: "meteoradar/volumes/20251005T221000/de-T100053300344.mcvx") == newest)
        precondition(H.pathAt("meteoradar/volumes/20251005T221000/de-T100053300344.mcvx", scan: newest - 300, network: "fr",
                              code: H.tileCode(9, 268, 175)) == "meteoradar/volumes/20251005T220500/fr-T090026800175.mcvx")
        precondition(H.pathAt("not/a/volume.json", scan: newest, network: "de", code: "T00") == nil)
        precondition(H.tileCode(10, 533, 344) == "T100053300344")
        precondition(H.coarseOf([11, 1067, 689])! == (266, 172))
        precondition(H.coarseOf([8, 1, 1]) == nil)
        precondition(H.around([H.Place(network: "de", x: 5, y: 5), H.Place(network: "de", x: 6, y: 5)]).count == 12)
        // A quarter: nothing below two seeded columns; a core's as its four zoom-11 tiles.
        precondition(H.tilesToAsk(H.Quarter(tile: [10, 4, 6], peak: 40, columns: 1)).first.isEmpty)
        let plain = H.tilesToAsk(H.Quarter(tile: [10, 4, 6], peak: 40, columns: 5))
        precondition(plain.first == [[10, 4, 6]] && plain.second.count == 4)
        let core = H.tilesToAsk(H.Quarter(tile: [10, 4, 6], peak: 55, columns: 5))
        precondition(core.first == [[11, 8, 12], [11, 9, 12], [11, 8, 13], [11, 9, 13]] && core.second.isEmpty)

        // A coarse tile with echo only in its north-western quarter.
        let header: [String: Any] = [
            "code": "T0900268000175", "reference_time": "2025-10-05T22:10:00+00:00", "lon": 8.6, "lat": 50.1,
            "nx": 8, "ny": 8, "nz": 2, "step_m": [1000.0, 1000.0, 500.0], "origin_m": [-4000.0, -4000.0, 0.0],
            "dbz_floor": -32.0, "dbz_scale": 2.0, "network": "de", "tier": 2, "tile": [9, 268, 175], "apron": [0, 0, 0],
        ]
        let json = try JSONSerialization.data(withJSONObject: header)
        var data = Data("MCVX".utf8)
        for value in [UInt32(1), UInt32(json.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(json)
        var voxels = [UInt8](repeating: 0, count: 8 * 8 * 2 * 2)
        for z in 0 ..< 2 {
            for y in 0 ..< 8 {
                for x in 0 ..< 8 {
                    let i = ((z * 8 + y) * 8 + x) * 2
                    let dbz = y >= 4 && x < 4 ? 42.0 : 5.0
                    voxels[i] = UInt8((dbz + 32) * 2)
                    voxels[i + 1] = 255
                }
            }
        }
        data.append(contentsOf: voxels)
        let volume = try StormVolume.decode(data)
        let quarters = H.quarters(volume)
        precondition(quarters.count == 4)
        precondition(quarters[0].tile == [10, 536, 350] && quarters[0].columns == 16 && abs(quarters[0].peak - 42) < 0.01)
        precondition(quarters[1...].allSatisfy { $0.columns == 0 })
        precondition(H.peakDbz(volume) == 42)
        let entry = H.entry(path: "meteoradar/volumes/20251005T221000/de-T0900268000175.mcvx", volume: volume, network: "de")
        precondition(entry.coarse == true && entry.tile == [9, 268, 175] && entry.peakDbz == 42)
    }
}
