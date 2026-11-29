// Core peel.test.ts and cloudPoints.test.ts: style fields and default peel.
//
//  CloudStyle.swift
//  meteocool
//
//  How the 3D map draws its storms: core's `lib/cloudStyle.ts`.
//
//  No app dependencies here: `scripts/check.sh` and `scripts/check-ar.sh`
//  compile this file alone.
//

/// Core's map styles (lib/cloudStyle.ts); shells remain in the web Studio.
enum CloudStyle: String, CaseIterable, Sendable {
    case cloud, sky, tinted, glow, points

    static let `default` = CloudStyle.cloud

    /// The style a stored setting or a link names; the default for anything else (`cloudStyleOf`).
    static func of(_ value: String?) -> CloudStyle {
        value.flatMap(CloudStyle.init(rawValue:)) ?? .default
    }

    /// The weakest echo it shows, in dBZ, and where its peel starts from
    /// (`STYLE_FIELD`).
    var floor: Double {
        switch self {
        case .cloud: 20
        case .glow: 5
        case .sky, .tinted: 17
        case .points: 15
        }
    }

    // Core lib/peel.ts: a still default, faded out on the regional map.
    func defaultPeel(zoom: Double) -> Double {
        let t = min(1, max(0, (zoom - 6) / 1.5))
        return self == .cloud ? 0.6 * t * t * (3 - 2 * t) : 0
    }

    var shaderMode: Int32 {
        switch self {
        case .cloud: return 0
        case .glow: return 2
        case .sky: return 3
        case .tinted: return 4
        case .points: return 5
        }
    }

    /// How many dBZ above `floor` the echo takes to reach its full opacity.
    var band: Double {
        switch self {
        case .cloud: 14
        case .glow: 45
        case .sky, .tinted: 13
        case .points: 40
        }
    }
}
