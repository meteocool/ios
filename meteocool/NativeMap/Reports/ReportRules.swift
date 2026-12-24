//
//  ReportRules.swift
//  meteocool
//
//  Ground reports: what someone says is falling where they are, the radar's
//  own reading beside it, and the areas others reported from. The requests,
//  the answers and what counts as current; native only. No app dependencies
//  here: `scripts/check.sh` compiles this file alone.
//

import Foundation

enum ReportRules {
    /// The route, under the API's root: `POST` sends a report, `GET` reads the areas.
    static let path = "v4/ground-reports"
    /// The push token travels in a header, never in the URL, which proxies log.
    static let tokenHeader = "X-Push-Token"

    enum Falling: String, CaseIterable, Decodable {
        case nothing, drizzle, rain, hail, snow
    }

    /// The largest hailstones' diameters a report can give, in millimetres:
    /// the first stands for anything under a centimetre, the last for that or more.
    static let hailSizes = [5, 10, 20, 30, 40, 50]

    /// What the person said. A size goes with hail, and only with hail.
    struct Report: Equatable {
        let falling: Falling
        var hailMm: Int? = nil

        var isWhole: Bool { (falling == .hail) == (hailMm != nil) }
    }

    /// Where the person is, for the one request.
    struct Place: Equatable {
        let latitude: Double
        let longitude: Double
        /// How far off it may be, in metres.
        let accuracy: Double
    }

    /// A position further off than this may be under another shower: it is not sent.
    static let leastAccuracy = 1000.0
    /// A fix up to this old is where the person is now.
    static let freshFix: TimeInterval = 30
    /// The oldest one used, when no newer comes in time.
    static let oldestFix: TimeInterval = 120

    // MARK: Sending

    static func request(api: URL, token: String, report: Report, place: Place, language: String) -> URLRequest? {
        var body: [String: Any] = ["lat": place.latitude, "lon": place.longitude, "accuracy": place.accuracy,
                                   "falling": report.falling.rawValue, "lang": language]
        if let size = report.hailMm { body["hail_mm"] = size }
        guard report.isWhole, JSONSerialization.isValidJSONObject(body),
              let json = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: api.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = json
        request.setValue(token, forHTTPHeaderField: tokenHeader)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// How the radar's reading and the report stand to each other. One this
    /// version does not know reads as no reading.
    enum Verdict: String, CaseIterable, Decodable {
        case agrees, radarWetter = "radar_wetter", radarDrier = "radar_drier", radarNearby = "radar_nearby"
        case otherKind = "other_kind", strengthOnly = "strength_only", noReading = "no_reading"

        init(from decoder: Decoder) throws {
            self = Verdict(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .noReading
        }
    }

    struct Reading: Decodable, Equatable {
        let dbz: Double
        /// The strength in words, in the language asked for.
        let text: String
        /// What the radar network says is falling; nil where it measures the strength alone.
        let kind: String?
        /// Unix seconds of the scan.
        let measuredAt: Int

        /// Whether the radar sees anything there.
        var seen: Bool { dbz >= ReportRules.seesDBZ }
        /// Whether `text` says what falls as well as `kind` does: it words
        /// rain and snow, and an echo of no known kind.
        var wordsSuffice: Bool { !seen || kind == nil || kind == "rain" || kind == "snow" }
    }

    /// The weakest echo the radar's words call anything.
    static let seesDBZ = 7.0

    struct Comparison: Decodable, Equatable {
        let verdict: Verdict
        let radar: Reading?

        /// The words for a strength alone name rain, which is what such a
        /// radar cannot tell: beside snow or hail the figure stands by itself.
        var figureAlone: Bool { verdict == .strengthOnly }
    }

    /// What came of sending one.
    enum Outcome: Equatable {
        case compared(Comparison)
        /// Too many reports; the seconds to wait, where the server says.
        case limited(TimeInterval?)
        /// The phone's token was not accepted.
        case refused
        case failed
    }

    static func outcome(status: Int, retryAfter: String?, data: Data) -> Outcome {
        switch status {
        case 200 ..< 300:
            guard let comparison = decode(Comparison.self, data) else { return .failed }
            return .compared(comparison)
        case 401: return .refused
        case 429: return .limited(retryAfter.flatMap(TimeInterval.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        default: return .failed
        }
    }

    /// Whole minutes to wait, at least one: never said shorter than it is.
    static func minutes(_ seconds: TimeInterval) -> Int { max(1, Int((min(seconds, 86_400) / 60).rounded(.up))) }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }

    // MARK: Others' reports

    /// What several phones in an area said was falling.
    struct Said: Equatable {
        let falling: Falling
        let reports: Int
        let hailMm: Int?
    }

    /// An area people reported from, by its edges in degrees. Where in it
    /// anyone was is not known: it is drawn as an area, never as a point.
    struct Area: Equatable {
        let south: Double
        let west: Double
        let north: Double
        let east: Double
        /// Unix seconds of its newest report, to five minutes.
        let newestAt: Int
        /// The commonest first, never empty.
        let answers: [Said]

        /// Its place alone: the same area after another report.
        var id: String { String(format: "%.1f,%.1f,%.1f", locale: Locale(identifier: "en_US_POSIX"), south, west, north - south) }
        var latitude: Double { (south + north) / 2 }
        var longitude: Double { (west + east) / 2 }
    }

    /// How long a report is shown.
    static let shownFor = 3600
    /// The areas are asked for again on the first of the map's ticks past this.
    static let refresh: TimeInterval = 45
    /// Under this zoom a small area is too narrow for its symbol.
    static let symbolZoom = 8.3

    private struct Wire: Decodable {
        struct Said: Decodable {
            let falling: String
            let reports: Int
            let hailMm: Int?
        }

        struct Area: Decodable {
            let south, west, north, east: Double
            let newestAt: Int
            let answers: [Said]
        }

        let areas: [Area]
    }

    /// The areas, or nil for an answer that does not decode. What this version
    /// does not know the word for is left out, and an area with nothing else in it.
    static func areas(_ data: Data) -> [Area]? {
        decode(Wire.self, data)?.areas.compactMap { area in
            let answers = area.answers.compactMap { said in
                Falling(rawValue: said.falling).map { Said(falling: $0, reports: said.reports, hailMm: said.hailMm) }
            }
            guard !answers.isEmpty, area.south < area.north, area.west < area.east else { return nil }
            return Area(south: area.south, west: area.west, north: area.north, east: area.east, newestAt: area.newestAt, answers: answers)
        }
    }

    /// Those of the last hour: they age out though nothing new could be fetched.
    static func current(_ areas: [Area], now: Int) -> [Area] {
        areas.filter { now - $0.newestAt < shownFor }
    }
}
