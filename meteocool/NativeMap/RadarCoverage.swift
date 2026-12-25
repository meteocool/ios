//
//  RadarCoverage.swift
//  meteocool
//
//  Where each radar network is the one drawn: core's `spec/coverage.json`,
//  its invariants (`coverage.test.ts`), and which network a point is on
//  (`layers/networkAt.ts`).
//

import Foundation
import MapKit

/// Each network's ground as paths in map points, ready to clip a layer to.
///
/// `exclusive` is where a network's own composite is drawn; `dwdHole` is
/// what DWD's composite gives up to it. Rings are EPSG:3857 metres in the
/// document, the same projection as MapKit's map points up to scale.
struct RadarCoverage: @unchecked Sendable, Equatable {
    struct Domain {
        let exclusive: CGPath
        let exclusiveBounds: MKMapRect
        let dwdHole: CGPath
    }

    let domains: [String: Domain]
    /// Every network's ground in one path (core's `AROUND_DMAX`).
    let allNetworks: CGPath
    let allNetworksBounds: MKMapRect
    /// The backend's own answer, not the copy in the app.
    let confirmed: Bool
    /// Those of `recentNetworks` the document does not have: a backend older
    /// than the app draws their neighbours there.
    let absent: [String]

    /// The same ground, whether or not the backend has `confirmed` it.
    static func == (lhs: RadarCoverage, rhs: RadarCoverage) -> Bool {
        lhs.domains.count == rhs.domains.count && lhs.domains.allSatisfy { code, domain in
            guard let other = rhs.domains[code] else { return false }
            return domain.exclusive == other.exclusive && domain.dwdHole == other.dwdHole
        }
    }

    /// The networks a backend may not have yet (core's `RECENT_NETWORKS`,
    /// `layers/ground.ts`). A code leaves this list once every backend
    /// serves it.
    static let recentNetworks = ["hu", "is", "mt", "at", "ro", "es"]

    /// Whether a network may be asked about by name (core's `isServed`): a
    /// backend refuses one it does not know, so a recent one only once the
    /// backend has said it has it.
    func serves(_ code: String) -> Bool {
        !Self.recentNetworks.contains(code) || (confirmed && !absent.contains(code))
    }

    /// Each network's grid as lon/lat boxes (core's `layers/extents.ts`):
    /// where the "no radar here" notice looks, and what a product of every
    /// network covers.
    static let extents: [String: (minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)] = [
        "de": (2.8125, 45, 19.6875, 56.25), "ch": (2.8, 43.7, 13.1, 49.6), "fr": (-8.1, 39.6, 12.7, 52.5),
        "cz": (10.1, 47.1, 20.5, 52.1), "pl": (12.0, 47.8, 25.6, 56.8), "be": (-0.6, 47.6, 9.1, 53.5),
        "sk": (13.8, 46.0, 24.3, 51.5), "lt": (18.2, 52.3, 29.1, 57.9), "ee": (20.1, 56.2, 29.9, 61.7),
        "ie": (-12.7, 50.4, -2.4, 55.7), "hr": (10.9, 40.6, 21.9, 48.2), "dk": (4.8, 52.9, 18.7, 59.7),
        "nl": (1.0, 49.5, 8.8, 55.3), "fi": (17.0, 57.8, 34.7, 70.8), "se": (8.7, 54.0, 27.2, 70.0),
        "no": (0.4, 56.2, 35.5, 72.8), "hu": (13.7, 44.0, 25.3, 50.2), "is": (-27.6, 61.8, -8.8, 68.3),
        "mt": (12.2, 34.0, 16.7, 37.7), "at": (11.1, 46.9, 16.7, 50.6), "ro": (18.2, 42.1, 31.2, 49.2),
        "es": (-11.7, 34.3, 5.7, 45.8), "us": (-130, 20, -60, 55),
    ]

    static func mapRect(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double) -> MKMapRect {
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: maxLat, longitude: minLon))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: minLat, longitude: maxLon))
        return MKMapRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    /// The extent of every network's grid (core's `EUROPE.extent`).
    static let wholeExtent: MKMapRect = extents.filter { $0.key != "us" }.values.reduce(MKMapRect.null) {
        $0.union(mapRect(minLon: $1.minLon, minLat: $1.minLat, maxLon: $1.maxLon, maxLat: $1.maxLat))
    }

    /// Whether `rect` touches the grid of any network there is (core's
    /// `overlaps`): the "no radar here" notice shows only when it touches none.
    func touchesRadar(_ rect: MKMapRect) -> Bool {
        Self.extents.contains { code, box in
            !absent.contains(code) && rect.intersects(Self.mapRect(minLon: box.minLon, minLat: box.minLat, maxLon: box.maxLon, maxLat: box.maxLat))
        }
    }

    /// DWD's tile extent, which its layer is cut to (core's `dwdRadarExtent`).
    static let dwdExtent: MKMapRect = {
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: 56.25, longitude: 2.8125))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: 45, longitude: 19.6875))
        return MKMapRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }()

    static let empty = RadarCoverage(domains: [:])

    init(domains: [String: Domain], confirmed: Bool = false) {
        self.domains = domains
        self.confirmed = confirmed
        absent = Self.recentNetworks.filter { domains[$0] == nil }
        let all = CGMutablePath()
        for code in RadarTimeline.europeanNetworks { if let domain = domains[code] { all.addPath(domain.exclusive) } }
        allNetworks = all
        allNetworksBounds = Self.mapRect(all.boundingBoxOfPath)
    }

    /// Reads the document (`GET /v3/radar/coverage`, which is `confirmed`, or
    /// the copy in the app).
    init?(json: Data, confirmed: Bool = false) {
        struct Document: Decodable {
            struct Domain: Decodable {
                let exclusive: [[[Double]]]
                let dwdHole: [[[Double]]]?
            }
            let crs: String
            let domains: [String: Domain]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let document = try? decoder.decode(Document.self, from: json), document.crs == "EPSG:3857" else { return nil }
        var domains: [String: Domain] = [:]
        for (code, domain) in document.domains {
            let exclusive = Self.path(domain.exclusive)
            domains[code] = Domain(exclusive: exclusive, exclusiveBounds: Self.mapRect(exclusive.boundingBoxOfPath),
                                   dwdHole: Self.path(domain.dwdHole ?? []))
        }
        self.init(domains: domains, confirmed: confirmed)
    }

    /// The copy of core's `spec/coverage.json` built into the app, for before
    /// the API has answered.
    static func bundled() -> RadarCoverage {
        guard let url = Bundle.main.url(forResource: "radar-coverage", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return .empty }
        return RadarCoverage(json: data) ?? .empty
    }

    /// Half the Web Mercator world's width, in metres.
    private static let halfWorld = 20037508.342789244

    private static func path(_ rings: [[[Double]]]) -> CGPath {
        let path = CGMutablePath()
        let scale = MKMapSize.world.width / (2 * halfWorld)
        for ring in rings where ring.count > 2 {
            let points = ring.compactMap { pair -> CGPoint? in
                guard pair.count >= 2 else { return nil }
                return CGPoint(x: (pair[0] + halfWorld) * scale, y: (halfWorld - pair[1]) * scale)
            }
            path.addLines(between: points)
            path.closeSubpath()
        }
        return path
    }

    private static func mapRect(_ rect: CGRect) -> MKMapRect {
        rect.isNull ? .null : MKMapRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// The network whose own ground `point` is on (core's `networkAt`), nil
    /// on DWD's or nobody's.
    func network(at point: MKMapPoint) -> String? {
        let p = CGPoint(x: point.x, y: point.y)
        return RadarTimeline.networks.first { code in
            guard let domain = domains[code], domain.exclusiveBounds.contains(point) else { return false }
            return domain.exclusive.contains(p, using: .evenOdd)
        }
    }

    /// Where a layer may draw at all, to skip tiles it would cut away.
    func bounds(of clip: RadarClip) -> MKMapRect {
        switch clip {
        case .dwd: return Self.dwdExtent
        case .exclusive(let code): return domains[code]?.exclusiveBounds ?? .null
        case .allNetworks: return allNetworksBounds
        case .whole: return Self.wholeExtent
        }
    }
}

/// Where the radars reach, as core cuts them out of its wash
/// (`radarCoverageInv`, `dwdCoverageInv` in `layers/extents.ts`), from
/// `radar-wash.json` (`scripts/radar-wash.py`).
struct RadarReach: @unchecked Sendable {
    /// The world with every network's reach cut out.
    let radar: CGPath
    /// The world with DWD's reach cut out: on forecast steps only DWD's WN
    /// and the nowcast domains forecast.
    let dwd: CGPath

    static let bundled: RadarReach? = {
        guard let url = Bundle.main.url(forResource: "radar-wash", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return RadarReach(json: data)
    }()

    init?(json: Data) {
        struct Document: Decodable {
            let crs: String
            let radar: [[[Double]]]
            let dwd: [[[Double]]]
        }
        guard let document = try? JSONDecoder().decode(Document.self, from: json), document.crs == "EPSG:3857" else { return nil }
        radar = Self.world(minus: document.radar)
        dwd = Self.world(minus: document.dwd)
    }

    private static let halfWorld = 20037508.342789244

    private static func world(minus rings: [[[Double]]]) -> CGPath {
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: MKMapSize.world.width, height: MKMapSize.world.height))
        let scale = MKMapSize.world.width / (2 * halfWorld)
        for ring in rings where ring.count > 2 {
            path.addLines(between: ring.map { CGPoint(x: ($0[0] + halfWorld) * scale, y: (halfWorld - $0[1]) * scale) })
            path.closeSubpath()
        }
        return path
    }
}
