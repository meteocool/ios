import SwiftUI
import WidgetKit

/// Renders the storm Live Activity's states: the Lock Screen in both
/// appearances and with large type, the watch and CarPlay, and the Dynamic
/// Island's regions laid out roughly as iOS does. Run by
/// scripts/check-activity.sh with the rain's.
enum StormActivityLayoutCheck {
    @MainActor static func check(directory: URL, german: Bool, locale: Locale, render: (AnyView) -> UIImage,
                                 recognize: (UIImage) -> String) async -> (results: [[String: String]], failures: [String]) {
        let now = Int(Date().timeIntervalSince1970)
        func storm(_ phase: String, _ title: String, _ detail: String?, change: (inout StormApproach) -> Void = { _ in }) -> StormApproach {
            var storm = StormApproach(phase: phase, over: true, top: 11.4, hail: true, strikes: 14, observed: now - 240,
                                      headline: .init(title: title, detail: detail, times: ["arrival": now + 12 * 60 + 15]))
            change(&storm)
            return storm
        }
        let at = now + 12 * 60 + 15
        let heading = german ? "Gewitter zieht auf dich zu" : "Storm heading for you"
        let approaching = storm("approaching", heading, german ? "Erwartet gegen {at:arrival}" : "Expected around {at:arrival}") { $0.at = at }
        let outdated = german ? "Keine aktuellen Daten" : "No recent update"
        let anyMinute = german ? "Jeden Moment" : "Any minute now"
        let due = now - 5, dueClock = Date(timeIntervalSince1970: TimeInterval(due)).formatted(.dateTime.hour().minute().locale(locale))
        let disclaimer = StormApproachRules.localized("storm_proximity_disclaimer")
        // The state, whether it is stale, and what must be read on it.
        let cases: [(String, StormApproach, Bool, [String])] = [
            ("approach", approaching, false, [heading, "12 Min", german ? "Obergrenze 11,4" : "Top 11.4", german ? "Hagel" : "Hail", ": 14"]),
            ("beside", storm("approaching", german ? "Gewitter zieht nah vorbei" : "Storm passing nearby",
                             german ? "Zieht etwa 3 km südwestlich von dir gegen {at:arrival} vorbei" : "Passes about 3 km south-west of you around {at:arrival}") {
                $0.at = at; $0.over = false; $0.km = 3; $0.side = "sw"; $0.hail = nil; $0.top = nil; $0.strikes = 1234
            }, false, [german ? "Gewitter zieht nah vorbei" : "Storm passing nearby", german ? "1.234" : "1,234", "12 Min"]),
            ("due", storm("approaching", heading, anyMinute) { $0.at = now + 60 }, false, [heading, anyMinute]),
            // The backend's detail said "any minute now" too; the clock time stays true for as long as this stands.
            ("arrived-stale", storm("approaching", heading, anyMinute) { $0.at = due }, true, [heading, dueClock]),
            ("untimed", storm("approaching", heading, german ? "Noch mehr als 20 Minuten entfernt" : "More than 20 minutes away"), false, [heading, "20"]),
            ("stale", approaching, true, [heading, outdated]),
            ("overhead", storm("overhead", german ? "Gewitter direkt über dir" : "Storm over you",
                               german ? "Blitze können überall in der Umgebung einschlagen" : "Lightning can strike anywhere around it") { $0.away = 0 },
             false, [german ? "direkt über dir" : "over you"]),
            ("passing", storm("passing", german ? "Gewitter zieht ab" : "Storm moving away",
                              german ? "Jetzt etwa 6 km nordöstlich von dir" : "About 6 km north-east of you now") { $0.away = 6; $0.hail = false },
             false, [german ? "Gewitter zieht ab" : "Storm moving away", "6 km"]),
        ] + ["passed", "turned_away", "died"].map { outcome in
            let own = storm("ended", "", nil) { $0.outcome = outcome }
            let title = StormApproachRules.ownTitle(own)
            return (outcome, storm("ended", title, german ? "Blitze können noch in der Nähe einschlagen" : "Lightning can still strike nearby") {
                $0.outcome = outcome; $0.hail = nil; $0.top = nil; $0.strikes = 3
            }, false, [title])
        }
        var results: [[String: String]] = [], failures: [String] = []
        func shoot(_ id: String, _ view: some View, _ expected: [String], never: [String] = []) {
            let image = render(AnyView(view.environment(\.locale, locale)))
            try! image.pngData()!.write(to: directory.appendingPathComponent("storm-\(id).png"))
            let text = recognize(image)
            results.append(["id": "storm-\(id)", "text": text, "expected": expected.joined(separator: " | ")])
            for part in expected where !normalized(text).contains(normalized(part)) {
                failures.append("storm-\(id): missing '\(part)' in '\(text)'")
            }
            for part in never where normalized(text).contains(normalized(part)) {
                failures.append("storm-\(id): '\(part)' in '\(text)'")
            }
        }
        for (name, state, stale, expected) in cases {
            let title = [expected[0]], never = name == "arrived-stale" ? [anyMinute] : []
            for dark in [true, false] {
                shoot("\(name)-iphone-\(dark ? "dark" : "light")", StormActivityContent(storm: state, stale: stale)
                    .environment(\.activityFamily, .medium)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: 371).frame(maxHeight: 160).background(dark ? .black : .white), expected, never: never)
            }
            // Down to the countdown and the title, never cut off.
            for (size, type) in [("xxxl", DynamicTypeSize.xxxLarge), ("ax3", .accessibility3)] {
                shoot("\(name)-iphone-\(size)", StormActivityContent(storm: state, stale: stale)
                    .environment(\.activityFamily, .medium)
                    .environment(\.dynamicTypeSize, type)
                    .environment(\.colorScheme, .dark)
                    .frame(width: 371, height: 160).background(.black), title)
            }
            for (size, width, height) in [("watch40", 152.0, 69.5), ("watch49", 191, 81.5), ("carplay240", 240, 78)] {
                shoot("\(name)-\(size)", StormActivityContent(storm: state, stale: stale)
                    .environment(\.activityFamily, .small)
                    .frame(width: width, height: height).background(.black).clipped(), title)
            }
            shoot("\(name)-island", VStack(spacing: 10) {
                HStack {
                    StormSymbol(storm: state)
                    Spacer()
                    StormGlance(storm: state, stale: stale)
                }
                .padding(.horizontal, 10).frame(width: 230, height: 37)
                .background(.black, in: Capsule())
                // Expanded: the camera's row, then the centre and the bottom, cut off where iOS does.
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        StormSymbol(storm: state).font(.title)
                        Spacer()
                        StormStrikes(storm: state)
                    }
                    .padding(.horizontal, 4).frame(height: 37)
                    StormHeadline(storm: state, stale: stale, detailLines: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StormIslandFacts(storm: state, stale: stale)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, 20).frame(width: 371, height: 160, alignment: .top).clipped()
                .background(.black, in: RoundedRectangle(cornerRadius: 44))
            }
            .padding(10).environment(\.colorScheme, .dark).background(Color(white: 0.35)),
            title + [disclaimer] + (name == "arrived-stale" ? [dueClock] : []), never: never)
            await Task.yield()
        }
        print("storm: rendered \(results.count) cases, \(failures.count) failures")
        fflush(nil)
        return (results, failures)
    }

    /// Letters and digits alone, an f as a t: the OCR takes a small one for the other.
    private static func normalized(_ text: String) -> String {
        String(text.folding(options: .diacriticInsensitive, locale: nil)
            .lowercased().filter { $0.isLetter || $0.isNumber }.map { $0 == "f" ? "t" : $0 })
    }
}
