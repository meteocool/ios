import ActivityKit

/// The storm Live Activity. A type of its own, apart from the rain's: iOS
/// issues a push-to-start token per type. Started by push alone, with
/// `attributes-type: "StormActivityAttributes"` and no attributes.
struct StormActivityAttributes: ActivityAttributes {
    typealias ContentState = StormApproach
}
