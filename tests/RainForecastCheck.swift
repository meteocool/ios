import Foundation

/// Checks the Live Activity's reading of the bar chart: decoding
/// `/v3/radar/timeseries` and the backend's `content-state`, and when rain
/// starts and ends (the rain alerts' rule: from the threshold, until two steps in a row
/// below min(threshold, 10 dBZ), and then after its last step at min(threshold, 14 dBZ)).
@main
struct RainForecastCheck {
    static func forecast(_ dbz: [Double?], observed: Int, threshold: Double = 20) -> RainForecast {
        RainForecast(start: 1_000_000_200, interval: 300, dbz: dbz, observed: observed, threshold: threshold)
    }

    static func main() {
        // A past alert's words from the headline: a clock time and a
        // countdown from when it came, which stay as they were.
        let berlin = TimeZone(identifier: "Europe/Berlin")!, english = Locale(identifier: "en_GB")
        let came = Date(timeIntervalSince1970: 1_000_000_200)
        var headed = forecast([0, 30], observed: 1)
        headed.headline = .init(title: "Heavy rain {in:arrival}", detail: "Until {at:end}",
                                times: ["arrival": 1_000_000_200 + 15 * 60 + 20, "end": 1_000_003_800])
        let words = headed.alertText(at: came, locale: english, timeZone: berlin)
        precondition(words?.title == "Heavy rain in 15 min" && words?.body == "Until 4:50", "\(String(describing: words))")
        headed.headline?.times?["arrival"] = 1_000_000_100
        precondition(headed.alertText(at: came, locale: english, timeZone: berlin)?.title == "Heavy rain now",
                     "\(String(describing: headed.alertText(at: came, locale: english, timeZone: berlin)))")
        headed.headline?.title = "Rain {in:unknown}"
        precondition(headed.alertText(at: came) == nil, "a time it does not carry")
        precondition(forecast([0], observed: 1).alertText(at: came) == nil, "no headline, no words")

        // Dry ahead.
        precondition(forecast([0, 0, 5, 0, 0, nil], observed: 2).phase == .dry)
        // Arrives two steps after now, lasts three steps.
        let approaching = forecast([0, 0, 10, 25, 30, 22, 8, 3, 0], observed: 2)
        precondition(approaching.phase == .approaching(arrival: approaching.date(at: 3), end: approaching.date(at: 6)),
                     "\(approaching.phase)")
        // Raining now above the threshold, without an end in the forecast.
        let raining = forecast([0, 30, 35, 28, 26], observed: 2)
        precondition(raining.phase == .raining(end: nil), "\(raining.phase)")
        // Light rain after heavy rain is still the same spell, and one dry
        // step in the middle does not end it.
        let tail = forecast([40, 16, 15, 3, 15, 2, 1, 0], observed: 3)
        precondition(tail.phase == .raining(end: tail.date(at: 5)), "\(tail.phase)")
        // The headline names the rain now; the downpour in an hour is its peak.
        let downpour = forecast([0, 28, 28, 30, 33, 45, 38, 20, 0, 0], observed: 2)
        precondition(downpour.headlineDBZ == 28 && downpour.spellPeak?.dbz == 45 && downpour.spellPeak?.at == downpour.date(at: 5))
        precondition(approaching.headlineDBZ == 25 && approaching.spellPeak?.dbz == 30)
        // Drizzle hovering at the 14 dBZ floor, dipping to 13 and 10 between
        // bars (a point on staging, 21 Oct 2026), is one rain to its last bar
        // at drizzle.
        let hovering: [Double?] = [0, 0, 14, 16, 16, 13, 13, 14, 13, 14, 10, 10, 10, 12, 12, 14, 15, 14, 0, 0]
        let coming = forecast(hovering, observed: 2, threshold: 14)
        precondition(coming.phase == .approaching(arrival: coming.date(at: 2), end: coming.date(at: 18)), "\(coming.phase)")
        precondition(coming.date(at: 18).timeIntervalSince(coming.date(at: 2)) == 80 * 60)
        precondition(coming.spellPeak?.dbz == 16 && coming.spellPeak?.at == coming.date(at: 3))
        let falling = forecast(hovering, observed: 8, threshold: 14)
        precondition(falling.phase == .raining(end: falling.date(at: 18)), "\(falling.phase)")
        // Two steps of mist still end it.
        let gap = forecast([0, 0, 14, 16, 16, 8, 5, 14, 16, 0, 0], observed: 2, threshold: 14)
        precondition(gap.phase == .approaching(arrival: gap.date(at: 2), end: gap.date(at: 5)), "\(gap.phase)")
        // Drizzle fading into mist to the chart's end ends where the drizzle does.
        let fading = forecast([0, 16, 16, 12, 12, 12], observed: 1, threshold: 14)
        precondition(fading.phase == .approaching(arrival: fading.date(at: 1), end: fading.date(at: 3)), "\(fading.phase)")
        // Light rain that never reached the threshold is not rain to the user.
        precondition(forecast([16, 16, 16, 16], observed: 2).phase == .dry)
        // Trimming keeps the latest observation and moves the start.
        let trimmed = forecast(Array(repeating: 0, count: 49), observed: 25).trimmed(past: 6)
        precondition(trimmed.observed == 7 && trimmed.dbz.count == 31 && trimmed.start == 1_000_000_200 + 18 * 300)
        precondition(RainForecast.band(dbz: 3) == 0 && RainForecast.band(dbz: 14) == 0 && RainForecast.band(dbz: 19.5) == 0 && RainForecast.band(dbz: 20) == 1 && RainForecast.band(dbz: 24.5) == 1 && RainForecast.band(dbz: 25) == 2 && RainForecast.band(dbz: 27) == 2 && RainForecast.band(dbz: 34.5) == 2 && RainForecast.band(dbz: 35) == 3 && RainForecast.band(dbz: 39.5) == 3 && RainForecast.band(dbz: 40) == 4 && RainForecast.band(dbz: 41) == 4 && RainForecast.band(dbz: 46.5) == 4 && RainForecast.band(dbz: 47) == 5 && RainForecast.band(dbz: 54.5) == 5 && RainForecast.band(dbz: 55) == 6 && RainForecast.band(dbz: 60) == 6)
        var worded = forecast([0, 20], observed: 1)
        worded.words = [
            .init(above: 65.0, text: "Large hail"),
            .init(above: 55.0, text: "Small hail"),
            .init(above: 25.0, text: "Rain"),
            .init(above: 20.0, text: "Light rain"),
            .init(above: 14.0, text: "Drizzle"),
            .init(above: 0.0, text: "Mist"),
            .init(above: -10.0, text: "Light mist"),
        ]
        precondition(worded.word(dbz: -10.5) == nil && worded.word(dbz: -10.0) == "Light mist" && worded.word(dbz: 0.0) == "Mist" && worded.word(dbz: 14.0) == "Drizzle" && worded.word(dbz: 20.0) == "Light rain" && worded.word(dbz: 25.0) == "Rain" && worded.word(dbz: 55.0) == "Small hail" && worded.word(dbz: 65.0) == "Large hail")
        precondition(RadarPalette.colour(dbz: 0, palette: "classic") != nil && RadarPalette.colour(dbz: -20, palette: "classic") == nil)

        // The API's shape: unix-second keys, nulls for unpublished steps,
        // dry steps at the scale floor.
        let timeseries = """
        {"server_time": 1000001000, "frames": {
          "1000000200": {"dbz": -32.5, "source": "observation", "tile_id": "x", "processed_time": 1, "filename": "a"},
          "1000000500": {"dbz": 21.26, "source": "observation", "tile_id": "x", "processed_time": 1, "filename": "a"},
          "1000000800": {"dbz": 33.0, "source": "nowcast_phys", "tile_id": "x", "processed_time": 1, "filename": "a"},
          "1000001100": null}}
        """
        guard let decoded = RainForecast.fromTimeseries(Data(timeseries.utf8), threshold: 20) else { preconditionFailure("timeseries") }
        precondition(decoded.start == 1_000_000_200 && decoded.interval == 300 && decoded.observed == 2)
        precondition(decoded.dbz == [-32.5, 21.5, 33, nil] && decoded.value(at: 0) == 0)
        precondition(decoded.phase == .raining(end: nil))
        precondition(RainForecast.fromTimeseries(Data("{\"frames\": {}}".utf8), threshold: 20) == nil)

        // What the backend sends as `content-state`: optional fields left out.
        let pushed = #"{"start": 1000000200, "interval": 300, "dbz": [0, null, 30.5], "observed": 1, "threshold": 26, "radar": "https://api-next.meteocool.com/v3/preview/og.png?latLonZ=48.1,11.6,9.5&aspectRatio=square&logo=false"}"#
        guard let state = try? JSONDecoder().decode(RainForecast.self, from: Data(pushed.utf8)) else { preconditionFailure("content-state") }
        precondition(state.dbz == [0, nil, 30.5] && state.radarSaved == nil && state.phase == .approaching(arrival: state.date(at: 2), end: nil))
        print("Live Activity forecast checks passed")
    }
}
