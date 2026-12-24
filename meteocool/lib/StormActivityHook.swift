#if DEBUG && targetEnvironment(simulator)
import ActivityKit
import UIKit

/// Starts, updates and ends the storm Live Activity without a push, for
/// screenshots: `MC_STORM_ACTIVITY` is a state's name below, or a state as
/// JSON. The first launch with it starts an activity, a later one updates the
/// one that runs, and a state that has ended ends it.
///
///     SIMCTL_CHILD_MC_STORM_ACTIVITY=approach xcrun simctl launch \
///         --terminate-running-process <udid> org.frcy.app.meteocool \
///         -environment staging -stormProximityEnabled YES -pushNotification YES
///
/// Without those three settings `StormActivityManager` ends it at once, as it should.
@MainActor enum StormActivityHook {
    static func run() {
        guard let value = ProcessInfo.processInfo.environment["MC_STORM_ACTIVITY"], let storm = state(value) else { return }
        Task {
            // Only an app in front may start one.
            while UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
            await show(storm)
        }
    }

    private static func show(_ storm: StormApproach) async {
        let stale = TimeInterval(storm.at ?? storm.observed + 15 * 60)
        let content = ActivityContent(state: storm, staleDate: Date(timeIntervalSince1970: stale))
        do {
            if !Activity<StormActivityAttributes>.activities.contains(where: { $0.activityState == .active || $0.activityState == .stale }) {
                _ = try Activity.request(attributes: StormActivityAttributes(), content: content)
            }
        } catch {
            return NSLog("MC_STORM_ACTIVITY: %@", "\(error)")
        }
        let ended = StormApproachRules.phase(storm) == .ended
        // The app takes an ended one away as it comes to the front.
        if ended { try? await Task.sleep(for: .seconds(2)) }
        await apply(content, ended: ended)
    }

    private nonisolated static func apply(_ content: ActivityContent<StormApproach>, ended: Bool) async {
        for activity in Activity<StormActivityAttributes>.activities where activity.activityState != .dismissed {
            if ended {
                await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(5 * 60)))
            } else {
                await activity.update(content)
            }
        }
    }

    private static func state(_ value: String) -> StormApproach? {
        if value.hasPrefix("{") { return try? JSONDecoder().decode(StormApproach.self, from: Data(value.utf8)) }
        let now = Int(Date().timeIntervalSince1970)
        func storm(_ phase: String, _ title: String, _ detail: String, at: Int? = nil, away: Int? = nil, outcome: String? = nil) -> StormApproach {
            StormApproach(phase: phase, outcome: outcome, at: at, over: true, away: away, top: 11.4, hail: true, strikes: 14, observed: now - 240,
                          headline: .init(title: title, detail: detail, times: at.map { ["arrival": $0] } ?? [:]))
        }
        switch value {
        case "approach": return storm("approaching", "Storm heading for you", "Expected around {at:arrival}", at: now + 12 * 60 + 15, away: 9)
        case "overhead": return storm("overhead", "Storm over you", "Lightning can strike anywhere around it", away: 0)
        case "passing": return storm("passing", "Storm moving away", "About 6 km north-east of you now", away: 6)
        case "ended": return storm("ended", "The storm has passed", "Lightning can still strike nearby", outcome: "passed")
        default:
            NSLog("MC_STORM_ACTIVITY: no state %@", value)
            return nil
        }
    }
}
#endif
