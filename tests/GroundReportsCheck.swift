import Foundation

// Checks ReportRules: the request (the position in the body alone, the token
// in its header alone), the comparison and what else can come back, the
// areas and how they age; and that every language has the strings. Compiled
// with ReportRules.swift alone.

@inline(__always) func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        FileHandle.standardError.write("GroundReportsCheck line \(line): \(message)\n".data(using: .utf8)!)
        exit(1)
    }
}

@main
enum GroundReportsCheck {
    typealias Rules = ReportRules

    static func main() {
        // Sending.
        let api = URL(string: "https://api.example/")!
        let place = Rules.Place(latitude: 48.137154, longitude: 11.576124, accuracy: 12.5)
        func request(_ report: Rules.Report, _ place: Rules.Place = place) -> URLRequest? {
            Rules.request(api: api, token: "secret", report: report, place: place, language: "de")
        }
        let hail = request(Rules.Report(falling: .hail, hailMm: 20))!
        check(hail.httpMethod == "POST" && hail.url?.absoluteString == "https://api.example/v4/ground-reports", "the route, and nothing else in the URL")
        check(hail.value(forHTTPHeaderField: "X-Push-Token") == "secret", "the token in its header")
        check(hail.value(forHTTPHeaderField: "Content-Type") == "application/json", "JSON")
        let body = try! JSONSerialization.jsonObject(with: hail.httpBody!) as! [String: Any]
        check(Set(body.keys) == ["lat", "lon", "accuracy", "falling", "hail_mm", "lang"], "the fields the API takes, and no other")
        check(body["lat"] as? Double == 48.137154 && body["lon"] as? Double == 11.576124 && body["accuracy"] as? Double == 12.5, "the position")
        check(body["falling"] as? String == "hail" && body["hail_mm"] as? Int == 20 && body["lang"] as? String == "de", "the answer")
        check(!String(data: hail.httpBody!, encoding: .utf8)!.contains("secret"), "no token in the body")
        for (name, value) in hail.allHTTPHeaderFields ?? [:] {
            check(!value.contains("48.1") && !value.contains("11.5"), "no position in \(name)")
        }
        let rain = try! JSONSerialization.jsonObject(with: request(Rules.Report(falling: .rain))!.httpBody!) as! [String: Any]
        check(rain["hail_mm"] == nil, "no size without hail")
        check(request(Rules.Report(falling: .hail)) == nil, "hail needs a size")
        check(request(Rules.Report(falling: .rain, hailMm: 20)) == nil, "and only hail has one")
        check(request(Rules.Report(falling: .rain), Rules.Place(latitude: .nan, longitude: 11, accuracy: 5)) == nil, "no number, no report")

        // What comes back.
        func outcome(_ status: Int, _ json: String = "", retry: String? = nil) -> Rules.Outcome {
            Rules.outcome(status: status, retryAfter: retry, data: json.data(using: .utf8)!)
        }
        let answer = #"{"verdict": "radar_wetter", "radar": {"dbz": 23.4, "text": "Light rain", "kind": "rain", "measured_at": 1798106400}}"#
        guard case .compared(let comparison) = outcome(200, answer) else { return check(false, "an answer decodes") }
        check(comparison.verdict == .radarWetter, "the verdict")
        check(comparison.radar == Rules.Reading(dbz: 23.4, text: "Light rain", kind: "rain", measuredAt: 1_798_106_400), "the reading")
        check(outcome(200, #"{"verdict": "no_reading", "radar": null}"#) == .compared(Rules.Comparison(verdict: .noReading, radar: nil)), "no reading")
        check(outcome(200, #"{"verdict": "undecided", "radar": null, "more": 1}"#) == .compared(Rules.Comparison(verdict: .noReading, radar: nil)),
              "a verdict of a later version reads as none")
        check(outcome(200, "<html>") == .failed, "a captive portal's page is no answer")
        check(outcome(401) == .refused && outcome(422) == .failed && outcome(503) == .failed && outcome(404) == .failed, "refused and failed")
        check(outcome(429, retry: "290") == .limited(290) && outcome(429) == .limited(nil), "too many, with and without a wait")
        check(outcome(429, retry: "Wed, 21 Oct") == .limited(nil) && outcome(429, retry: "-5") == .limited(nil) && outcome(429, retry: "nan") == .limited(nil),
              "a wait that is no number of seconds is none")
        check(Rules.minutes(1) == 1 && Rules.minutes(60) == 1 && Rules.minutes(61) == 2 && Rules.minutes(1e300) == 1440, "never less than the wait")

        // Whether the radar's words say what falls.
        func reading(_ dbz: Double, _ kind: String?) -> Rules.Reading { Rules.Reading(dbz: dbz, text: "", kind: kind, measuredAt: 0) }
        check(reading(30, nil).wordsSuffice && reading(30, "snow").wordsSuffice && !reading(30, "hail").wordsSuffice, "words for rain and snow alone")
        for verdict in Rules.Verdict.allCases {
            check(Rules.Comparison(verdict: verdict, radar: reading(30, nil)).figureAlone == (verdict == .strengthOnly),
                  "no rain in words beside a snow or hail it cannot tell apart")
        }
        check(reading(3, "hail").wordsSuffice && !reading(3, "hail").seen && reading(7, nil).seen, "under 7 dBZ is nothing")

        // Others' areas.
        let now = 1_798_106_400
        let areas = """
        {"areas": [
          {"south": 48.1, "west": 11.5, "north": 48.2, "east": 11.6, "newest_at": \(now - 600),
           "answers": [{"falling": "hail", "reports": 3, "hail_mm": 20}, {"falling": "rain", "reports": 2, "hail_mm": null}]},
          {"south": 48.0, "west": 11.4, "north": 48.4, "east": 11.8, "newest_at": \(now - 3600),
           "answers": [{"falling": "frogs", "reports": 9, "hail_mm": null}, {"falling": "nothing", "reports": 2, "hail_mm": null}]},
          {"south": 50.0, "west": 8.0, "north": 50.1, "east": 8.1, "newest_at": \(now), "answers": [{"falling": "frogs", "reports": 9, "hail_mm": null}]},
          {"south": 50.1, "west": 8.0, "north": 50.0, "east": 8.1, "newest_at": \(now), "answers": [{"falling": "rain", "reports": 3, "hail_mm": null}]}
        ]}
        """
        guard let decoded = Rules.areas(areas.data(using: .utf8)!) else { return check(false, "the areas decode") }
        check(decoded.count == 2, "an area with nothing known in it, or no extent, is left out")
        check(decoded[0].answers == [Rules.Said(falling: .hail, reports: 3, hailMm: 20), Rules.Said(falling: .rain, reports: 2, hailMm: nil)], "in the API's order")
        check(decoded[1].answers == [Rules.Said(falling: .nothing, reports: 2, hailMm: nil)], "an unknown answer is left out")
        check(abs(decoded[0].latitude - 48.15) < 1e-9 && abs(decoded[0].longitude - 11.55) < 1e-9, "the middle")
        check(decoded[0].id != decoded[1].id, "an area inside another is its own")
        check(Rules.current(decoded, now: now).map(\.id) == [decoded[0].id], "an hour, and not a second more")
        check(Rules.current(decoded, now: now + 3000).isEmpty, "they age out with no answer")
        check(Rules.areas(#"{"areas": []}"#.data(using: .utf8)!) == [], "none")
        check(Rules.areas("nope".data(using: .utf8)!) == nil, "no answer is not none")

        // Every language words it. Run from the repository's root, as scripts/check.sh does.
        func words(_ language: String) -> [String: String] {
            NSDictionary(contentsOfFile: "meteocool/\(language).lproj/Localizable.strings") as? [String: String] ?? [:]
        }
        let prefix = "native_map_report_"
        let english = words("en").filter { $0.key.hasPrefix(prefix) }
        for verdict in Rules.Verdict.allCases { check(english[prefix + verdict.rawValue] != nil, "a sentence for \(verdict.rawValue)") }
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: "meteocool"))?.filter { $0.hasSuffix(".lproj") && $0 != "Base.lproj" } ?? []
        check(folders.count >= 10, "the languages are found")
        for language in folders.map({ $0.replacingOccurrences(of: ".lproj", with: "") }) {
            let own = words(language)
            for (key, text) in english {
                guard let translated = own[key] else { return check(false, "\(language) lacks \(key)") }
                check(["%@", "%ld"].allSatisfy { text.contains($0) == translated.contains($0) }, "\(language)'s \(key) keeps its placeholders")
            }
        }

        print("GroundReportsCheck passed")
    }
}
