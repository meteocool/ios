// Core lib/germany.ts, lib/stations.ts and lib/StationDefault.ts.
import Foundation

enum StationDefaultRules {
    static func inGermany(lon: Double, lat: Double) -> Bool {
        StationGermany.rings.contains { ring in
            var inside = false
            var previous = ring.last!
            for point in ring {
                if (point[1] > lat) != (previous[1] > lat),
                   lon < (previous[0] - point[0]) * (lat - point[1]) / (previous[1] - point[1]) + point[0] { inside.toggle() }
                previous = point
            }
            return inside
        }
    }

    static func shown(_ shown: Bool, atHome: Bool, echo: Double?) -> Bool {
        guard atHome else { return false }
        guard let echo else { return shown }
        return echo <= (shown ? 0.03 : 0.01)
    }
}
