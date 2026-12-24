import UIKit
import UserNotifications

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    let userDefaults = UserDefaults.init(suiteName: "group.org.frcy.app.meteocool")

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--ui-test-reset") {
            userDefaults?.removePersistentDomain(forName: "group.org.frcy.app.meteocool")
        }
        // UI tests of the native map start on it, past onboarding.
        if ProcessInfo.processInfo.arguments.contains("--native-map") {
            userDefaults?.set(true, forKey: NativeMapView.settingKey)
            userDefaults?.set(true, forKey: "onboardingDone")
        }
        #endif
        #if NATIVE_MAP_DEFAULT
        // A local build made to try the native map (passed on the command
        // line) opens on it until switched off in Settings.
        if userDefaults?.object(forKey: NativeMapView.settingKey) == nil {
            userDefaults?.set(true, forKey: NativeMapView.settingKey)
        }
        #endif
        // Override point for customization after application launch.

        //Settings
        if (userDefaults?.value(forKey: "pushNotification") == nil){
            userDefaults?.setValue(false, forKey: "pushNotification")
        }
        if (userDefaults?.value(forKey: "intensityValue") == nil){
            userDefaults?.setValue(1, forKey: "intensityValue")
            // 0 -> drizzle
            // 1 -> light
            // 2 -> rain
            // 3 -> intense
            // 4 -> hail
        }
        if (userDefaults?.value(forKey: "timeBeforeValue") == nil){
            userDefaults?.setValue(2, forKey: "timeBeforeValue")
            //Value +1 *5 for minutes
        }
        if (userDefaults?.value(forKey: "withDBZ") == nil){
            userDefaults?.setValue(false, forKey: "withDBZ")
        }
        if (userDefaults?.value(forKey: "mapRotation") == nil){
            userDefaults?.setValue(false, forKey: "mapRotation")
        }
        if (userDefaults?.value(forKey: "autoZoom") == nil){
            userDefaults?.setValue(false, forKey: "autoZoom")
        }
        if (userDefaults?.value(forKey: "radarColorMapping") == nil){
            userDefaults?.setValue("classic", forKey: "radarColorMapping")
        }
        // New installs follow the appearance, as on the web.
        if (userDefaults?.value(forKey: "baseLayer") == nil){
            userDefaults?.setValue("system", forKey: "baseLayer")
        }
        // Once per install, move "light", the default before "system"
        // existed, to "system". Most "light" installs never picked it; anyone
        // who did picks it again. Other stored choices are kept.
        if (userDefaults?.bool(forKey: "baseLayerSystemMigrated") != true){
            if (userDefaults?.string(forKey: "baseLayer") == "light"){
                userDefaults?.setValue("system", forKey: "baseLayer")
            }
            userDefaults?.set(true, forKey: "baseLayerSystemMigrated")
        }
        // Replace a stored "satellite" base layer with "system". The web map
        // no longer offers satellite: a stored "satellite" selects nothing in
        // the picker, and the map draws the default layer.
        if (userDefaults?.string(forKey: "baseLayer") == "satellite"){
            userDefaults?.setValue("system", forKey: "baseLayer")
        }

        if let userDefaults {
            userDefaults.set(min(max(userDefaults.integer(forKey: "intensityValue"), 0), 4), forKey: "intensityValue")
            userDefaults.set(min(max(userDefaults.integer(forKey: "timeBeforeValue"), 0), 8), forKey: "timeBeforeValue")
        }
        SharedNotificationManager.refreshAuthorization()
        SharedLiveActivities.start()
        #if DEBUG && targetEnvironment(simulator)
        StormActivityHook.run()
        #endif
        // Follows a rain mute from here on, each time the app comes to the front.
        SharedAlertMute.follow()
        return true
    }

    /// Portrait on a phone, except while the AR storm view is up: the map,
    /// the settings and onboarding are laid out for portrait only, and a sky
    /// full of storms is wider than it is tall. Info.plist lists only
    /// portrait for the iPhone, and this replaces that list at run time.
    /// The page's flight game is landscape only, on any device, and must
    /// agree with `ViewController.supportedInterfaceOrientations`.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if ViewController.isFlying { return .landscape }
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return ARStormViewController.isPresented ? .allButUpsideDown : .portrait
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // The backend has not heard from this phone in a day: background
        // location may have been taken back. Say so, or, still allowed, send
        // where the phone is now.
        if userInfo["location_check"] as? Bool == true {
            Task {
                if LocationPermissionWarning.applies {
                    await LocationPermissionWarning.notifyIfNeeded()
                } else {
                    // The backend has not heard from us, whatever we last sent.
                    SharedLocationUpdater.refreshNotificationRegistration(force: true)
                    // Time for the location to come in and be posted.
                    try? await Task.sleep(for: .seconds(10))
                }
                completionHandler(.newData)
            }
            return
        }
        // `live_activity` asks for a new radar image for the Live Activity,
        // which only the app can download. A clear means the rain is over,
        // which also ends an activity the app started itself.
        let refresh = userInfo["live_activity"] != nil || userInfo["clear_all"] as? Bool == true
        let liveActivity = refresh ? SharedLiveActivities.refresh(force: true) : nil
        guard userInfo["clear_all"] as? Bool == true else {
            guard let liveActivity else {
                completionHandler(.noData)
                return
            }
            Task {
                await liveActivity.value
                completionHandler(.newData)
            }
            return
        }
        let deliveryID = userInfo["delivery_id"] as? String
        Task {
            await SharedNotificationManager.clearNotifications(matching: deliveryID)
            acknowledgeNotification(retry: true, from: "push") { success in
                completionHandler(success ? .newData : .failed)
            }
        }
    }

    func acknowledgeNotification(retry: Bool, from: String, completion: @escaping (Bool) -> Void = { _ in }) {
        // With notifications off there is no registration to acknowledge for,
        // and every return to the foreground would post for nothing.
        guard SharedNotificationManager.enabled else {
            completion(true)
            return
        }
        // A clear push can launch the app in the background, before APNs hands
        // this launch its token. The stored token names the same registration,
        // so the acknowledgement does not have to wait for it.
        guard let token = SharedNotificationManager.getToken() ?? userDefaults?.string(forKey: "pushToken") else {
            if (retry) {
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(4), execute: {
                    self.acknowledgeNotification(retry: false, from: from, completion: completion)
                })
            } else {
                completion(false)
            }
            return
        }

        let locationDict = ["token": token, "from": from] as [String: Any]

        guard let request = NetworkHelper.createJSONPostRequest(dst: "clear_notification", dictionary: locationDict) else {
            completion(false)
            return
        }

        Task {
            do {
                let (data, response) = try await URLSession.meteocool.data(for: request)
                completion(NetworkHelper.checkResponse(data: data, response: response, error: nil) != nil)
            } catch {
                completion(false)
            }
        }
    }
}

extension AppDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { data -> String in
            return String(format: "%02.2hhx", data)
        }.joined()
        SharedNotificationManager.setToken(token: token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        SharedNotificationManager.registrationFailed()
        NSLog("APNs registration failed")
    }
}
