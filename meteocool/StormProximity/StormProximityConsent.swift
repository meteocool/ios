//
//  StormProximityConsent.swift
//  meteocool
//
//  Turns storm proximity mode on and off. The backend watches for a storm
//  heading for the phone only while its registration says
//  `stormProximity: true` and forgets what it held when one says false, so
//  the phone registers again at once rather than with its next location post.
//  Turned off, the storm's Live Activity ends at once too.
//

import Foundation

@MainActor enum StormProximityConsent {
    /// Posted once the mode was turned on or off, for the card over the map.
    static let didChange = Notification.Name("StormProximityDidChange")

    /// Posts are queued one after another (`LocationUpdater.postTask`), so one
    /// built before the switch never lands after it. Forced: switched on and
    /// off again while the first is under way, the last registration accepted
    /// looks like the one to post, and would be left alone.
    static func set(_ enabled: Bool, updater: LocationUpdater = SharedLocationUpdater) {
        updater.userDefaults?.set(enabled, forKey: StormApproachRules.enabledKey)
        updater.refreshNotificationRegistration(force: true)
        SharedLiveActivities.stormModeChanged()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Turned on, and offered by this deployment.
    static var isOn: Bool {
        StormApproachRules.isOn(SharedLocationUpdater.userDefaults, experimental: MeteocoolEnvironment.current.hasExperimentalFeatures)
    }
}
