//
//  StationRules.swift
//  meteocool
//
//  What the weather stations over the radar map decide, apart from drawing
//  them (core's `lib/stations.ts`, `lib/windBarb.ts`, `lib/stationHistory.ts`):
//  which parameter a choice asks for, which time to ask about, what a value
//  reads as, which stations are left when they crowd, a wind barb's shape,
//  and what a station's history shows.
//
//  No app dependencies here: `scripts/check.sh` compiles this file alone.
//

import Foundation

/// One station as `/stations/observations` answers it: where it is, who it
/// is, and the numbers it reported. Not every network gives its stations a
/// state or a height.
struct ObservedStation: Equatable, Sendable {
    let id: String
    let lat: Double
    let lon: Double
    let name: String
    var state: String?
    /// ISO 3166-1 alpha-2.
    var country: String?
    var elevationM: Double?
    /// Who publishes its values.
    var source: String?
    let observedAt: String
    /// Every number it reported, by the service's own name (`temperature_c`, …).
    let values: [String: Double]

    /// A JSON number, not a boolean: an `NSNumber` holding 0 or 1 passes for
    /// `Bool`, and 0 mm or 0° are readings.
    static func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// The stations of an answer; nil for anything that is not one.
    static func decode(_ data: Data) -> [ObservedStation]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]] else { return nil }
        return features.compactMap { feature in
            guard let geometry = feature["geometry"] as? [String: Any],
                  let coordinates = geometry["coordinates"] as? [Double], coordinates.count >= 2,
                  let properties = feature["properties"] as? [String: Any],
                  let station = properties["station"] as? String ?? feature["id"] as? String,
                  let observedAt = properties["observed_at"] as? String else { return nil }
            var values: [String: Double] = [:]
            for (key, value) in properties {
                if let number = ObservedStation.number(value) { values[key] = number }
            }
            values["elevation_m"] = nil
            func text(_ key: String) -> String? { (properties[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            return ObservedStation(id: station, lat: coordinates[1], lon: coordinates[0], name: properties["name"] as? String ?? station,
                                   state: text("state"), country: text("country"),
                                   elevationM: properties["elevation_m"].flatMap(ObservedStation.number), source: text("source"),
                                   observedAt: observedAt, values: values)
        }
    }
}

/// The one parameter the map shows at a time.
enum StationChoice: String, CaseIterable, Sendable {
    case wind, gusts, temperature, precipitation, humidity, pressure
}

enum StationRules {
    static let defaultChoice = StationChoice.wind
    /// How often the stations are asked for again: DWD publishes every ten minutes.
    static let refreshSeconds: TimeInterval = 5 * 60
    /// How old a value may be and still be drawn: DWD publishes 20 to 60
    /// minutes after its ten minutes end, a series at a time.
    static let maxAgeMinutes = 90
    /// How long the timeline rests on a frame before the stations for it are asked for.
    static let scrubDebounce: TimeInterval = 0.4

    /// What a choice asks for, and nothing else. A station that reports by
    /// the hour has its gusts and its rain over the hour, and no direction
    /// for a gust: those are asked for too, and stand in where a station has
    /// no ten minutes' (`wind`, `rain`).
    static func parameters(_ choice: StationChoice) -> [String] {
        switch choice {
        case .wind: return ["wind_speed_m_s", "wind_direction_deg"]
        case .gusts: return ["gust_m_s", "gust_direction_deg", "gust_1h_m_s", "wind_direction_deg"]
        case .temperature: return ["temperature_c"]
        case .precipitation: return ["precipitation_mm", "precipitation_1h_mm"]
        case .humidity: return ["humidity_pct"]
        case .pressure: return ["pressure_msl_hpa"]
        }
    }

    /// A stored choice, or the default for anything that is not one.
    static func parseChoice(_ value: String?) -> StationChoice {
        value.flatMap(StationChoice.init(rawValue:)) ?? defaultChoice
    }

    /// Whether a choice is drawn as wind barbs rather than a number.
    static func isWind(_ choice: StationChoice) -> Bool { choice == .wind || choice == .gusts }

    /// Greyed: the timeline is on a forecast frame, which no station has
    /// measured. Zero is a timeline with no grid yet.
    static func stale(shown: Int, newest: Int) -> Bool {
        shown > 0 && newest > 0 && shown > newest
    }

    /// The time to ask about, or nil for the newest: an observed frame in
    /// the past is the stations from then; live and forecast, the newest.
    static func at(shown: Int, newest: Int) -> Int? {
        if shown <= 0 || newest <= 0 || shown >= newest { return nil }
        return shown
    }

    /// A station's wind for a barb, in knots and the direction it comes
    /// from, or nil when it reported none. A gust is the ten minutes' where
    /// the station has one, else the hour's; and where no direction came
    /// with it, it is drawn from where the wind blows, which is where its
    /// gusts come from near enough.
    static func wind(_ choice: StationChoice, _ station: ObservedStation) -> (knots: Double, fromDeg: Double)? {
        let values = station.values
        let speed = choice == .gusts ? values["gust_m_s"] ?? values["gust_1h_m_s"] : values["wind_speed_m_s"]
        let from = choice == .gusts ? values["gust_direction_deg"] ?? values["wind_direction_deg"] : values["wind_direction_deg"]
        guard let speed, let from else { return nil }
        return (WindBarb.toKnots(speed), from)
    }

    /// The rain a station measured and over how long: the ten minutes' where
    /// it has one, else the hour's, as a station that reports by the hour
    /// does. Nil when it reported none.
    static func rain(_ station: ObservedStation) -> (millimetres: Double, minutes: Double)? {
        if let ten = station.values["precipitation_mm"] { return (ten, 10) }
        if let hour = station.values["precipitation_1h_mm"] { return (hour, 60) }
        return nil
    }

    /// Where a station is and how high, as far as it says: its state, else
    /// its country as the reader's language names it, and its height in
    /// whole metres.
    static func place(_ station: ObservedStation, language: String = "en") -> (where: String?, height: Int?) {
        let height = station.elevationM.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
        let state = station.state.flatMap { $0.isEmpty ? nil : $0 }
        return (state ?? countryName(station.country, language: language), height)
    }

    /// A country's name in a language, its code where the language has none, nil without one.
    static func countryName(_ code: String?, language: String) -> String? {
        guard let code, !code.isEmpty else { return nil }
        return Locale(identifier: language).localizedString(forRegionCode: code.uppercased()) ?? code
    }

    /// The text that credits a station's values.
    static func credit(_ station: ObservedStation) -> String {
        switch station.source {
        // Europe's services together.
        case "esoh": "stations.sheet.sourceEumetnet"
        // North Rhine-Westphalia's environment agency, for the rain gauges it runs itself.
        case "lanuk": "stations.sheet.sourceLanuk"
        default: "stations.sheet.source"
        }
    }

    /// The number a station shows for a choice drawn as one, or nil.
    static func value(_ choice: StationChoice, _ station: ObservedStation) -> Double? {
        if isWind(choice) { return nil }
        if choice == .precipitation { return rain(station)?.millimetres }
        return station.values[parameters(choice)[0]]
    }

    /// A number with `digits` decimals as the reader's language writes it,
    /// never grouped (1013,0 hPa, not 1.013,0); -0.04 is 0.0.
    static func formatNumber(_ value: Double, digits: Int, language: String = "en") -> String {
        let scale = pow(10, Double(digits))
        var rounded = (value * scale + 0.5).rounded(.down) / scale
        if rounded == 0 { rounded = 0 }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: rounded)) ?? String(rounded)
    }

    /// A value as the map writes it: whole percent for humidity, one decimal for the rest.
    static func formatValue(_ choice: StationChoice, _ value: Double, language: String = "en") -> String {
        formatNumber(value, digits: choice == .humidity ? 0 : 1, language: language)
    }

    /// The colour a temperature is written in, by band, as RGB hex.
    static func temperatureColour(_ celsius: Double) -> UInt32 {
        if celsius < -10 { return 0xC4B5FD }
        if celsius < 0 { return 0x7DD3FC }
        if celsius < 10 { return 0x86EFAC }
        if celsius < 20 { return 0xFDE047 }
        if celsius < 30 { return 0xFDBA74 }
        return 0xFCA5A5
    }

    /// The reflectivity a gauge's rain would show, so it is coloured in the
    /// radar's palette: the rate in mm/h over the `minutes` it fell in,
    /// through Marshall-Palmer; nil for none and a trace.
    static func precipitationDbz(_ millimetres: Double, minutes: Double = 10) -> Double? {
        guard millimetres >= 0.05 else { return nil }
        let rate = millimetres * 60 / minutes
        return 10 * log10(200 * pow(rate, 1.6))
    }

    /// How big a screen cell holds one station, in points: none from zoom 8 in.
    static func thinningCell(_ zoom: Double) -> Double { zoom >= 8 ? 0 : 44 }

    /// A station where it lands, in world points at the zoom, and how much
    /// it matters among its neighbours (a gauge with rain over a dry one).
    struct Placed: Equatable {
        let id: String
        let x: Double
        let y: Double
        let rank: Double
    }

    /// The stations left when thinned to one per `cell` points: the highest
    /// ranked in each cell, among equals the one nearest its middle.
    static func thinToGrid(_ stations: [Placed], cell: Double) -> Set<String> {
        guard cell > 0 else { return Set(stations.map(\.id)) }
        var best: [String: (station: Placed, offset: Double)] = [:]
        for station in stations {
            let column = (station.x / cell).rounded(.down), row = (station.y / cell).rounded(.down)
            let offset = hypot(station.x - (column + 0.5) * cell, station.y - (row + 0.5) * cell)
            let key = "\(Int(column)):\(Int(row))"
            if let held = best[key], !(station.rank > held.station.rank || (station.rank == held.station.rank && offset < held.offset)) { continue }
            best[key] = (station, offset)
        }
        return Set(best.values.map(\.station.id))
    }
}

/// A wind barb, the meteorological way, as shapes in points (core's
/// `windBarb.ts`): the station at the origin, y down; the shaft towards where
/// the wind comes from, feathers at its far end on its right (the Northern
/// Hemisphere's side). A pennant is 50 kt, a full feather 10, a half 5, after
/// rounding to the nearest 5 kt; below 2.5 kt it is calm, an open circle.
enum WindBarb {
    typealias Point = (x: Double, y: Double)

    enum Shape {
        case calm(radius: Double)
        case barb(knots: Double, shaft: (Point, Point), feathers: [(Point, Point)], pennants: [(Point, Point, Point)])
    }

    static let knotsPerMs = 1.943844
    static let shaft = 26.0, feather = 12.0, step = 4.5, pennant = 6.0, calm = 5.0
    /// How far a feather's tip leans towards the shaft's end, as a share of its length.
    static let lean = 0.45

    static func toKnots(_ metresPerSecond: Double) -> Double { metresPerSecond * knotsPerMs }

    /// The speed a barb is drawn for: the nearest 5 kt.
    static func roundKnots(_ knots: Double) -> Double { max(0, ((knots / 5) + 0.5).rounded(.down) * 5) }

    static func shape(knots: Double, fromDeg: Double) -> Shape {
        let rounded = roundKnots(knots)
        if rounded < 2.5 { return .calm(radius: calm) }
        let pennants = Int(rounded / 50)
        let fulls = Int(rounded.truncatingRemainder(dividingBy: 50) / 10)
        let half = rounded.truncatingRemainder(dividingBy: 10) >= 5
        let theta = fromDeg * .pi / 180
        let along: Point = (sin(theta), -cos(theta))
        let right: Point = (-along.y, along.x)
        // Where each mark starts, in from the far end; a lone half one step in.
        var cursor = pennants == 0 && fulls == 0 ? step : 0
        var pennantAt: [Double] = []
        for _ in 0 ..< pennants { pennantAt.append(cursor); cursor += pennant }
        if pennants > 0 && (fulls > 0 || half) { cursor += step / 2 }
        var featherAt: [(from: Double, length: Double)] = []
        for _ in 0 ..< fulls { featherAt.append((cursor, feather)); cursor += step }
        if half { featherAt.append((cursor, feather / 2)); cursor += step }
        let length = max(shaft, cursor + step * 2)
        func on(_ inFromEnd: Double) -> Point { (along.x * (length - inFromEnd), along.y * (length - inFromEnd)) }
        func out(_ from: Point, _ sideways: Double, _ outwards: Double) -> Point {
            (from.x + right.x * sideways + along.x * outwards, from.y + right.y * sideways + along.y * outwards)
        }
        return .barb(knots: rounded, shaft: ((0, 0), on(0)),
                     feathers: featherAt.map { (on($0.from), out(on($0.from), $0.length, $0.length * lean)) },
                     pennants: pennantAt.map { (on($0), on($0 + pennant), out(on($0), feather, 0)) })
    }
}

// MARK: - History

/// One row of a station's history: ten minutes', or an hour's.
struct ObservationRow: Equatable, Sendable {
    let t: Double
    let values: [String: Double]

    /// `/stations/{station}/observations`' rows, oldest first.
    static func decode(_ data: Data) -> [ObservationRow]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let rows = (json as? [[String: Any]]) ?? ((json as? [String: Any])?["observations"] as? [[String: Any]])
            ?? ((json as? [String: Any])?["rows"] as? [[String: Any]])
        guard let rows else { return nil }
        return rows.compactMap { row in
            guard let at = row["observed_at"] as? String, let t = StationHistory.seconds(at) else { return nil }
            var values: [String: Double] = [:]
            for (key, value) in row { if let number = ObservedStation.number(value) { values[key] = number } }
            return ObservationRow(t: t * 1000, values: values)
        }
        .sorted { $0.t < $1.t }
    }
}

/// What a station measured over the last day, three or seven (core's
/// `stationHistory.ts`): small multiples over one clock.
enum StationHistory {
    enum Window: String, CaseIterable, Sendable {
        case day, threeDays = "three_days", week
        var hours: Double { self == .day ? 24 : self == .threeDays ? 72 : 168 }
    }

    static let tenMinutes = 600_000.0
    static let hour = 3_600_000.0

    struct Point: Equatable { let t: Double; let v: Double? }

    /// How often a series is measured: the middle one of the steps between
    /// its readings, ten minutes at least and an hour at most. A station
    /// reports every ten minutes or by the hour, and one may report its
    /// gusts the one way and its temperature the other.
    static func cadence(_ points: [Point]) -> Double {
        let times = points.compactMap { $0.v == nil ? nil : $0.t }
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }.sorted()
        guard !steps.isEmpty else { return tenMinutes }
        return min(max(steps[steps.count / 2], tenMinutes), hour)
    }

    /// A reading further from the one before than this has a gap before it:
    /// three missed readings at the series' own pace, so one late file is no
    /// gap, and a station that reports by the hour has a line and not a row
    /// of dots.
    static func maxGap(_ points: [Point]) -> Double { 4 * cadence(points) }

    enum Style: String { case main, context, bars, dots }

    struct Series: Equatable {
        let key: String
        let style: Style
        let points: [Point]
        /// The furthest apart two readings may be and still be joined (`maxGap`).
        let maxGapMs: Double
        /// For bars: how long each amount fell in, which is how wide its bar is. Ten minutes unless said.
        var spanMs: Double?

        /// A series as the panels hold it, joined at its own pace.
        init(key: String, style: Style, points: [Point], spanMs: Double? = nil) {
            self.key = key
            self.style = style
            self.points = points
            maxGapMs = StationHistory.maxGap(points)
            self.spanMs = spanMs
        }
    }

    struct Stat: Equatable {
        let key: String
        let value: Double
    }

    struct Panel: Equatable {
        let key: String
        let unit: String
        let digits: Int
        let series: [Series]
        let stats: [Stat]
        /// A range the scale is fixed to, with its ticks.
        var fixed: (min: Double, max: Double, ticks: [Double])?
        /// The bottom kept at zero and the top at least this.
        var floor: Double?

        static func == (a: Panel, b: Panel) -> Bool {
            a.key == b.key && a.series == b.series && a.stats == b.stats && a.floor == b.floor
                && a.fixed?.min == b.fixed?.min && a.fixed?.max == b.fixed?.max && a.fixed?.ticks == b.fixed?.ticks
        }
    }

    static func windowStart(_ window: Window, now: Double) -> Double { now - window.hours * 3_600_000 }

    static func seconds(_ iso: String) -> Double? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: iso) { return date.timeIntervalSince1970 }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: iso)?.timeIntervalSince1970
    }

    private static func points(_ rows: [ObservationRow], _ key: String) -> [Point] { rows.map { Point(t: $0.t, v: $0.values[key]) } }
    private static func values(_ points: [Point]) -> [Double] { points.compactMap(\.v) }
    private static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
    private static func stat(_ key: String, _ value: Double?) -> [Stat] { value.map { [Stat(key: key, value: $0)] } ?? [] }

    /// Whether a quantity is read from its hour's values rather than its ten
    /// minutes': where the station reports it by the hour, or only so. A
    /// gust or an amount of ten minutes read once an hour would leave out
    /// the other fifty.
    private static func hourly(_ ten: [Point], _ hour: [Point]) -> Bool {
        !values(hour).isEmpty && (values(ten).isEmpty || cadence(ten) > 2 * tenMinutes)
    }

    /// An hour's values at the hours only: read every ten minutes they
    /// overlap, and their sum is six times the rain.
    private static func onTheHour(_ points: [Point]) -> [Point] {
        points.map { $0.t.truncatingRemainder(dividingBy: hour) == 0 ? $0 : Point(t: $0.t, v: nil) }
    }

    /// The panels a station's rows fill, in the order they are stacked.
    static func panels(_ rows: [ObservationRow]) -> [Panel] {
        guard !rows.isEmpty else { return [] }
        var panels: [Panel] = []
        let temperature = points(rows, "temperature_c")
        let temperatures = values(temperature)
        if !temperatures.isEmpty {
            let maxes = values(points(rows, "temperature_max_c")), mins = values(points(rows, "temperature_min_c"))
            panels.append(Panel(key: "temperature", unit: "°C", digits: 1, series: [
                Series(key: "dew_point", style: .context, points: points(rows, "dew_point_c")),
                Series(key: "temperature", style: .main, points: temperature),
            ], stats: stat("max", (maxes.isEmpty ? temperatures : maxes).max()) + stat("min", (mins.isEmpty ? temperatures : mins).min())
                + stat("mean", mean(temperatures))))
        }
        let rainTen = points(rows, "precipitation_mm"), rainHour = onTheHour(points(rows, "precipitation_1h_mm"))
        let rainByHour = hourly(rainTen, rainHour)
        let rain = rainByHour ? rainHour : rainTen
        if !values(rain).isEmpty {
            // An hour holds six times what ten minutes do before it is a flood.
            panels.append(Panel(key: "precipitation", unit: "mm", digits: 1,
                                series: [Series(key: "precipitation", style: .bars, points: rain, spanMs: rainByHour ? hour : tenMinutes)],
                                stats: stat("total", values(rain).reduce(0, +)), floor: rainByHour ? 3 : 0.5))
        }
        let sunshine = points(rows, "sunshine_minutes")
        if !values(sunshine).isEmpty {
            panels.append(Panel(key: "sunshine", unit: "min", digits: 0,
                                series: [Series(key: "sunshine", style: .bars, points: sunshine, spanMs: tenMinutes)],
                                stats: stat("total", values(sunshine).reduce(0, +) / 60), fixed: (0, 10, [0, 5, 10])))
        }
        let humidity = points(rows, "humidity_pct")
        let humidities = values(humidity)
        if !humidities.isEmpty {
            panels.append(Panel(key: "humidity", unit: "%", digits: 0, series: [Series(key: "humidity", style: .main, points: humidity)],
                                stats: stat("max", humidities.max()) + stat("min", humidities.min()), fixed: (0, 100, [0, 50, 100])))
        }
        let pressure = points(rows, "pressure_msl_hpa")
        let pressures = values(pressure)
        if !pressures.isEmpty {
            panels.append(Panel(key: "pressure", unit: "hPa", digits: 1, series: [Series(key: "pressure", style: .main, points: pressure)],
                                stats: stat("max", pressures.max()) + stat("min", pressures.min())
                                    + stat("change", pressures.count > 1 ? pressures[pressures.count - 1] - pressures[0] : nil)))
        }
        let wind = points(rows, "wind_speed_m_s")
        let gustsTen = points(rows, "gust_m_s"), gustsHour = points(rows, "gust_1h_m_s")
        let gusts = hourly(gustsTen, gustsHour) ? gustsHour : gustsTen
        if !values(wind).isEmpty || !values(gusts).isEmpty {
            panels.append(Panel(key: "wind", unit: "m/s", digits: 1, series: [
                Series(key: "gusts", style: .context, points: gusts),
                Series(key: "wind", style: .main, points: wind),
            ], stats: stat("gust", values(gusts).max()) + stat("mean", values(wind).isEmpty ? nil : mean(values(wind))), floor: 2))
        }
        let direction = points(rows, "wind_direction_deg")
        if !values(direction).isEmpty {
            panels.append(Panel(key: "direction", unit: "°", digits: 0, series: [Series(key: "direction", style: .dots, points: direction)],
                                stats: [], fixed: (0, 360, [0, 90, 180, 270, 360])))
        }
        return panels
    }

    /// A series' readings split where they are further apart than its own
    /// gap, so no line crosses values nobody measured. Only the readings: a
    /// series measured by the hour in rows ten minutes apart is joined
    /// across the rows it has nothing in.
    static func runs(_ series: Series) -> [[Point]] {
        var runs: [[Point]] = []
        var current: [Point] = []
        var last: Double?
        for point in series.points where point.v != nil {
            if let last, point.t - last > series.maxGapMs, !current.isEmpty { runs.append(current); current = [] }
            current.append(point)
            last = point.t
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// The compass point a direction tick is written as.
    static let directionTicks: [Double: String] = [0: "N", 90: "E", 180: "S", 270: "W", 360: "N"]

    /// The point of eight a direction is nearest, as `storm.compass.<point>` names it.
    static func compassPoint(_ degrees: Double) -> String {
        ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][((Int((degrees / 45).rounded()) % 8) + 8) % 8]
    }

    /// How much later than its start a window's rows are asked from: the
    /// service holds a week and refuses a longer one, and exactly seven days
    /// is a little over by the time it arrives. A minute in loses no row.
    static let askSlackMs = 60_000.0

    static func askSince(_ window: Window, now: Double) -> Double { windowStart(window, now: now) + askSlackMs }

    /// The newest value of the panel's own series.
    static func last(_ panel: Panel) -> Point? {
        panel.series.first { $0.style != .context }?.points.last { $0.v != nil }
    }

    /// The panel's own value at row `row`, nil where none was measured.
    static func value(_ panel: Panel, at row: Int) -> Double? {
        guard let points = panel.series.first(where: { $0.style != .context })?.points, points.indices.contains(row) else { return nil }
        return points[row].v
    }

    /// A figure, large in a panel's caption, and the unit beside it.
    struct Figure: Equatable {
        let value: String
        let unit: String
    }

    /// The figure a panel is read for: an amount's total over the period
    /// (the rain that fell, the hours of sun), any other quantity's newest
    /// value; a direction as its compass point, its degrees beside it.
    static func figure(_ panel: Panel, language: String, compass: (String) -> String) -> Figure? {
        if let total = panel.stats.first(where: { $0.key == "total" }) {
            let hours = panel.key == "sunshine"
            return Figure(value: StationRules.formatNumber(total.value, digits: hours ? 1 : panel.digits, language: language),
                          unit: hours ? "h" : panel.unit)
        }
        guard let last = last(panel)?.v else { return nil }
        return reading(panel, last, language: language, compass: compass)
    }

    /// A value of the panel's, as its figure writes it.
    static func reading(_ panel: Panel, _ value: Double, language: String, compass: (String) -> String) -> Figure {
        if panel.key == "direction" { return Figure(value: compass(compassPoint(value)), unit: "\(Int(value.rounded()))°") }
        return Figure(value: StationRules.formatNumber(value, digits: panel.digits, language: language), unit: panel.unit)
    }

    /// "max 18,4 · min 7,0 · mean 9,9", less the total the figure says; in
    /// the figure's unit, written once beside it, else each with its own.
    static func summary(_ panel: Panel, figure: Figure?, language: String, label: (String) -> String) -> String {
        let withUnit = figure?.unit != panel.unit
        return panel.stats.filter { $0.key != "total" }.map { stat in
            let hours = panel.key == "sunshine" && stat.key == "total"
            let sign = stat.key == "change" && stat.value > 0 ? "+" : ""
            let value = sign + StationRules.formatNumber(stat.value, digits: hours ? 1 : panel.digits, language: language)
            return "\(label(stat.key)) " + (withUnit ? unitted(value, hours ? "h" : panel.unit) : value)
        }
        .joined(separator: " · ")
    }

    static func unitted(_ text: String, _ unit: String) -> String { unit == "°" ? text + "°" : "\(text) \(unit)" }

    /// The row nearest a time, by the rows' own times.
    static func row(nearest t: Double, in times: [Double]) -> Int? {
        guard !times.isEmpty else { return nil }
        var low = 0, high = times.count - 1
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < t { low = middle + 1 } else { high = middle }
        }
        return low > 0 && t - times[low - 1] < times[low] - t ? low - 1 : low
    }
}
