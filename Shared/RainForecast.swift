import Foundation

/// The rain at the user's location, as the Live Activity shows it: one
/// reflectivity per time step, the bar chart under the web map in short.
///
/// This is the Live Activity's `ContentState`, so it is also what the backend
/// sends in `content-state` when it starts or updates the activity over APNs
/// Keep the field names stable: a push that no
/// longer decodes is dropped by iOS without a word. The payload is at most
/// 4 KB, and 49 steps take about 300 bytes.
///
/// No app dependencies here: `scripts/check.sh` compiles this file alone.
struct RainForecast: Codable, Hashable, Sendable {
    /// Unix seconds of `dbz[0]`.
    var start: Int
    /// Seconds between steps; 300 everywhere today.
    var interval: Int
    /// dBZ at the location per step, as `/v3/radar/timeseries` reports it.
    /// `nil` is a step with no data yet; 0 or less is dry.
    var dbz: [Double?]
    /// How many leading steps are observations. The rest are forecast, and
    /// "now" is the end of the last observed step.
    var observed: Int
    /// The dBZ the user asked to be alerted for (the Intensity Threshold
    /// setting). Rain starts at it, goes on down to `min(threshold, 14)` and
    /// ends at two steps in a row below `min(threshold, 10)`, as in the
    /// server's rain alerts.
    var threshold: Double
    /// The radar image to show, a PNG. The activity cannot download it itself:
    /// the app does whenever it runs, and the view shows the last one it saved.
    var radar: String?
    /// When the app last saved a radar image. Set only by the app; changing it
    /// is what makes iOS draw the activity again with the new image.
    var radarSaved: Int?
    /// What to say about this rain, worded by the backend: the Live Activity's
    /// pushes carry it. Shown as it comes, so new wording needs no app release;
    /// without it (an older backend) the app words the chart itself.
    var headline: Headline?
    /// The same for the widgets, keyed by when each applies (unix seconds, as
    /// a string): now and each later step as it becomes now.
    var headlines: [String: Headline]?
    /// The backend's words for each dBZ band, heaviest first.
    var words: [Word]?

    /// Text from the backend. `{at:name}` in it is a clock time and
    /// `{in:name}` a countdown, each `times[name]` in unix seconds: the device
    /// knows its time zone and clock, the backend does not.
    struct Headline: Codable, Hashable, Sendable {
        var title: String
        var detail: String?
        /// The words for the rain the title is about; nil when dry.
        var intensity: String?
        var times: [String: Int]?

        /// `template` with its times written out, as of `reference`: a clock
        /// time for `{at:name}`, "in 15 min" for `{in:name}`. Nil when it names
        /// a time it does not carry or a kind this app does not know.
        func plain(_ template: String, relativeTo reference: Date, locale: Locale = .current,
                   timeZone: TimeZone = .current) -> String? {
            var text = ""
            var rest = Substring(template)
            while let open = rest.firstIndex(of: "{") {
                guard let close = rest[open...].firstIndex(of: "}") else { return nil }
                let token = rest[rest.index(after: open)..<close].split(separator: ":", maxSplits: 1).map(String.init)
                guard token.count == 2, let seconds = times?[token[1]] else { return nil }
                let date = Date(timeIntervalSince1970: TimeInterval(seconds))
                switch token[0] {
                case "at":
                    var style = Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
                    style.timeZone = timeZone
                    text += String(rest[..<open]) + date.formatted(style)
                case "in":
                    // Whole minutes, as the Live Activity's countdown shows them.
                    let minutes = (date.timeIntervalSince(reference) / 60).rounded()
                    let formatter = RelativeDateTimeFormatter()
                    formatter.locale = locale
                    formatter.unitsStyle = .short
                    formatter.dateTimeStyle = .named
                    text += String(rest[..<open]) + formatter.localizedString(fromTimeInterval: max(minutes, 0) * 60)
                default:
                    return nil
                }
                rest = rest[rest.index(after: close)...]
            }
            return text + String(rest)
        }
    }

    /// What the rain alerts call a dBZ at or above `above`.
    struct Word: Codable, Hashable, Sendable {
        var above: Double
        var text: String
    }

    /// Rain that has started is rain down to `min(threshold, rainDBZ)`: the
    /// rain alerts' floor.
    static let rainDBZ = 14.0
    /// Below `min(threshold, dryDBZ)` a step is dry enough to end a rain:
    /// mist, about half drizzle's rain rate. Drizzle hovers either side of
    /// `rainDBZ`, and two bars at 13 among unbroken bars are not the end of
    /// it. A step between the two keeps the rain going and is not rain in it.
    static let dryDBZ = 10.0
    /// Steps in a row below `dryDBZ` that end a spell: one dry step inside a
    /// shower is a gap in one pixel's forecast; two end it.
    static let dryStepsToEnd = 2
    /// The Intensity Threshold setting's values, in dBZ (drizzle to heavy rain).
    static let thresholds: [Double] = [14, 20, 26, 36, 41]

    var nowIndex: Int { max(min(observed, dbz.count) - 1, 0) }
    var now: Date { date(at: observed > 0 ? observed : 0) }

    func date(at index: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(start + index * interval))
    }

    /// The step's reflectivity, 0 when dry or unknown.
    func value(at index: Int) -> Double {
        guard dbz.indices.contains(index), let value = dbz[index], value.isFinite else { return 0 }
        return max(value, 0)
    }

    /// Radar this old no longer says that a place stays dry: new rain may have formed since.
    static let dryExpiry: TimeInterval = 3600

    /// One past the last step with a value.
    var endIndex: Int { (dbz.lastIndex { $0 != nil } ?? -1) + 1 }

    /// The forecast up to its last value, for where missing radar must not read
    /// as dry: the backend fills the chart past its horizon with empty steps.
    /// Nil with no forecast, with a value missing between now and that end, or
    /// from radar older than `dryExpiry` at `date`.
    func known(at date: Date = Date()) -> RainForecast? {
        var known = self
        known.dbz = Array(dbz.prefix(endIndex))
        guard date < now.addingTimeInterval(Self.dryExpiry), observed > 0, observed < known.dbz.count,
              known.dbz[nowIndex...].allSatisfy({ $0?.isFinite == true }) else { return nil }
        return known
    }

    enum Phase: Equatable {
        /// Rain at or above the threshold arrives at `arrival`.
        case approaching(arrival: Date, end: Date?)
        /// It is raining now; `end` is nil when the forecast runs out first.
        case raining(end: Date?)
        /// Nothing ahead: the activity should end.
        case dry
    }

    var phase: Phase {
        guard let spell else { return .dry }
        let end = spell.end.map(date(at:))
        return spell.raining ? .raining(end: end) : .approaching(arrival: date(at: spell.arrival), end: end)
    }

    /// The rain `phase` is about: the one falling now, or else the next at or
    /// above the threshold. It runs from `arrival` (now while it rains) up to
    /// `end`, the step after its last at drizzle, or to the end of the forecast
    /// when `end` is nil.
    private var spell: (raining: Bool, arrival: Int, end: Int?)? {
        let endBelow = min(threshold, Self.rainDBZ)
        let from = nowIndex
        guard from < dbz.count else { return nil }
        let raining = value(at: from) >= endBelow && (value(at: from) >= threshold || spellBegan(before: from))
        let arrival = raining ? from : (from..<dbz.count).first { value(at: $0) >= threshold }
        guard let arrival else { return nil }
        let dryBelow = min(threshold, Self.dryDBZ)
        var lastWet = arrival, dry = 0
        for index in arrival..<dbz.count {
            if value(at: index) >= endBelow { lastWet = index }
            dry = value(at: index) < dryBelow ? dry + 1 : 0
            if dry == Self.dryStepsToEnd { return (raining, arrival, lastWet + 1) }
        }
        // Mist between bars keeps a rain going; mist to the chart's end does not.
        let ended = dbz.count - 1 - lastWet >= Self.dryStepsToEnd
        return (raining, arrival, ended ? lastWet + 1 : nil)
    }

    /// The backend's headline for now: the one for this step, else the pushed one.
    var currentHeadline: Headline? {
        headlines?[String(start + observed * interval)] ?? headline
    }

    /// The headline as text that keeps, for the list of past alerts: `{at:name}`
    /// as a clock time and `{in:name}` counted from `reference`, when it came.
    /// Nil without a headline, or where `Headline.plain` cannot fill it in.
    func alertText(at reference: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> (title: String, body: String)? {
        guard let headline = currentHeadline,
              let title = headline.plain(headline.title, relativeTo: reference, locale: locale, timeZone: timeZone) else { return nil }
        let body = headline.detail.flatMap { headline.plain($0, relativeTo: reference, locale: locale, timeZone: timeZone) } ?? ""
        return (title, body)
    }

    /// The backend's words for `dbz`, if it sent any.
    func word(dbz: Double) -> String? {
        words?.first { dbz >= $0.above }?.text
    }

    /// The rain the headline names: now while it rains, else as it arrives.
    var headlineDBZ: Double {
        spell.map { value(at: $0.arrival) } ?? 0
    }

    /// The heaviest step of that rain and when it falls: the first, if
    /// several are as heavy.
    var spellPeak: (dbz: Double, at: Date)? {
        guard let spell else { return nil }
        let steps = spell.arrival..<(spell.end ?? dbz.count)
        guard let top = steps.max(by: { value(at: $0) < value(at: $1) }) else { return nil }
        return (value(at: top), date(at: top))
    }

    /// Whether an observed spell that reached the threshold is still going
    /// at `index`: light rain after heavy rain is still the same rain.
    private func spellBegan(before index: Int) -> Bool {
        var dry = 0
        for step in stride(from: index, through: 0, by: -1) {
            if value(at: step) >= threshold { return true }
            dry = value(at: step) < min(threshold, Self.dryDBZ) ? dry + 1 : 0
            if dry == Self.dryStepsToEnd { return false }
        }
        return false
    }

    /// The heaviest step from now on.
    var peak: Double {
        (nowIndex..<max(dbz.count, nowIndex)).map(value(at:)).max() ?? 0
    }

    /// Where the rain alerts' words start, in dBZ: drizzle, light rain, rain,
    /// intense rain, heavy rain, extreme rain, hail. Finer than the
    /// Intensity Threshold's steps, which stop at heavy rain.
    static let bands: [Double] = [14, 20, 25, 35, 40, 47, hailDBZ]
    /// Where the words and the backend's hail alert start calling it hail.
    static let hailDBZ = 55.0

    /// Index into `bands` for a reflectivity: the highest it is at or above,
    /// drizzle for anything less.
    static func band(dbz: Double) -> Int {
        bands.lastIndex { dbz >= $0 } ?? 0
    }

    /// The forecast from `/v3/radar/timeseries`: `frames` keyed by unix
    /// seconds, each with `dbz` and `source` ("observation" or a forecast).
    static func fromTimeseries(_ data: Data, threshold: Double) -> RainForecast? {
        struct Response: Decodable {
            struct Frame: Decodable {
                let dbz: Double?
                let source: String?
            }
            let frames: [String: Frame?]
            let headlines: [String: Headline]?
            let words: [Word]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let steps = response.frames.compactMap { key, frame in Int(key).map { ($0, frame) } }.sorted { $0.0 < $1.0 }
        guard steps.count >= 2 else { return nil }
        let interval = steps[1].0 - steps[0].0
        guard interval > 0, zip(steps, steps.dropFirst()).allSatisfy({ $1.0 - $0.0 == interval }) else { return nil }
        let observed = (steps.lastIndex { $0.1?.source == "observation" } ?? -1) + 1
        return RainForecast(start: steps[0].0, interval: interval,
                            dbz: steps.map { $0.1?.dbz.map { ($0 * 2).rounded() / 2 } },
                            observed: observed, threshold: threshold,
                            headlines: response.headlines, words: response.words)
    }

    /// The same forecast without past steps older than `past` steps before now,
    /// the part of the chart the activity has room for.
    func trimmed(past: Int) -> RainForecast {
        let drop = max(observed - 1 - past, 0)
        guard drop > 0 else { return self }
        var trimmed = self
        trimmed.start += drop * interval
        trimmed.dbz = Array(dbz.dropFirst(drop))
        trimmed.observed -= drop
        return trimmed
    }
}

/// The web map's palettes, the same lookup as core's `dbz2color`.
enum RadarPalette {
    /// RGB, 0-1, of a reflectivity; nil below the palette's first entry.
    static func colour(dbz: Double, palette: String) -> (red: Double, green: Double, blue: Double)? {
        guard let table = ColormapTables.tables[palette] ?? ColormapTables.tables["classic"] else { return nil }
        let index = Int(((dbz + 32.5) * 2).rounded(.toNearestOrAwayFromZero))
        guard index >= table.leftPad, !table.rgba.isEmpty else { return nil }
        let packed = table.rgba[min(index - table.leftPad, table.rgba.count - 1)]
        return (Double(packed >> 24) / 255, Double((packed >> 16) & 0xFF) / 255, Double((packed >> 8) & 0xFF) / 255)
    }
}
