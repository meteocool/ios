//
//  StormLogConsent.swift
//  meteocool
//
//  Turns the storm log on and off. ng keeps it only for a phone whose
//  registration says `stormLog: true` and deletes it when one says false, so
//  the phone registers again at once rather than with its next location post.
//

import Foundation

@MainActor enum StormLogConsent {
    /// Posts are queued one after another (`LocationUpdater.postTask`), so one
    /// built before the switch never lands after it.
    static func set(_ enabled: Bool, updater: LocationUpdater = SharedLocationUpdater) {
        let defaults = updater.userDefaults
        defaults?.set(enabled, forKey: StormLogRules.enabledKey)
        defaults?.set(enabled, forKey: StormLogRules.wipePendingKey)
        updater.refreshNotificationRegistration()
    }
}
