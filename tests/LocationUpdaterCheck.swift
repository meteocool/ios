import UIKit
import CoreLocation

// Stubs for OS permissions, APNs and the optional pressure sensor.
// LocationUpdater, its queue, payload serialization and URLSession run unmodified.
@MainActor let viewController: UIViewController? = nil
@MainActor final class PressureManager {
    func getPressure(completion: @escaping (Float) -> Void) { completion(-1) }
}
@MainActor final class NotificationState {
    var canRegister = true
    var token: String? = String(repeating: "a", count: 64)
    func getToken() -> String? { token }
    var removals = 0
    func unregister() { removals += 1 }
    func registrationWillBegin(origin: URL) {}
    var lastKnown: Bool?
    var allowFailure = false
    var lastSuccess: Bool?
    var syncFailures = 0
    func registrationFinished(success: Bool, origin: URL, token: String, at coordinate: CLLocationCoordinate2D, known: Bool = false) {
        if !allowFailure { precondition(success) }
        lastSuccess = success
        lastKnown = known
    }
    func registrationSyncFailed() { syncFailures += 1 }
}
@MainActor let SharedNotificationManager = NotificationState()
@MainActor final class WidgetsStub {
    func moved(to location: CLLocation) {}
}
@MainActor let SharedWidgets = WidgetsStub()
@MainActor final class LiveActivitiesStub {
    @discardableResult func refresh(force: Bool = false) -> Task<Void, Never>? { nil }
    var stormModeChanges = 0
    func stormModeChanged() { stormModeChanges += 1 }
}
@MainActor let SharedLiveActivities = LiveActivitiesStub()
@MainActor enum LocationPermissionWarning {
    static var reported: String { "always" }
}
/// The app's session (`Shared/UserAgent.swift`), through this check's
/// transport: `URLProtocol.registerClass` reaches only `URLSession.shared`.
extension URLSession {
    static let meteocool: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [DelayedTransport.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration)
    }()
}

final class LocationManagerSpy: CLLocationManager {
    var stops = 0
    var status: CLAuthorizationStatus = .authorizedAlways
    var fix: CLLocation?
    override var authorizationStatus: CLAuthorizationStatus { status }
    override var location: CLLocation? { fix }
    var requested = 0
    override func requestLocation() { requested += 1 }
    override func stopUpdatingLocation() { stops += 1 }
    override func startMonitoringSignificantLocationChanges() {}
    override func stopMonitoringSignificantLocationChanges() {}
}

@MainActor final class LocationObserverSpy: NSObject, LocationObserver {
    var locations: [CLLocation] = []
    func notify(location: CLLocation) { locations.append(location) }
}

// Completes each request after 0.5 s, so the second queued fix expires while
// the first request is still in flight.
final class DelayedTransport: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var count = 0
    nonisolated(unsafe) static var nextStatusCode = 200
    static var requests: Int { lock.withLock { count } }
    nonisolated(unsafe) private static var sent: [[String: Any]] = []
    /// The `stormLog` of every request so far, in order.
    static var stormLogs: [Bool?] { lock.withLock { sent.map { $0["stormLog"] as? Bool } } }
    /// The `intensity` of every request so far, in order.
    static var intensities: [Int?] { lock.withLock { sent.map { $0["intensity"] as? Int } } }
    /// And its `stormProximity`.
    static var stormProximities: [Bool?] { lock.withLock { sent.map { $0["stormProximity"] as? Bool } } }
    private static func body(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { data.append(contentsOf: buffer[..<read]) }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.body(request)
        let status = Self.lock.withLock { () -> Int in
            Self.count += 1
            Self.sent.append(body)
            let code = Self.nextStatusCode
            Self.nextStatusCode = 200
            return code
        }
        let responseBody = status == 200 ? #"{"success":true}"# : #"{"success":false}"#
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@main struct LocationUpdaterCheck {
    @MainActor static func main() async throws {
        setenv("MC_TEST_API_URL", "http://127.0.0.1:18765/", 1)
        precondition(URLProtocol.registerClass(DelayedTransport.self))
        defer { URLProtocol.unregisterClass(DelayedTransport.self) }
        let manager = LocationManagerSpy()
        let updater = LocationUpdater(locationManager: manager)
        updater.carPlayConnected = true
        updater.stopAccurateLocationUpdates()
        precondition(manager.stops == 0, "Phone tracking off must preserve the CarPlay stream")
        updater.carPlayConnected = false
        updater.stopAccurateLocationUpdates()
        precondition(manager.stops == 1, "Stopping after CarPlay disconnect must still work")

        func fix(age: TimeInterval) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 48.1373, longitude: 11.575),
                       altitude: 0, horizontalAccuracy: 10, verticalAccuracy: 10,
                       timestamp: Date(timeIntervalSinceNow: -age))
        }
        updater.postLocation(location: fix(age: 0), pressure: -1)
        updater.postLocation(location: fix(age: 299.8), pressure: -1)
        try await Task.sleep(for: .seconds(1.2))
        precondition(DelayedTransport.requests == 1, "A fix that expires in the queue must not reach transport")
        updater.postLocation(location: fix(age: 0), pressure: -1)
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == 2, "A fresh fix must still be sent after skipping stale work")

        let defaults = updater.userDefaults!
        // Switching the storm log registers again at once, each way, in order.
        // `select` stores the environment; it is put back as found.
        let environment = MeteocoolEnvironment.current
        defer { MeteocoolEnvironment.select(environment) }
        MeteocoolEnvironment.select(.staging)
        let consent = [StormLogRules.enabledKey, StormLogRules.wipePendingKey, StormApproachRules.enabledKey]
        let consented = consent.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(consent, consented) { defaults.set(value, forKey: key) }
        }
        defaults.removeObject(forKey: StormApproachRules.enabledKey)
        manager.fix = fix(age: 0)
        // What a run of this check that failed left as accepted.
        defaults.removeObject(forKey: RegistrationRules.fingerprintKey)
        StormLogConsent.set(true, updater: updater)
        precondition(defaults.bool(forKey: StormLogRules.wipePendingKey), "Turning it on wipes what was logged before")
        StormLogConsent.set(false, updater: updater)
        precondition(!defaults.bool(forKey: StormLogRules.wipePendingKey))
        try await Task.sleep(for: .seconds(1.4))
        precondition(DelayedTransport.stormLogs.suffix(2) == [true, false], "Switching the storm log must register at once")

        // So does switching storm proximity mode, off until it is turned on.
        precondition(DelayedTransport.stormProximities.last == false, "Storm proximity mode is off unless turned on")
        StormProximityConsent.set(true, updater: updater)
        precondition(defaults.bool(forKey: "stormProximityEnabled"))
        StormProximityConsent.set(false, updater: updater)
        precondition(SharedLiveActivities.stormModeChanges == 2, "The storm's Live Activity must hear of each switch")
        try await Task.sleep(for: .seconds(1.4))
        precondition(DelayedTransport.stormProximities.suffix(2) == [true, false], "Switching storm proximity mode must register at once")

        // Elsewhere the log cannot be seen or turned off, so it is never sent as on.
        for other in [MeteocoolEnvironment.app] {
            defaults.set(true, forKey: StormLogRules.enabledKey)
            defaults.set(true, forKey: StormApproachRules.enabledKey)
            MeteocoolEnvironment.select(other)
            updater.refreshNotificationRegistration()
            try await Task.sleep(for: .seconds(0.8))
            precondition(DelayedTransport.stormLogs.last == false, "The storm log is off outside Experimental Features")
            precondition(DelayedTransport.stormProximities.last == false, "Storm proximity mode is off outside Experimental Features")
        }
        MeteocoolEnvironment.select(.staging)

        let keys = ["lat", "lon", "accuracy", "locationTime"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        let observer = LocationObserverSpy()
        updater.addObserver(observer: observer)
        SharedNotificationManager.canRegister = false
        manager.status = .denied
        let priorRemovals = SharedNotificationManager.removals
        updater.locationManagerDidChangeAuthorization(manager)
        precondition(SharedNotificationManager.removals == priorRemovals + 1,
                     "Revocation must request removal even before notification permission has been read")
        let late = CLLocation(latitude: 49, longitude: 12)
        updater.locationManager(manager, didUpdateLocations: [late])
        precondition(observer.locations.isEmpty, "A late fix after revocation must not reach maps or CarPlay")
        precondition(keys.indices.allSatisfy { index in
            (defaults.object(forKey: keys[index]) as? NSNumber) == (saved[index] as? NSNumber)
        }, "A late fix after revocation must not overwrite widget location storage")

        manager.status = .authorizedWhenInUse
        updater.locationManager(manager, didUpdateLocations: [late])
        precondition(observer.locations.count == 1, "Authorized fixes must still reach observers when rain alerts are off")
        precondition(defaults.double(forKey: "lat") == 49 && defaults.double(forKey: "lon") == 12)

        // A launch or wake posts the registration again only when the backend may not hold it.
        let registrationKeys = [RegistrationRules.fingerprintKey, RegistrationRules.atKey, "withDBZ"]
        let savedRegistration = registrationKeys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(registrationKeys, savedRegistration) { defaults.set(value, forKey: key) }
        }
        for key in registrationKeys { defaults.removeObject(forKey: key) }
        SharedNotificationManager.canRegister = true
        manager.fix = fix(age: 0)
        let posted = DelayedTransport.requests
        func refresh(force: Bool = false, expecting count: Int, _ message: String) async throws {
            updater.refreshNotificationRegistration(force: force)
            try await Task.sleep(for: .seconds(0.8))
            precondition(DelayedTransport.requests == posted + count, message)
        }
        try await refresh(expecting: 1, "Nothing recorded: the registration must be posted")
        precondition(SharedNotificationManager.lastKnown == false, "A new backend record must be sent the Live Activity tokens")
        try await refresh(expecting: 1, "A wake with nothing changed must post nothing")
        defaults.set(true, forKey: "withDBZ")
        try await refresh(expecting: 2, "A changed setting must be posted")
        defaults.removeObject(forKey: RegistrationRules.fingerprintKey) // as `unregister` does
        try await refresh(expecting: 3, "A removed registration must be posted again")
        try await refresh(force: true, expecting: 4, "The backend's location check must always be answered")
        precondition(SharedNotificationManager.lastKnown == true, "A known registration's fix alone must not resend the tokens")

        // A changed setting with no fresh fix asks for one, and posts it though the phone has not moved.
        // The same fix again is a repeat, posted only when it was asked for.
        let still = manager.fix!
        func again() -> CLLocation {
            CLLocation(coordinate: still.coordinate, altitude: still.altitude, horizontalAccuracy: still.horizontalAccuracy,
                       verticalAccuracy: still.verticalAccuracy, course: 0, speed: 0, timestamp: Date())
        }
        updater.carPlayConnected = true
        updater.locationManager(manager, didUpdateLocations: [again()])
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == posted + 5, "The stream's first fix must be posted")
        updater.carPlayConnected = false
        defaults.set(false, forKey: "withDBZ")
        manager.fix = nil
        updater.refreshNotificationRegistration()
        precondition(manager.requested == 1, "No fresh fix: one must be asked for")
        updater.carPlayConnected = true
        updater.locationManager(manager, didUpdateLocations: [again()])
        updater.carPlayConnected = false
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == posted + 6, "The fix asked for must be posted, though the phone has not moved")

        // Opening the app before APNs hands this launch its token: the post waits for the token, then goes.
        manager.fix = fix(age: 0)
        SharedNotificationManager.token = nil
        updater.refreshNotificationRegistration(force: true)
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == posted + 6, "No token, nothing to post yet")
        SharedNotificationManager.token = String(repeating: "a", count: 64)
        updater.refreshNotificationRegistration() // as `setToken` does
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == posted + 7, "The token's arrival must post what opening the app asked for")

        // CarPlay's first fix before the token: unsent, so the same fix after it is no repeat.
        SharedNotificationManager.token = nil
        updater.carPlayConnected = true
        updater.locationManager(manager, didUpdateLocations: [again()])
        SharedNotificationManager.token = String(repeating: "a", count: 64)
        updater.locationManager(manager, didUpdateLocations: [again()])
        updater.carPlayConnected = false
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == posted + 8, "A fix never sent must not make the next one a repeat")

        // Notification settings registration sync regressions.
        let savedIntensity = defaults.object(forKey: "intensityValue")
        defer { defaults.set(savedIntensity, forKey: "intensityValue") }
        SharedNotificationManager.canRegister = true
        SharedNotificationManager.token = String(repeating: "a", count: 64)
        let syncBase = DelayedTransport.requests

        defaults.set(1, forKey: "intensityValue")
        manager.fix = still
        updater.refreshNotificationRegistration(force: true)
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 1 && DelayedTransport.intensities.last == 20,
                     "Initial registration must send 20 dBZ")

        // (a) Changing intensityValue to 4 (41 dBZ) with no cached fix requests one and posts 41 dBZ when a stationary fix arrives.
        let requestedBefore = manager.requested
        manager.fix = nil
        defaults.set(4, forKey: "intensityValue")
        updater.refreshNotificationRegistration()
        precondition(manager.requested == requestedBefore + 1, "No cached fix must request a location")
        updater.carPlayConnected = true
        updater.locationManager(manager, didUpdateLocations: [again()])
        updater.carPlayConnected = false
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 2 && DelayedTransport.intensities.last == 41,
                     "Arriving stationary fix must post updated intensity 41 dBZ")

        // (b) Stationary didUpdateLocations after changing intensityValue (with lastPostedLocation set) posts 41 dBZ.
        defaults.set(1, forKey: "intensityValue")
        manager.fix = still
        updater.refreshNotificationRegistration()
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 3 && DelayedTransport.intensities.last == 20,
                     "Re-registering at intensity 1 must send 20 dBZ")
        defaults.set(4, forKey: "intensityValue")
        updater.locationManager(manager, didUpdateLocations: [again()])
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 4 && DelayedTransport.intensities.last == 41,
                     "Stationary fix after changing intensityValue must post 41 dBZ even with lastPostedLocation set")

        // (c) didFailWithError while pendingRegistrationLocation is set clears fingerprint and calls registrationSyncFailed().
        precondition(defaults.string(forKey: RegistrationRules.fingerprintKey) != nil,
                     "Registration fingerprint must be stored before failed location fetch")
        defaults.set(1, forKey: "intensityValue")
        manager.fix = nil
        let syncFailuresBefore = SharedNotificationManager.syncFailures
        let requestedBeforeFail = manager.requested
        updater.refreshNotificationRegistration()
        precondition(manager.requested == requestedBeforeFail + 1, "Missing fix must request a location")
        updater.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        precondition(defaults.string(forKey: RegistrationRules.fingerprintKey) == nil,
                     "Failed pending registration location must clear fingerprint")
        precondition(SharedNotificationManager.syncFailures == syncFailuresBefore + 1,
                     "Failed pending registration location must call registrationSyncFailed()")
        updater.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        precondition(SharedNotificationManager.syncFailures == syncFailuresBefore + 1,
                     "Non-pending location error must not call registrationSyncFailed() again")

        // (d) Changing intensityValue 1 -> 4 (HTTP 500) then reverting 4 -> 1 still posts 20 dBZ.
        manager.fix = still
        defaults.set(1, forKey: "intensityValue")
        updater.refreshNotificationRegistration()
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 5 && DelayedTransport.intensities.last == 20,
                     "Baseline registration at 20 dBZ must succeed")
        SharedNotificationManager.allowFailure = true
        DelayedTransport.lock.withLock { DelayedTransport.nextStatusCode = 500 }
        defaults.set(4, forKey: "intensityValue")
        updater.refreshNotificationRegistration()
        try await Task.sleep(for: .seconds(0.8))
        SharedNotificationManager.allowFailure = false
        precondition(DelayedTransport.requests == syncBase + 6 && DelayedTransport.intensities.last == 41,
                     "Failed update must have attempted 41 dBZ")
        precondition(SharedNotificationManager.lastSuccess == false, "HTTP 500 must report failure")
        precondition(defaults.string(forKey: RegistrationRules.fingerprintKey) == nil,
                     "Failed update must leave fingerprint cleared")
        defaults.set(1, forKey: "intensityValue")
        updater.refreshNotificationRegistration()
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == syncBase + 7 && DelayedTransport.intensities.last == 20,
                     "Reverting intensityValue 4 -> 1 after failed 1 -> 4 must still post 20 dBZ")

        // (e) Rapid 1 -> 4 -> 1 revert while T0 is in flight must still send 20 dBZ last.
        let revertBase = DelayedTransport.requests
        updater.postLocation(location: again(), pressure: -1) // T0 (20 dBZ) in flight
        defaults.set(4, forKey: "intensityValue")
        updater.refreshNotificationRegistration() // T1 (41 dBZ) queued behind T0
        defaults.set(1, forKey: "intensityValue")
        updater.refreshNotificationRegistration() // T2 (20 dBZ) queued behind T1
        try await Task.sleep(for: .seconds(2.1))
        precondition(DelayedTransport.requests == revertBase + 3,
                     "Rapid 1 -> 4 -> 1 revert while T0 is in flight must queue all 3 posts")
        precondition(DelayedTransport.intensities.suffix(3) == [20, 41, 20],
                     "Rapid 1 -> 4 -> 1 revert must finish with 20 dBZ")

        // (f) Duplicate stationary fixes during an in-flight !registrationIsCurrent post must not flood post_location.
        let dupBase = DelayedTransport.requests
        updater.postLocation(location: again(), pressure: -1) // T1 (20 dBZ) in flight
        defaults.set(4, forKey: "intensityValue")
        for _ in 0..<5 {
            updater.locationManager(manager, didUpdateLocations: [again()])
        }
        try await Task.sleep(for: .seconds(1.5))
        precondition(DelayedTransport.requests == dupBase + 2 && DelayedTransport.intensities.suffix(2) == [20, 41],
                     "Stationary fixes while a settings sync is already queued/in flight must not duplicate post_location")

        // (g) didFailWithError after canRegister becomes false must not report a sync failure.
        defaults.set(1, forKey: "intensityValue")
        manager.fix = nil
        let failuresBeforeDisabled = SharedNotificationManager.syncFailures
        updater.refreshNotificationRegistration()
        SharedNotificationManager.canRegister = false
        updater.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        precondition(SharedNotificationManager.syncFailures == failuresBeforeDisabled,
                     "Location failure after alerts are disabled must not call registrationSyncFailed()")
        SharedNotificationManager.canRegister = true

        // (h) Expired-fix retry must be skipped when a newer post T2 is already queued.
        let expBase = DelayedTransport.requests
        let reqBeforeExp = manager.requested
        manager.fix = nil
        updater.postLocation(location: fix(age: 0), pressure: -1) // T0 (20 dBZ) in flight
        defaults.set(4, forKey: "intensityValue")
        updater.postLocation(location: fix(age: 299.8), pressure: -1) // T1 expires behind T0
        updater.postLocation(location: fix(age: 0), pressure: -1) // T2 newer fresh post
        try await Task.sleep(for: .seconds(1.6))
        precondition(manager.requested == reqBeforeExp,
                     "Expired fix behind a newer queued post must not request a location")
        precondition(DelayedTransport.requests == expBase + 2 && DelayedTransport.intensities.last == 41,
                     "Newer queued post must still send 41 dBZ after skipping expired work")

        print("CarPlay ownership, delayed queue, storm log and storm proximity switches, revoked location, registration skip and settings sync checks passed")
    }
}
