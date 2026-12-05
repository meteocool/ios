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
    func unregister() {}
    func registrationWillBegin(origin: URL) {}
    var lastKnown: Bool?
    func registrationFinished(success: Bool, origin: URL, token: String, at coordinate: CLLocationCoordinate2D, known: Bool = false) {
        precondition(success)
        lastKnown = known
    }
}
@MainActor let SharedNotificationManager = NotificationState()
@MainActor final class WidgetsStub {
    func moved(to location: CLLocation) {}
}
@MainActor let SharedWidgets = WidgetsStub()
@MainActor final class LiveActivitiesStub {
    @discardableResult func refresh(force: Bool = false) -> Task<Void, Never>? { nil }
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
    static var requests: Int { lock.withLock { count } }
    nonisolated(unsafe) private static var sent: [[String: Any]] = []
    /// The `stormLog` of every request so far, in order.
    static var stormLogs: [Bool?] { lock.withLock { sent.map { $0["stormLog"] as? Bool } } }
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
        Self.lock.withLock {
            Self.count += 1
            Self.sent.append(body)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"success":true}"#.utf8))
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
        let consent = [StormLogRules.enabledKey, StormLogRules.wipePendingKey]
        let consented = consent.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(consent, consented) { defaults.set(value, forKey: key) }
        }
        manager.fix = fix(age: 0)
        StormLogConsent.set(true, updater: updater)
        precondition(defaults.bool(forKey: StormLogRules.wipePendingKey), "Turning it on wipes what was logged before")
        StormLogConsent.set(false, updater: updater)
        precondition(!defaults.bool(forKey: StormLogRules.wipePendingKey))
        try await Task.sleep(for: .seconds(1.4))
        precondition(DelayedTransport.stormLogs.suffix(2) == [true, false], "Switching the storm log must register at once")

        // Elsewhere the log cannot be seen or turned off, so it is never sent as on.
        for other in [MeteocoolEnvironment.app] {
            defaults.set(true, forKey: StormLogRules.enabledKey)
            MeteocoolEnvironment.select(other)
            updater.refreshNotificationRegistration()
            try await Task.sleep(for: .seconds(0.8))
            precondition(DelayedTransport.stormLogs.last == false, "The storm log is off outside Experimental Features")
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
        print("CarPlay ownership, delayed queue, storm log switch, revoked location and registration skip checks passed")
    }
}
