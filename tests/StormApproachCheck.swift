import Foundation

// Checks StormApproachRules: what is made of the backend's answer, the
// countdown, when it is too old, its words, and that both tables have them.

@main
enum StormApproachCheck {
    static func check(_ condition: Bool, _ message: String, line: Int = #line) {
        guard !condition else { return }
        print("StormApproachCheck failed at line \(line): \(message)")
        exit(1)
    }

    typealias Rules = StormApproachRules

    static func strings(_ folder: String, _ language: String) -> [String: String] {
        NSDictionary(contentsOfFile: "\(folder)/\(language).lproj/Localizable.strings") as? [String: String] ?? [:]
    }

    static func main() {
        let now = Date(timeIntervalSince1970: 1_766_580_000)
        let seconds = Int(now.timeIntervalSince1970)

        // MARK: Decoding

        let full = Rules.decode(Data("""
        {"storm": {"phase": "approaching", "outcome": null, "at": \(seconds + 720), "over": true, "away": 9, "km": 0,
         "side": null, "top": 11.4, "hail": true, "strikes": 1234, "observed": \(seconds - 240),
         "headline": {"title": "Storm heading for you", "detail": "Here about {at:arrival}, by radar", "times": {"arrival": \(seconds + 720)}},
         "added_later": 1}}
        """.utf8))
        guard var storm = full?.storm else { return check(false, "a full answer decodes") }
        check(storm.at == seconds + 720 && storm.away == 9 && storm.top == 11.4 && storm.hail == true && storm.strikes == 1234, "\(storm)")
        check(storm.outcome == nil && storm.side == nil, "null is nothing")

        let none = Rules.decode(Data(#"{"storm": null}"#.utf8))
        check(none != nil && none?.storm == nil, "no storm is an answer")
        check(Rules.decode(Data("{}".utf8))?.storm == nil, "nor does leaving it out break")
        for broken in ["", "[]", "<html>", #"{"storm": {"phase": "approaching"}}"#, #"{"storm": 1}"#] {
            check(Rules.decode(Data(broken.utf8)) == nil, "\(broken) is no answer, rather than no storm")
        }

        let bare = Rules.decode(Data(#"{"storm": {"phase": "overhead", "over": true, "observed": \#(seconds), "headline": {"title": "Storm"}}}"#.utf8))?.storm
        check(bare != nil && bare?.at == nil && bare?.hail == nil && bare?.strikes == nil && bare?.top == nil, "missing optionals are nil")

        let newer = Rules.decode(Data(#"{"storm": {"phase": "circling", "outcome": "bored", "at": \#(seconds + 600), "over": false, "observed": \#(seconds), "headline": {"title": "Storm circling"}}}"#.utf8))?.storm
        guard var newer else { return check(false, "an unknown phase still decodes") }
        check(Rules.phase(newer) == .unknown && Rules.outcome(newer) == nil && Rules.countdown(newer, now: now) == nil, "and is told without a countdown")
        check(Rules.lead(newer, now: now, stale: false) == .none && !Rules.symbol(newer).isEmpty && Rules.tint(newer) == .grey, "nor a claim")
        newer.phase = "ended"
        check(Rules.phase(newer) == .ended && Rules.outcome(newer) == nil, "an unknown outcome")

        // The Live Activity's content-state is the same JSON.
        check((try? JSONDecoder().decode(StormApproach.self, from: JSONEncoder().encode(storm))) == storm, "round trip")

        // MARK: Countdown

        func countdown(_ left: Int) -> Rules.Countdown? {
            var one = storm
            one.at = seconds + left
            return Rules.countdown(one, now: now)
        }
        check(countdown(720) == .minutes(12) && countdown(749) == .minutes(12) && countdown(751) == .minutes(13), "whole minutes")
        check(countdown(121) == .minutes(2) && countdown(120) == .anyMinute && countdown(0) == .anyMinute && countdown(-600) == .anyMinute,
              "any minute from two before it, and after it")
        var other = storm
        other.at = nil
        check(Rules.countdown(other, now: now) == nil && Rules.arrival(other) == nil, "none without a time")
        for phase in ["overhead", "passing", "ended"] {
            other = storm
            other.phase = phase
            check(Rules.countdown(other, now: now) == nil, "none while \(phase)")
        }

        // MARK: Staleness

        check(!Rules.isStale(storm, now: now), "four minutes old")
        storm.observed = seconds - 900
        check(!Rules.isStale(storm, now: now), "a quarter of an hour is not more than one")
        storm.observed = seconds - 901
        check(Rules.isStale(storm, now: now), "a second more is")
        other = storm
        other.phase = "ended"
        check(!Rules.isStale(other, now: now), "an ended storm stays as it ended")

        // MARK: What is told large

        let arrival = now.addingTimeInterval(720)
        check(Rules.lead(storm, now: now, stale: false) == .arrival(arrival), "the countdown")
        check(Rules.lead(storm, now: now, stale: true) == .none && Rules.isOutdated(storm, now: now, stale: true), "no countdown from old radar")
        check(Rules.lead(storm, now: arrival, stale: true) == .anyMinute && !Rules.isOutdated(storm, now: arrival, stale: true),
              "stale at the arrival: any minute now")
        let late = arrival.addingTimeInterval(901)
        check(Rules.lead(storm, now: late, stale: true) == .none && Rules.isOutdated(storm, now: late, stale: true), "but not for ever")
        // What the Live Activity shows then, drawn once and left standing.
        check(Rules.expected(storm, now: arrival, stale: true) == arrival, "the time it was expected at")
        check(Rules.expected(storm, now: arrival, stale: false) == nil, "not while updates come")
        check(Rules.expected(storm, now: now, stale: true) == nil && Rules.expected(storm, now: late, stale: true) == nil,
              "nor where it says there is no recent update")
        other = storm
        other.phase = "overhead"
        check(Rules.expected(other, now: arrival, stale: true) == nil, "nor once it is here")
        other = storm
        other.at = nil
        check(Rules.expected(other, now: arrival, stale: true) == nil, "nor without a time")
        check(Rules.lead(other, now: now, stale: false) == .away(9), "no time: how far off")
        other.away = nil
        check(Rules.lead(other, now: now, stale: false) == .none && !Rules.isOutdated(other, now: now, stale: false), "nor that")
        other = storm
        other.phase = "overhead"
        check(Rules.lead(other, now: now, stale: false) == .overhead && Rules.lead(other, now: now, stale: true) == .none, "overhead")
        other.phase = "passing"
        check(Rules.lead(other, now: now, stale: false) == .away(9), "passing")
        other.phase = "ended"
        check(Rules.lead(other, now: now, stale: true) == .none && !Rules.isOutdated(other, now: now, stale: true), "ended")

        // MARK: Look

        func looks(_ phase: String, _ outcome: String? = nil) -> String {
            var one = storm
            one.phase = phase
            one.outcome = outcome
            return Rules.symbol(one)
        }
        let symbols = [looks("approaching"), looks("overhead"), looks("passing"), looks("ended", "passed"),
                       looks("ended", "turned_away"), looks("ended", "died")]
        check(Set(symbols).count == symbols.count, "no two told apart by colour alone: \(symbols)")
        check(Rules.tint(storm) == .orange, "\(Rules.tint(storm))")

        // MARK: Asking

        let token = String(repeating: "a", count: 64)
        let request = Rules.request(api: URL(string: "https://api.example/")!, token: token)
        check(request.url?.absoluteString == "https://api.example/v3/mobile/storm", "\(request.url!)")
        check(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "X-Push-Token") == token, "the token is in the header")
        check(!request.url!.absoluteString.contains(token) && request.httpBody == nil, "and nowhere else")
        check(Rules.pollInterval == 30, "every half minute, as the backend asks for")
        check(Rules.enabledKey == "stormProximityEnabled", "the stored key")
        let suite = "StormApproachCheck-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        check(!Rules.isOn(defaults, experimental: true) && !Rules.isOn(nil, experimental: true), "off unless turned on")
        defaults.set(true, forKey: Rules.enabledKey)
        check(Rules.isOn(defaults, experimental: true) && !Rules.isOn(defaults, experimental: false), "and only where it is offered")

        // MARK: Words

        let english = strings("RainActivity", "en")
        let words: Rules.Words = { english[$0] ?? $0 }
        let locale = Locale(identifier: "en_GB"), utc = TimeZone(identifier: "UTC")!
        let text = Rules.text(storm, at: now, locale: locale, timeZone: utc, words: words)
        check(text.title == "Storm heading for you" && text.detail == "Here about 12:52, by radar", "\(text)")
        var spoken = Rules.spoken(storm, now: now, stale: false, locale: locale, timeZone: utc, words: words)
        check(spoken == "Storm heading for you. Here about 12:52, by radar. in 12 minutes. Top 11.4 km. Hail. "
              + "Lightning within 10 km, last 10 min: 1,234. Radar estimate, not an official warning.", spoken)
        spoken = Rules.spoken(storm, now: now, stale: true, locale: locale, timeZone: utc, words: words)
        check(spoken.hasPrefix("Storm heading for you. No recent update. Top"), spoken)
        spoken = Rules.spoken(storm, now: arrival, stale: true, locale: locale, timeZone: utc, words: words)
        check(spoken.contains(". Any minute now. "), spoken)
        other = storm
        other.at = seconds + 60
        other.headline = .init(title: "Storm heading for you", detail: "Any minute now", times: [:])
        spoken = Rules.spoken(other, now: now, stale: false, locale: locale, timeZone: utc, words: words)
        check(spoken.hasPrefix("Storm heading for you. Any minute now. Top"), "said once: \(spoken)")
        other = storm
        other.phase = "passing"
        other.headline.detail = nil
        other.hail = false
        other.strikes = nil
        other.top = nil
        spoken = Rules.spoken(other, now: now, stale: false, locale: Locale(identifier: "de_DE"), timeZone: utc,
                              words: { strings("RainActivity", "de")[$0] ?? $0 })
        check(spoken.contains(". Etwa 9 km entfernt. ") && !spoken.contains("Hagel") && !spoken.contains("Blitze"), spoken)
        // A sentence this app cannot fill in, or none.
        for title in ["Storm {in:nothing}", "{when:arrival}", ""] {
            other = storm
            other.headline.title = title
            check(Rules.text(other, at: now, words: words).title == "Storm heading for you", "\(title): the app's own words")
        }
        for (outcome, own) in [("passed", "The storm has passed"), ("turned_away", "Storm no longer heading for you"),
                               ("died", "The storm has faded"), ("bored", "Storm no longer heading for you")] {
            other.phase = "ended"
            other.outcome = outcome
            check(Rules.ownTitle(other, words: words) == own, "\(outcome) says how it ended")
        }
        other = storm
        other.phase = "ended"
        other.outcome = "died"
        check(Rules.top(storm, words: words) != nil && Rules.hail(storm, words: words) != nil && Rules.top(other, words: words) == nil
              && Rules.hail(other, words: words) == nil && Rules.strikes(other, words: words) != nil, "no height or hail once it is gone")

        // The card's lines, which are the same ones.
        check(Rules.leadText(storm, now: now, stale: false, locale: locale, words: words) == "in 12 minutes", "the countdown in words")
        check(Rules.detailText(storm, now: now, stale: false, locale: locale, timeZone: utc, words: words) == "Here about 12:52, by radar"
              && Rules.detailText(storm, now: now, stale: true, words: words) == "No recent update", "the detail, or that it is old")
        other = storm
        other.phase = "passing"
        check(Rules.leadText(other, now: now, stale: false, words: words) == nil, "the detail says how far off")
        other.headline.detail = nil
        check(Rules.leadText(other, now: now, stale: false, locale: locale, words: words) == "About 9 km away", "without one the lead does")

        // Lightning in reach: with the storm overhead, whatever the count is.
        for (phase, inReach) in [("approaching", false), ("overhead", true), ("passing", false), ("ended", false), ("circling", false)] {
            for strikes in [nil, 0, 14] {
                other = storm
                other.phase = phase
                other.strikes = strikes
                check(Rules.isInReach(other) == inReach, "\(phase) with \(strikes.map(String.init) ?? "no count of") strikes")
            }
        }

        // MARK: One Live Activity

        check(Rules.superseded([]) == [] && Rules.superseded([("a", 5)]) == [], "nothing to end")
        check(Rules.superseded([("a", 9), ("b", 5)], arrived: "b") == ["a"], "the one that just came stays")
        check(Rules.superseded([("a", 5), ("b", 9), ("c", 7)]) == ["a", "c"], "else the latest")
        check(Rules.superseded([("a", 5), ("b", 9)], arrived: "gone") == ["a"], "the one that came has gone again")

        // Every language words all of it, in the app and in the widget
        // extension. Run from the repository's root, as scripts/check.sh does.
        for folder in ["meteocool", "RainActivity"] {
            let words = strings(folder, "en")
            let keys = words.keys.filter { $0.hasPrefix("storm_proximity_") }
            let unworded = Rules.sharedKeys.filter { !keys.contains($0) }
            check(unworded.isEmpty, "\(folder) lacks \(unworded)")
            for language in ["de", "cs", "da", "es", "et", "fi", "fr", "hr", "hu", "is", "it", "lt", "nb", "nl", "pl", "ro", "sk", "sv"] {
                let strings = strings(folder, language)
                let missing = keys.filter { strings[$0] == nil }.sorted()
                check(missing.isEmpty, "\(folder)'s \(language) lacks \(missing)")
                for key in keys {
                    let placeholders = { (text: String) in text.filter { $0 == "%" }.count }
                    check(placeholders(strings[key]!) == placeholders(words[key]!), "\(folder)'s \(language) \(key) keeps its placeholders")
                }
            }
        }
        for language in ["en", "de", "cs", "da", "es", "et", "fi", "fr", "hr", "hu", "is", "it", "lt", "nb", "nl", "pl", "ro", "sk", "sv"] {
            let app = strings("meteocool", language), activity = strings("RainActivity", language)
            let differing = Rules.sharedKeys.filter { app[$0] != activity[$0] }
            check(differing.isEmpty, "\(language)'s \(differing) differ between the app and the activity")
        }

        print("StormApproachCheck passed")
    }
}
