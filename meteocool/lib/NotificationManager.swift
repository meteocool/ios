import CoreLocation
import UIKit
import UserNotifications

@MainActor let SharedNotificationManager = NotificationManager()

@MainActor final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    private var pushToken: String?
    private var notificationPermission: Bool?
    var authorized: Bool { notificationPermission == true }
    private(set) var syncFailed = false
    private var unregistering = false
    private var removalPending = false
    /// Set when the user turns alerts on; the next registration then asks
    /// whether they reach the phone (`checkCoverage`).
    private var coverageCheckPending = false

    var enabled: Bool { defaults?.bool(forKey: "pushNotification") == true }
    private var registrationOrigin: URL? {
        guard NetworkHelper.simulatorTestAPI == nil,
              let value = defaults?.string(forKey: "registrationOrigin"),
              let stored = URL(string: value) else { return nil }
        return MeteocoolEnvironment.apiBaseURL(forStored: stored)
    }
    var canRegister: Bool {
        let location = SharedLocationUpdater.authorizationStatus
        let sameDeployment = registrationOrigin == nil || registrationOrigin == NetworkHelper.apiURL
        return enabled && authorized && sameDeployment && (location == .authorizedAlways || location == .authorizedWhenInUse)
    }

    /// Records the API a registration is posted to, before it is sent.
    /// `origin` is the API the request was built for, which is not the
    /// current one when the deployment changed while it was queued.
    func registrationWillBegin(origin: URL) {
        if NetworkHelper.simulatorTestAPI == nil {
            defaults?.set(origin.absoluteString, forKey: "registrationOrigin")
        }
    }

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let open = UNNotificationAction(identifier: "OpenNotification", title: NSLocalizedString("Open", comment: ""), options: .foreground)
        center.setNotificationCategories([UNNotificationCategory(identifier: "WeatherAlert", actions: [open], intentIdentifiers: [])])
        // Switching deployments moves the registration: `refreshAuthorization`
        // removes it from the API it was made on, then registers with the new one.
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAuthorization),
                                               name: MeteocoolEnvironment.didChange, object: nil)
    }

    func registerForPushNotifications(_ completion: @escaping (Bool, Error?) -> Void) {
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                notificationPermission = granted
                defaults?.set(granted, forKey: "pushNotification")
                coverageCheckPending = granted
                if granted {
                    registerWithAPNs()
                } else {
                    unregister()
                }
                SharedLiveActivities.settingChanged()
                changed()
                completion(granted, nil)
            } catch {
                notificationPermission = false
                defaults?.set(false, forKey: "pushNotification")
                syncFailed = true
                unregister()
                changed()
                completion(false, error)
            }
        }
    }

    /// Rereads notification permission and registers or unregisters to match.
    /// Called on launch and after returning from Settings. Never shows a prompt.
    @objc func refreshAuthorization() { refresh(foreground: false) }

    /// The app came to the front: as `refreshAuthorization`, and the
    /// registration is posted with where the phone is now, which nothing else
    /// tells the backend after a trip with When In Use access. Background
    /// launches and wakes leave a current registration alone (`RegistrationRules`).
    func enteredForeground() { refresh(foreground: true) }

    private func refresh(foreground: Bool) {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationPermission = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            if enabled && authorized {
                registerWithAPNs()
                if let origin = registrationOrigin, origin != NetworkHelper.apiURL {
                    unregister()
                } else {
                    SharedLocationUpdater.refreshNotificationRegistration(force: foreground)
                }
            } else {
                unregister()
            }
            changed()
        }
    }

    func disable() {
        defaults?.set(false, forKey: "pushNotification")
        coverageCheckPending = false
        clearNotifications()
        SharedLiveActivities.settingChanged()
        SharedLocationUpdater.updateBackgroundMonitoring()
        unregister()
        changed()
    }

    private func registerWithAPNs() {
        #if DEBUG && targetEnvironment(simulator)
        if NetworkHelper.simulatorTestAPI != nil {
            pushToken = String(repeating: "a", count: 64)
            if canRegister { SharedLocationUpdater.refreshNotificationRegistration() }
            return
        }
        #endif
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Removes the phone location or the whole registration. Falls back to the stored token if APNs
    /// has not delivered one this launch.
    /// The stored token is used only for removal. New registrations use the
    /// token APNs delivers in the current launch.
    func unregister() {
        // Whatever happens to the request, the next registration is posted in full.
        defaults?.removeObject(forKey: RegistrationRules.fingerprintKey)
        if unregistering {
            removalPending = true
            return
        }
        guard let token = pushToken ?? defaults?.string(forKey: "pushToken") else { return }
        let removal = RegistrationRules.Removal(token: token, api: NetworkHelper.apiURL, registered: registrationOrigin,
                                                enabled: enabled, authorized: notificationPermission)
        unregistering = true
        Task {
            defer {
                unregistering = false
                if removalPending {
                    removalPending = false
                    unregister()
                }
            }
            do {
                let (data, response) = try await URLSession.meteocool.data(for: removal.request)
                let absent = removal.acceptsAbsent(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                syncFailed = !absent && NetworkHelper.checkResponse(data: data, response: response, error: nil) == nil
                // Leave the origin to a queued removal: a registration that
                // finished meanwhile set it again, possibly to an API the app
                // has since switched away from.
                if !syncFailed && !removal.keepsWidgets {
                    defaults?.set(UUID().uuidString, forKey: "widgetPushGeneration")
                    if !removalPending { defaults?.removeObject(forKey: "registrationOrigin") }
                }
            } catch {
                syncFailed = true
            }
            changed()
            // A post that finished during the removal noted a registration the backend no longer holds.
            defaults?.removeObject(forKey: RegistrationRules.fingerprintKey)
            // Register again if the user turned alerts back on during the removal request.
            if canRegister { SharedLocationUpdater.refreshNotificationRegistration() }
        }
    }

    /// `known`: the backend held this registration already, and only its
    /// fix moved; the Live Activity tokens it holds need not be sent again.
    func registrationFinished(success: Bool, origin: URL, token: String, at coordinate: CLLocationCoordinate2D, known: Bool = false) {
        let failed = syncFailed
        syncFailed = !success
        // Recorded again because a removal that ran meanwhile cleared it, and
        // the server now holds this registration.
        if success {
            registrationWillBegin(origin: origin)
            SharedLiveActivities.sync(force: !known)
            SharedStormProximity.registered(known: known)
        }
        // Remove the new registration if alerts were turned off, or the
        // deployment changed, while the POST was running.
        if !canRegister {
            unregister()
        } else if success && coverageCheckPending {
            coverageCheckPending = false
            checkCoverage(origin: origin, token: token, at: coordinate)
        }
        // Only a change redraws the map and settings: CarPlay posts about a
        // fix a second while driving.
        if syncFailed != failed { changed() }
    }

    /// Tells the user when the alerts do not reach where the phone is. Asked
    /// once, after the registration that follows turning them on: the route
    /// wants a registered token. The alerts stay on, for when the user moves
    /// into a domain; an answer that does not say shows nothing.
    private func checkCoverage(origin: URL, token: String, at coordinate: CLLocationCoordinate2D) {
        guard let request = NotificationCoverage.request(api: origin, token: token,
                                                         latitude: coordinate.latitude, longitude: coordinate.longitude) else { return }
        Task {
            guard let (data, response) = try? await URLSession.meteocool.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  NotificationCoverage.outside(data) == true,
                  enabled else { return }
            let alert = UIAlertController(title: NSLocalizedString("notifications_outside_title", comment: "settings"),
                                          message: NSLocalizedString("notifications_outside", comment: "settings"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("mute_ok", comment: "settings"), style: .default))
            Self.topViewController()?.present(alert, animated: true)
        }
    }

    /// What is on screen in the app's foreground window, to present over.
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    func registrationFailed() {
        // Asked for by a ground report, with no alert to miss.
        guard enabled && authorized else { return }
        pushToken = nil
        syncFailed = true
        changed()
    }

    func registrationSyncFailed() {
        guard !syncFailed else { return }
        syncFailed = true
        changed()
    }

    func clearNotifications() {
        Task { try? await UNUserNotificationCenter.current().setBadgeCount(0) }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    func clearNotifications(matching deliveryID: String?) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let ids = NotificationDelivery.identifiers(in: delivered.map(\.request), deliveryID: deliveryID)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        if ids.count == delivered.count { try? await center.setBadgeCount(0) }
    }

    func setToken(token: String) {
        // Asked for by a ground report while alerts are off: held for this
        // launch, neither stored nor registered, so there is nothing to remove.
        guard enabled && authorized else {
            unregisteredToken = token
            return
        }
        pushToken = token
        defaults?.set(token, forKey: "pushToken")
        if canRegister {
            SharedLocationUpdater.refreshNotificationRegistration()
        } else {
            unregister()
        }
    }

    func getToken() -> String? { pushToken }

    private var unregisteredToken: String?
    /// This launch's token, whether or not alerts are on (`GroundReports`).
    var reportToken: String? { pushToken ?? unregisteredToken }

    private func changed() {
        NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
    }

    // The completion-handler forms, not the async ones: UIKit's handler for
    // a tapped notification must be called on the main thread. The async
    // form had Swift call it on the cooperative pool, which crashed the app on
    // every tap (`_performBlockAfterCATransactionCommitSynchronizes:`), and a
    // main-actor async form does not compile because the UserNotifications
    // types are not Sendable. Each handler is called once, on the main actor.

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        nonisolated(unsafe) let completionHandler = completionHandler
        Task { @MainActor in completionHandler(self.foregroundPresentation()) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        nonisolated(unsafe) let completionHandler = completionHandler
        Task { @MainActor in
            (UIApplication.shared.delegate as? AppDelegate)?.acknowledgeNotification(retry: true, from: "notification")
            completionHandler()
        }
    }

    /// Shows nothing while the map is on screen: the user is already looking
    /// at the weather. The alert is still acknowledged, because the server
    /// sends the next one only after this one counts as seen.
    /// CarPlay alone does not count as the app being open: the driver still
    /// gets the alert.
    private func foregroundPresentation() -> UNNotificationPresentationOptions {
        guard enabled else { return [] }
        let mapOnScreen = UIApplication.shared.connectedScenes.contains {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }
        guard mapOnScreen else { return [.banner, .sound, .list] }
        (UIApplication.shared.delegate as? AppDelegate)?.acknowledgeNotification(retry: true, from: "foreground")
        return []
    }
}
