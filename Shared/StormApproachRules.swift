//
//  StormApproachRules.swift
//  meteocool
//
//  How the storm heading for the phone (`StormApproach`) is told: the
//  countdown to its arrival, when an answer is too old to go by, its symbol
//  and tint, its facts in words, and the request that asks for it. The storm
//  Live Activity and the card over the map share these.
//
//  No app dependencies here: `scripts/check.sh` compiles this file with
//  StormApproach.swift and RainForecast.swift alone.
//

import Foundation

enum StormApproachRules {
    // MARK: The mode

    /// Whether the user turned the mode on. Off unless they did.
    static let enabledKey = "stormProximityEnabled"

    /// Turned on, and offered: only Experimental Features has it, so
    /// elsewhere it counts as off, whatever is stored.
    static func isOn(_ defaults: UserDefaults?, experimental: Bool) -> Bool {
        experimental && defaults?.bool(forKey: enabledKey) == true
    }

    // MARK: Asking

    /// The route, under the API's root (`NetworkHelper.apiURL`).
    static let path = "v3/mobile/storm"
    /// The push token travels in a header, never in the URL, which proxies log.
    static let tokenHeader = "X-Push-Token"

    static func request(api: URL, token: String) -> URLRequest {
        var request = URLRequest(url: api.appendingPathComponent(path))
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(token, forHTTPHeaderField: tokenHeader)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// How long to wait before asking again, storm or none: what the radar
    /// saw is minutes old already, and the first notice is worth most.
    static let pollInterval: TimeInterval = 30

    /// The answer; nil for one that does not decode, which says nothing about
    /// the storm. A decoded answer without one says there is none.
    static func decode(_ data: Data) -> StormApproachAnswer? {
        try? JSONDecoder().decode(StormApproachAnswer.self, from: data)
    }

    // MARK: Phase

    /// `phase` as this app knows it. A newer one is `unknown`, told by the
    /// backend's sentence alone.
    enum Phase: String {
        case approaching, overhead, passing, ended, unknown
    }

    static func phase(_ storm: StormApproach) -> Phase { Phase(rawValue: storm.phase) ?? .unknown }

    /// How the storm ended; nil while it goes on, and for one this app does not know.
    enum Outcome: String {
        case passed, died
        case turnedAway = "turned_away"
    }

    static func outcome(_ storm: StormApproach) -> Outcome? {
        phase(storm) == .ended ? storm.outcome.flatMap(Outcome.init) : nil
    }

    // MARK: Time

    /// The time told is rounded to minutes that storms come early or late by:
    /// from two minutes before it, it is any minute.
    static let anyMinuteFrom: TimeInterval = 2 * 60
    /// What the radar saw longer ago than this is too old to go by.
    static let staleAfter: TimeInterval = 15 * 60

    enum Countdown: Equatable {
        case minutes(Int)
        case anyMinute
    }

    static func arrival(_ storm: StormApproach) -> Date? {
        guard phase(storm) == .approaching else { return nil }
        return storm.at.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    /// Whole minutes until the storm arrives; nil without a time, or when it
    /// is not on its way.
    static func countdown(_ storm: StormApproach, now: Date) -> Countdown? {
        guard let left = arrival(storm)?.timeIntervalSince(now) else { return nil }
        return left <= anyMinuteFrom ? .anyMinute : .minutes(Int((left / 60).rounded()))
    }

    /// Whether the radar last saw this too long ago. An ended storm stays as it ended.
    static func isStale(_ storm: StormApproach, now: Date) -> Bool {
        phase(storm) != .ended && now.timeIntervalSince(Date(timeIntervalSince1970: TimeInterval(storm.observed))) > staleAfter
    }

    /// The one thing told large.
    enum Lead: Equatable {
        /// Counted down to.
        case arrival(Date)
        case anyMinute
        case overhead
        /// How far off it is, whole km.
        case away(Int)
        case none
    }

    /// `stale` is the caller's: ActivityKit's for the Live Activity, else `isStale`.
    static func lead(_ storm: StormApproach, now: Date, stale: Bool) -> Lead {
        switch phase(storm) {
        case .approaching:
            if let arrival = arrival(storm) {
                if countdown(storm, now: now) == .anyMinute {
                    // Long past the time told, "any minute" is no longer true either.
                    return stale && now.timeIntervalSince(arrival) > staleAfter ? .none : .anyMinute
                }
                return stale ? .none : .arrival(arrival)
            }
            return stale ? .none : storm.away.map(Lead.away) ?? .none
        case .overhead:
            return stale ? .none : .overhead
        case .passing:
            return stale ? .none : storm.away.map(Lead.away) ?? .none
        case .ended, .unknown:
            return .none
        }
    }

    /// Whether to say there is no recent update. Not beside "any minute now",
    /// which is what an update due at the arrival leaves.
    static func isOutdated(_ storm: StormApproach, now: Date, stale: Bool) -> Bool {
        stale && phase(storm) != .ended && lead(storm, now: now, stale: stale) != .anyMinute
    }

    /// The arrival as a clock time, for the Live Activity to show in place of
    /// "any minute now" once it is stale. iOS draws it at the stale date and
    /// not again until a push comes, and one may never come: the time the
    /// storm was expected at stays true.
    static func expected(_ storm: StormApproach, now: Date, stale: Bool) -> Date? {
        stale && lead(storm, now: now, stale: stale) == .anyMinute ? arrival(storm) : nil
    }

    // MARK: Look

    /// An SF Symbol per phase and outcome, so that colour never tells it alone.
    static func symbol(_ storm: StormApproach) -> String {
        switch phase(storm) {
        case .approaching: return "cloud.bolt.fill"
        case .overhead: return "cloud.bolt.rain.fill"
        case .passing, .unknown: return "cloud.bolt"
        case .ended:
            switch outcome(storm) {
            case .passed: return "arrow.right.circle"
            case .turnedAway: return "arrow.uturn.right.circle"
            case .died, nil: return "cloud"
            }
        }
    }

    /// Never green: nothing here says it is safe.
    enum Tint: Equatable {
        case orange, red, blue, grey
    }

    static func tint(_ storm: StormApproach) -> Tint {
        switch phase(storm) {
        case .approaching: return .orange
        case .overhead: return .red
        case .passing: return .blue
        case .ended, .unknown: return .grey
        }
    }

    // MARK: Words

    /// Looks a key up in the bundle's `Localizable.strings`. The app and the
    /// widget extension each have a table, and `sharedKeys` are in both.
    typealias Words = (String) -> String
    static func localized(_ key: String) -> String { NSLocalizedString(key, comment: "the storm heading for the phone") }

    static let sharedKeys = [
        "storm_proximity_title_heading", "storm_proximity_title_near", "storm_proximity_title_overhead",
        "storm_proximity_title_passing", "storm_proximity_title_passed", "storm_proximity_title_turned_away",
        "storm_proximity_title_died",
        "storm_proximity_any_minute", "storm_proximity_soon", "storm_proximity_now", "storm_proximity_away",
        "storm_proximity_top", "storm_proximity_hail", "storm_proximity_strikes",
        "storm_proximity_stale", "storm_proximity_disclaimer",
    ]

    /// The app's own title, in the backend's words, for a backend's sentence it cannot fill in.
    static func ownTitle(_ storm: StormApproach, words: Words = localized) -> String {
        switch phase(storm) {
        case .approaching, .unknown: return words(storm.over ? "storm_proximity_title_heading" : "storm_proximity_title_near")
        case .overhead: return words("storm_proximity_title_overhead")
        case .passing: return words("storm_proximity_title_passing")
        case .ended:
            switch outcome(storm) {
            case .passed: return words("storm_proximity_title_passed")
            case .died: return words("storm_proximity_title_died")
            case .turnedAway, nil: return words("storm_proximity_title_turned_away")
            }
        }
    }

    /// The backend's title and detail with their times written out as of
    /// `reference`, else the app's own title.
    static func text(_ storm: StormApproach, at reference: Date, locale: Locale = .current, timeZone: TimeZone = .current,
                     words: Words = localized) -> (title: String, detail: String?) {
        let headline = storm.headline
        guard !headline.title.isEmpty,
              let title = headline.plain(headline.title, relativeTo: reference, locale: locale, timeZone: timeZone) else {
            return (ownTitle(storm, words: words), nil)
        }
        let detail = headline.detail.flatMap { headline.plain($0, relativeTo: reference, locale: locale, timeZone: timeZone) }
        return (title, detail.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Whether the detail says no more than the countdown's place does:
    /// both read "Any minute now" once the storm is due.
    static func repeats(_ detail: String?, _ lead: Lead, words: Words = localized) -> Bool {
        lead == .anyMinute && detail == words("storm_proximity_any_minute")
    }

    /// "About 6 km away"
    static func away(_ km: Int, locale: Locale = .current, words: Words = localized) -> String {
        String(format: words("storm_proximity_away"), km.formatted(.number.locale(locale)))
    }

    /// "Top 11.4 km"; nil where nobody measures it, and once the storm is gone.
    static func top(_ storm: StormApproach, locale: Locale = .current, words: Words = localized) -> String? {
        guard phase(storm) != .ended, let top = storm.top, top.isFinite else { return nil }
        return String(format: words("storm_proximity_top"), top.formatted(.number.precision(.fractionLength(0...1)).locale(locale)))
    }

    /// Only while hail is found: nil and false both say nothing.
    static func hail(_ storm: StormApproach, words: Words = localized) -> String? {
        phase(storm) != .ended && storm.hail == true ? words("storm_proximity_hail") : nil
    }

    /// "Lightning within 10 km, last 10 min: 14"; nil where it was not counted.
    static func strikes(_ storm: StormApproach, locale: Locale = .current, words: Words = localized) -> String? {
        storm.strikes.map { String(format: words("storm_proximity_strikes"), $0.formatted(.number.locale(locale))) }
    }

    /// The line under the title: the backend's detail, or that it is old; nil
    /// when the countdown's place says it.
    static func detailText(_ storm: StormApproach, now: Date, stale: Bool, locale: Locale = .current, timeZone: TimeZone = .current,
                           words: Words = localized) -> String? {
        if isOutdated(storm, now: now, stale: stale) { return words("storm_proximity_stale") }
        let detail = text(storm, at: now, locale: locale, timeZone: timeZone, words: words).detail
        return repeats(detail, lead(storm, now: now, stale: stale), words: words) ? nil : detail
    }

    /// The one thing told large, in words: "in 12 minutes"; nil when the title
    /// or the detail says it.
    static func leadText(_ storm: StormApproach, now: Date, stale: Bool, locale: Locale = .current, words: Words = localized) -> String? {
        switch lead(storm, now: now, stale: stale) {
        case .arrival:
            guard case .minutes(let minutes) = countdown(storm, now: now) else { return nil }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .full
            return formatter.localizedString(fromTimeInterval: TimeInterval(minutes * 60))
        case .anyMinute: return words("storm_proximity_any_minute")
        // The detail has the distance, and the side with it.
        case .away(let km): return text(storm, at: now, locale: locale, words: words).detail == nil ? away(km, locale: locale, words: words) : nil
        // The title says it.
        case .overhead, .none: return nil
        }
    }

    /// Whether to say that lightning can reach the phone: with the storm over
    /// it, by the radar alone. The strikes are told as a count and never
    /// decide it: none for ten minutes would take the line away and read as
    /// an all-clear.
    static func isInReach(_ storm: StormApproach) -> Bool { phase(storm) == .overhead }

    /// Everything told, as VoiceOver reads it: the sentence, the countdown,
    /// the facts, and that it is an estimate.
    static func spoken(_ storm: StormApproach, now: Date, stale: Bool, locale: Locale = .current, timeZone: TimeZone = .current,
                       words: Words = localized) -> String {
        let parts = [text(storm, at: now, locale: locale, timeZone: timeZone, words: words).title,
                     detailText(storm, now: now, stale: stale, locale: locale, timeZone: timeZone, words: words),
                     leadText(storm, now: now, stale: stale, locale: locale, words: words),
                     top(storm, locale: locale, words: words), hail(storm, words: words), strikes(storm, locale: locale, words: words),
                     words("storm_proximity_disclaimer")].compactMap { $0 }
        return parts.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ". ") + "."
    }

    // MARK: One Live Activity

    /// The running storm activities to end so that one is left: the one that
    /// just came, or else the one the radar saw last.
    static func superseded(_ running: [(id: String, observed: Int)], arrived: String? = nil) -> [String] {
        let kept = running.contains { $0.id == arrived } ? arrived : running.max { $0.observed < $1.observed }?.id
        return running.map(\.id).filter { $0 != kept }
    }
}
