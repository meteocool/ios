import UIKit
import CoreLocation

@MainActor protocol LocationObserver: AnyObject {
    func notify(location: CLLocation)
}

@MainActor let SharedLocationUpdater = LocationUpdater.init()

// @preconcurrency is safe here: CLLocationManager calls its delegate on the
// queue it was created on, and that is always the main queue in this app.
@MainActor class LocationUpdater: NSObject, @preconcurrency CLLocationManagerDelegate {
    /// location manager instace we're wrapping
    private let locationManager: CLLocationManager
    /// pressure manager object
    private let pressure: PressureManager = PressureManager()
    private let observers = NSHashTable<AnyObject>.weakObjects()

    // accurate location updates are/were enabled before suspend
    private var accurateLocationUpdatesEnabled: Bool = false

    /// True while the CarPlay screen is connected (set by `CarPlaySceneDelegate`).
    ///
    /// When the app leaves the foreground it normally switches to
    /// significant-change updates, which move the map about once a kilometre.
    /// With CarPlay connected the phone is often locked and the car screen is
    /// the one in use, so accurate updates keep running.
    var carPlayConnected: Bool = false

    // the last location reported to the backend
    private var lastPostedLocation: CLLocation?
    /// A forced refresh found no APNs token yet (`refreshNotificationRegistration`).
    private var forcePending = false
    /// A registration refresh asked Core Location for a fresh fix.
    private var pendingRegistrationLocation = false
    /// Tracks queued/in-flight registration posts so stationary fixes do not spam duplicates
    /// and newer queued posts suppress stale expired-fix retries and fingerprint writes.
    private var inFlightFingerprint: String?
    private var latestQueuedFingerprint: String?
    private var postGeneration = 0
    private var postTask: Task<Void, Never>?

    /// default accuracy for monitoring significant location changes
    private let backgroundAccuracy = kCLLocationAccuracyKilometer

    private var authorizationCallbacks: [(Bool, Error?) -> Void] = []

    /// constructor
    init(locationManager: CLLocationManager = CLLocationManager()) {
        self.locationManager = locationManager
        super.init()
        locationManager.delegate = self
        printAuthorizationStatus()
    }

    var authorizationStatus: CLAuthorizationStatus { locationManager.authorizationStatus }

    func printAuthorizationStatus() { updateBackgroundMonitoring() }

    func requestAuthorization(_ completion: @escaping (Bool, Error?) -> Void) {
        switch authorizationStatus {
        case .notDetermined:
            authorizationCallbacks.append(completion)
            if authorizationCallbacks.count == 1 { locationManager.requestWhenInUseAuthorization() }
        case .authorizedWhenInUse, .authorizedAlways:
            startAccurateLocationUpdates()
            completion(true, nil)
        default:
            completion(false, nil)
        }
    }

    func requestBackgroundAuthorization() {
        guard authorizationStatus == .authorizedWhenInUse else { return }
        locationManager.requestAlwaysAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        guard status != .notDetermined else { return }
        let granted = status == .authorizedWhenInUse || status == .authorizedAlways
        let completions = authorizationCallbacks
        authorizationCallbacks.removeAll()
        if granted {
            startAccurateLocationUpdates()
        } else {
            pendingRegistrationLocation = false
            locationManager.stopUpdatingLocation()
            lastPostedLocation = nil
            userDefaults?.set(false, forKey: "autoZoom")
        }
        updateBackgroundMonitoring()
        completions.forEach { $0(granted, nil) }
        if granted {
            refreshNotificationRegistration()
        } else {
            SharedNotificationManager.unregister()
        }
        NotificationCenter.default.post(name: NSNotification.Name("SettingsChanged"), object: nil)
    }

    func updateBackgroundMonitoring() {
        let enabled = userDefaults?.bool(forKey: "pushNotification") == true
        if enabled && authorizationStatus == .authorizedAlways {
            startSignificantChangeLocationUpdates()
        } else {
            locationManager.stopMonitoringSignificantLocationChanges()
            locationManager.allowsBackgroundLocationUpdates = carPlayConnected
        }
    }

    /// Posts the registration with the current fix, or asks for one. Not
    /// again while the backend holds the same one (`RegistrationRules`)
    /// unless `force`d: every launch and wake asks.
    func refreshNotificationRegistration(force: Bool = false) {
        updateBackgroundMonitoring()
        guard SharedNotificationManager.canRegister else {
            pendingRegistrationLocation = false
            return
        }
        let force = force || forcePending
        if !force, registrationIsCurrent { return }
        // Before APNs hands this launch its token nothing can be posted:
        // `setToken`'s refresh, when it comes, is forced instead, and finds
        // the fix asked for here.
        forcePending = force && SharedNotificationManager.getToken() == nil
        if let location = getCurrentLocation() {
            pendingRegistrationLocation = false
            postLocation(location: location, pressure: -1)
        } else if authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse {
            // The fix asked for is posted, though the phone has not moved since the last.
            pendingRegistrationLocation = true
            lastPostedLocation = nil
            locationManager.requestLocation()
        }
    }

    // =============== Observer pattern ===========
    func addObserver(observer: LocationObserver) {
        observers.add(observer)
    }
    
    let userDefaults = UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")

    // executed when the user taps the locate-me button
    func requestLocation(observer: LocationObserver, explicit: Bool) {
        if (explicit) {
            if (authorizationStatus == .notDetermined) {
                requestAuthorization({(_,_) in
                    if self.authorizationStatus == .authorizedAlways || self.authorizationStatus == .authorizedWhenInUse {
                        self.requestLocation(observer: observer, explicit: false)
                    }
                })
            }
            if (authorizationStatus == .denied || authorizationStatus == .restricted) {
                let alertController = UIAlertController(title: NSLocalizedString("location_permission_required",comment: "Alerts"), message: NSLocalizedString("location_permission_general",comment: "Alerts"), preferredStyle: .alert)
                alertController.addAction(UIAlertAction(title: NSLocalizedString("Change in Settings",comment: "Alerts"), style: .default, handler: {_ in
                    if let url = NSURL(string: UIApplication.openSettingsURLString) as URL? {
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    }
                }))
                userDefaults?.setValue(false, forKey: "autoZoom")
                alertController.addAction(UIAlertAction(title: NSLocalizedString("Dismiss",comment: "Alerts"), style: .default))

                let keyWindow = viewController?.view.window
                var rootViewController = keyWindow?.rootViewController
                if let navigationController = rootViewController as? UINavigationController {
                    rootViewController = navigationController.viewControllers.first
                }
                if let tabBarController = rootViewController as? UITabBarController {
                    rootViewController = tabBarController.selectedViewController
                }
                rootViewController?.present(alertController, animated: true, completion: nil)
            }
        }

        if let location = getCurrentLocation() {
            observer.notify(location: location)
        } else if authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse {
            locationManager.requestLocation()
        }
    }

    // =============== Notification center callbacks ==========
    @objc func willResignActive() {
        if carPlayConnected {
            return
        }
        if (accurateLocationUpdatesEnabled) {
            self.locationManager.stopUpdatingLocation()
        }
        locationManager.desiredAccuracy = backgroundAccuracy
        updateBackgroundMonitoring()
    }

    @objc func willEnterForeground() {
        updateBackgroundMonitoring()
        if (accurateLocationUpdatesEnabled) {
            startAccurateLocationUpdates()
        }
    }

    // setters to change between various location modes
    func startSignificantChangeLocationUpdates() {
        self.locationManager.allowsBackgroundLocationUpdates = true
        self.locationManager.startMonitoringSignificantLocationChanges()
    }

    /// - Parameter force: start updates even when the app is not active.
    ///   CarPlay passes true: with the phone locked the app is not "active",
    ///   but the car screen is still in use. Delivery in the background is
    ///   handled by the `location` background mode and
    ///   `allowsBackgroundLocationUpdates`.
    func startAccurateLocationUpdates(force: Bool = false) {
        guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse else { return }
        if !force && UIApplication.shared.applicationState != .active {
            return
        }

        self.locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        self.locationManager.pausesLocationUpdatesAutomatically = true
        self.locationManager.activityType = CLActivityType.other
        self.locationManager.startUpdatingLocation()
        accurateLocationUpdatesEnabled = true
    }

    func stopAccurateLocationUpdates() {
        // Keep updates running for CarPlay, even when the phone UI asks to stop.
        guard !carPlayConnected else { return }
        self.locationManager.stopUpdatingLocation()
        accurateLocationUpdatesEnabled = false
    }

    // delegate method called when new location events are available (background and foreground location)
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        var background = true
        if UIApplication.shared.applicationState == .active {
            background = false
        }

        if authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse,
           let location = locations.last, location.horizontalAccuracy >= 0,
           abs(location.timestamp.timeIntervalSinceNow) < 300 {
            pendingRegistrationLocation = false
            if SharedNotificationManager.canRegister {
                let shouldPost = RegistrationRules.shouldPost(location, after: lastPostedLocation, background: background)
                let syncOnly: Bool
                if shouldPost {
                    syncOnly = false
                } else {
                    let fingerprint = currentFingerprint
                    let alreadyPending = fingerprint != nil
                        && (fingerprint == inFlightFingerprint || fingerprint == latestQueuedFingerprint)
                    syncOnly = !registrationIsCurrent && !alreadyPending
                }
                if shouldPost || syncOnly {
                    // Before the post, which may run at once and forget an unsent fix.
                    self.lastPostedLocation = location
                    // take pressure measurement and send json request
                    pressure.getPressure(completion: {
                        pressure in self.postLocationDeferred(location: location, pressure: pressure, syncOnly: syncOnly) })
                }
            }

            UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")?.setValue(location.coordinate.latitude, forKey: "lat")
            UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")?.setValue(location.coordinate.longitude, forKey: "lon")
            UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")?.setValue(location.horizontalAccuracy, forKey: "accuracy")
            // The widgets take the newer of this and their own location.
            UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")?.setValue(location.timestamp.timeIntervalSince1970, forKey: "locationTime")
            SharedWidgets.moved(to: location)

            // Notify observers in every app state.
            // The CarPlay map is an observer, and it is on screen while the phone is not.
            // The phone's web map holds background fixes back itself, since a
            // JS call wakes its page (`ViewController.notify`).
            for observer in observers.allObjects {
                (observer as? LocationObserver)?.notify(location: location)
            }
            SharedLiveActivities.refresh()
            SharedAlertMute.follow()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        NSLog("CLLocationManager error: \(error)")
        if pendingRegistrationLocation {
            pendingRegistrationLocation = false
            guard SharedNotificationManager.canRegister else { return }
            recordRegistration(nil)
            SharedNotificationManager.registrationSyncFailed()
        }
    }

    // interface methods to the backend
    func postLocationDeferred(location: CLLocation, pressure: Float, syncOnly: Bool = false) {
        postLocation(location: location, pressure: pressure, syncOnly: syncOnly)
    }

    func postLocation(location: CLLocation, pressure: Float, syncOnly: Bool = false) {
        guard SharedNotificationManager.canRegister,
              authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse,
              location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 300 else { return }
        guard let tokenValue = SharedNotificationManager.getToken() else {
            // Not sent: the next fix is posted rather than taken for a repeat of this one.
            lastPostedLocation = nil
            return
        }

        let settings = registrationSettings(token: tokenValue)
        var locationDict = settings
        locationDict.merge([
            "lat": location.coordinate.latitude as Double,
            "lon": location.coordinate.longitude as Double,
            "altitude": location.altitude as Double,
            "accuracy": location.horizontalAccuracy as Double,
            "verticalAccuracy": location.verticalAccuracy as Double,
            "speed": location.speed as Double,
            "course": location.course as Double,
            "pressure": pressure,
            "timestamp": location.timestamp.timeIntervalSince1970 as Double,
        ] as [String: Any]) { _, new in new }

        let origin = NetworkHelper.apiURL
        let fingerprint = RegistrationRules.fingerprint(settings, origin: origin)
        if syncOnly,
           registrationIsCurrent || (fingerprint != nil && (fingerprint == inFlightFingerprint || fingerprint == latestQueuedFingerprint)) {
            return
        }
        // The backend holds this registration already: only its fix is new.
        let known = fingerprint != nil && fingerprint == userDefaults?.string(forKey: RegistrationRules.fingerprintKey)
        guard let request = NetworkHelper.createJSONPostRequest(dst: origin.appendingPathComponent("post_location").absoluteString, dictionary: locationDict) else {
            return
        }

        // Clear synchronously before queueing so a rapid revert (e.g. 1 -> 4 -> 1)
        // while an earlier request is in flight does not see the stale fingerprint
        // and skip posting the reverted value.
        if !known { recordRegistration(nil) }

        postGeneration += 1
        let generation = postGeneration
        latestQueuedFingerprint = fingerprint

        let previous = postTask
        postTask = Task {
            await previous?.value
            // Dropped when the deployment changed while it was queued: the
            // switch registers with the new API on its own.
            guard SharedNotificationManager.canRegister,
                  SharedNotificationManager.getToken() == tokenValue,
                  NetworkHelper.apiURL == origin else {
                if self.postGeneration == generation { self.latestQueuedFingerprint = nil }
                return
            }
            if syncOnly && self.registrationIsCurrent {
                if self.postGeneration == generation { self.latestQueuedFingerprint = nil }
                return
            }
            guard abs(location.timestamp.timeIntervalSinceNow) < 300 else {
                if self.postGeneration == generation {
                    self.latestQueuedFingerprint = nil
                    if !known && !self.pendingRegistrationLocation && !self.registrationIsCurrent {
                        self.refreshNotificationRegistration()
                    }
                }
                return
            }
            self.inFlightFingerprint = fingerprint
            SharedNotificationManager.registrationWillBegin(origin: origin)
            do {
                let (data, response) = try await URLSession.meteocool.data(for: request)
                let success = NetworkHelper.checkResponse(data: data, response: response, error: nil) != nil
                if !success { self.lastPostedLocation = nil }
                if self.inFlightFingerprint == fingerprint { self.inFlightFingerprint = nil }
                if self.postGeneration == generation { self.latestQueuedFingerprint = nil }
                if !success || self.postGeneration == generation || self.latestQueuedFingerprint == fingerprint {
                    self.recordRegistration(success ? fingerprint : nil)
                }
                SharedNotificationManager.registrationFinished(success: success, origin: origin, token: tokenValue, at: location.coordinate,
                                                               known: known)
            } catch {
                self.lastPostedLocation = nil
                if self.inFlightFingerprint == fingerprint { self.inFlightFingerprint = nil }
                if self.postGeneration == generation { self.latestQueuedFingerprint = nil }
                self.recordRegistration(nil)
                SharedNotificationManager.registrationFinished(success: false, origin: origin, token: tokenValue, at: location.coordinate,
                                                               known: known)
            }
        }
    }

    /// What `post_location` says besides the fix: the alerts' settings.
    private func registrationSettings(token: String) -> [String: Any] {
        // Only a language the backend words alerts in: see AlertLanguage.
        let lang = AlertLanguage.current

        let intensityDbzValues = [14,20,26,36,41]

        return [
            "lang": lang,
            // `+ 1` because the slider index is zero-based and its label reads (index + 1) * 5 min.
            // Without it the lead time was one step short, and 0 at the lowest setting.
            // The backend requires `ahead` > 0 and rejects the whole update otherwise.
            // Keep the parentheses: `?? 3+1` parses as `?? 4`, not `(?? 3) + 1`.
            "ahead": (min(max(userDefaults?.integer(forKey: "timeBeforeValue") ?? 2, 0), 8) + 1) * 5,
            "intensity": intensityDbzValues[min(max(userDefaults?.integer(forKey: "intensityValue") ?? 1, 0), 4)] ,
            "source": "ios",
            "experimental": MeteocoolEnvironment.current.hasExperimentalFeatures,
            // Send the same value under both keys: the old backend reads `details`,
            // the v4 backend reads `withDBZ`. The app talks to either one depending
            // on the environment, and each ignores the other's key.
            "details": userDefaults?.bool(forKey: "withDBZ") ?? false,
            "withDBZ": userDefaults?.bool(forKey: "withDBZ") ?? false,
            "token": token,
            // Only Always follows the phone in the background (LocationPermissionWarning).
            "locationPermission": LocationPermissionWarning.reported,
            // Muted alerts (Settings), held back by the backend; null when on.
            "pausedUntil": SharedAlertMute.pausedUntil,
            // Whether the user turned the storm log on. ng keeps the log only
            // while this is true and deletes it once it is false, so switching
            // it registers again at once (StormLogConsent). Only where the log
            // can be seen and turned off; elsewhere it counts as off.
            "stormLog": MeteocoolEnvironment.current.hasExperimentalFeatures
                && userDefaults?.bool(forKey: StormLogRules.enabledKey) == true,
            // The same for storm proximity mode (StormProximityConsent).
            "stormProximity": StormApproachRules.isOn(userDefaults, experimental: MeteocoolEnvironment.current.hasExperimentalFeatures),
            ] as [String: Any]
    }

    /// Fingerprint for the registration that would be posted now.
    /// Before APNs hands this launch its token, the stored one stands in:
    /// it is the same unless APNs changed it, and `setToken` posts then.
    private var currentFingerprint: String? {
        guard let token = SharedNotificationManager.getToken() ?? userDefaults?.string(forKey: "pushToken") else { return nil }
        return RegistrationRules.fingerprint(registrationSettings(token: token), origin: NetworkHelper.apiURL)
    }

    /// Whether the backend holds the registration that would be posted now.
    private var registrationIsCurrent: Bool {
        RegistrationRules.isCurrent(currentFingerprint,
                                    stored: userDefaults?.string(forKey: RegistrationRules.fingerprintKey),
                                    at: userDefaults?.object(forKey: RegistrationRules.atKey) as? Date, now: Date())
    }

    /// Notes the registration the backend accepted; nil forgets it.
    private func recordRegistration(_ fingerprint: String?) {
        userDefaults?.set(fingerprint, forKey: RegistrationRules.fingerprintKey)
        userDefaults?.set(fingerprint == nil ? nil : Date(), forKey: RegistrationRules.atKey)
    }

    func getCurrentLocation() -> CLLocation?{
        guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse,
              let location = locationManager.location, location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 300 else { return nil }
        return location
    }
}
