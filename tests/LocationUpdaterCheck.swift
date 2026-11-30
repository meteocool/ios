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
    func getToken() -> String? { String(repeating: "a", count: 64) }
    func unregister() {}
    func registrationWillBegin(origin: URL) {}
    func registrationFinished(success: Bool, origin: URL, token: String, at coordinate: CLLocationCoordinate2D) { precondition(success) }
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
    override var authorizationStatus: CLAuthorizationStatus { status }
    override func stopUpdatingLocation() { stops += 1 }
    override func startMonitoringSignificantLocationChanges() {}
    override func stopMonitoringSignificantLocationChanges() {}
    var fix: CLLocation?
    override var location: CLLocation? { fix }
    var requested = 0
    override func requestLocation() { requested += 1 }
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
        for other in [MeteocoolEnvironment.app, .demo] {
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

        // Without a fresh fix the next one registers, though the phone has not moved.
        SharedNotificationManager.canRegister = true
        let still = fix(age: 0)
        updater.locationManager(manager, didUpdateLocations: [still])
        try await Task.sleep(for: .seconds(0.8))
        let before = DelayedTransport.requests
        manager.fix = fix(age: 400)
        StormLogConsent.set(true, updater: updater)
        precondition(manager.requested == 1 && DelayedTransport.requests == before, "A stale fix is asked for again")
        updater.locationManager(manager, didUpdateLocations: [still])
        try await Task.sleep(for: .seconds(0.8))
        precondition(DelayedTransport.requests == before + 1 && DelayedTransport.stormLogs.last == true, "The fix asked for must be posted")
        print("CarPlay ownership, delayed queue, storm log switch and revoked location checks passed")
    }
}
