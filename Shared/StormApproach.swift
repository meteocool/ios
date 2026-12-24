import Foundation

/// The storm heading for the phone: what the storm Live Activity shows, and
/// what `GET v3/mobile/storm` answers for the card over the map.
///
/// This is the activity's `ContentState`, so it is also what the backend sends
/// in `content-state`. Keep the field names stable: a push that no longer
/// decodes is dropped by iOS without a word. `phase`, `outcome` and `side` are
/// strings for the same reason: a new value must not lose the push.
///
/// No app dependencies here but `RainForecast.Headline`, the backend's
/// sentence: `scripts/check.sh` compiles the two alone.
struct StormApproach: Codable, Hashable, Sendable {
    /// "approaching", "overhead", "passing" (near, and moving away) or "ended".
    var phase: String
    /// How it ended: "passed", "turned_away" or "died"; nil while it goes on.
    var outcome: String?
    /// When it arrives or comes closest, unix seconds, rounded to five minutes
    /// by the backend: no finer than the forecast is good for. Nil when no time
    /// can be told, and once the storm is here.
    var at: Int?
    /// It is heading straight for the phone, not past it.
    var over: Bool
    /// How far off its edge is now, in whole km; 0 when it is overhead.
    var away: Int?
    /// How near it comes, in whole km; nil when only the side can be told.
    var km: Int?
    /// The side it passes on, seen from the phone: "n", "ne", … "nw".
    var side: String?
    /// The storm's height, km above sea level; nil where nobody measures it.
    var top: Double?
    /// Whether it carries hail; nil where nobody looks for it, which is not "no".
    var hail: Bool?
    /// Lightning strikes within 10 km of the phone in the last ten minutes.
    var strikes: Int?
    /// When the radar saw what this is worked out from, unix seconds.
    var observed: Int
    /// The backend's sentence, in the phone's language.
    var headline: RainForecast.Headline
}

/// What `GET v3/mobile/storm` answers: nil when no storm is heading here.
struct StormApproachAnswer: Codable, Sendable {
    var storm: StormApproach?
}
