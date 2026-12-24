import ActivityKit
import UIKit

// Only APNs registration and HTTP responses are substituted. The manager,
// ActivityKit state, payload serialization and URLSession run unchanged.
@MainActor final class LiveActivityNotificationState {
    var enabled = true
    var token = String(repeating: "a", count: 64)
    /// Whether APNs has answered this launch yet.
    var delivered = true
    func getToken() -> String? { delivered ? token : nil }
}
@MainActor let SharedNotificationManager = LiveActivityNotificationState()

/// The app's session (`Shared/UserAgent.swift`), through this check's
/// transport: `URLProtocol.registerClass` reaches only `URLSession.shared`.
extension URLSession {
    static let meteocool: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [LiveActivityTransport.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration)
    }()
}

final class LiveActivityTransport: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var stored: Data?
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var failNext = false
    nonisolated(unsafe) static var hold = false
    nonisolated(unsafe) static var held: (() -> Void)?

    static var count: Int { lock.withLock { bodies.count } }
    static var saved: Data? { lock.withLock { stored } }
    /// What went to the storm activity's route, in order.
    static var storm: [NSDictionary] {
        lock.withLock {
            zip(paths, bodies).filter { $0.0 == "/v3/mobile/storm_activity" }
                .compactMap { (try? JSONSerialization.jsonObject(with: $0.1)) as? NSDictionary }
        }
    }
    static func reset() {
        lock.withLock {
            bodies = []
            paths = []
            stored = nil
            status = 200
            failNext = false
            hold = false
            held = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let (status, fail, hold) = Self.lock.withLock {
            Self.bodies.append(body)
            Self.paths.append(request.url?.path ?? "")
            let fail = Self.failNext
            Self.failNext = false
            if !fail && (200..<300).contains(Self.status) { Self.stored = body }
            return (Self.status, fail, Self.hold)
        }
        if fail {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let reply = { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"success":true}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if hold { Self.lock.withLock { Self.held = reply } } else { reply() }
    }
    override func stopLoading() {}
}

@main struct LiveActivityManagerCheck {
    @MainActor static func waitFor(_ message: String, seconds: Double = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        precondition(condition(), message)
        // Let URLSession deliver completion to the manager before the next event.
        try await Task.sleep(for: .milliseconds(50))
    }

    @MainActor static func main() async throws {
        setenv("MC_TEST_API_URL", "http://127.0.0.1:18765/", 1)
        precondition(URLProtocol.registerClass(LiveActivityTransport.self))
        defer { URLProtocol.unregisterClass(LiveActivityTransport.self) }

        // What an earlier run of this check left as accepted.
        let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
        defaults?.removeObject(forKey: "liveActivitySynced")
        defaults?.removeObject(forKey: "liveActivitySyncedAt")
        for key in ["stormActivitySynced", "stormActivitySyncedAt", "stormActivityOffered", StormApproachRules.enabledKey, "pushToken"] {
            defaults?.removeObject(forKey: key)
        }
        let environment = MeteocoolEnvironment.current
        defer { MeteocoolEnvironment.select(environment) }
        MeteocoolEnvironment.select(.staging)

        // The backend recreated the registration; the unchanged token payload
        // must be uploaded again even after the forced resend loses its connection.
        let manager = LiveActivityManager()
        manager.sync()
        try await waitFor("initial token upload") { LiveActivityTransport.count == 1 }
        precondition(LiveActivityTransport.lock.withLock { LiveActivityTransport.paths } == ["/v3/mobile/live_activity"])
        let first = try JSONSerialization.jsonObject(with: LiveActivityTransport.saved!) as! [String: Any]
        precondition(Set(first.keys) == ["token", "enabled", "startToken", "activityToken"], "the rain's body")
        // A cold launch or wake sends nothing the backend already holds.
        LiveActivityManager().sync()
        try await Task.sleep(for: .milliseconds(200))
        precondition(LiveActivityTransport.count == 1, "a relaunch must not upload unchanged tokens again")
        let original = try JSONSerialization.jsonObject(with: LiveActivityTransport.saved!) as! NSDictionary
        LiveActivityTransport.lock.withLock {
            LiveActivityTransport.stored = nil
            LiveActivityTransport.failNext = true
        }
        manager.sync(force: true)
        try await waitFor("failed forced resend") { LiveActivityTransport.count == 2 }
        try await waitFor("unchanged tokens must retry automatically") { LiveActivityTransport.count == 3 }
        let restored = try JSONSerialization.jsonObject(with: LiveActivityTransport.saved!) as! NSDictionary
        precondition(restored == original, "retry must restore the backend registration")
        manager.sync()
        try await Task.sleep(for: .milliseconds(100))
        precondition(LiveActivityTransport.count == 3, "successful uploads must still be deduplicated")

        // A delayed retry reads current registration state, not the failed request's payload.
        LiveActivityTransport.lock.withLock { LiveActivityTransport.failNext = true }
        manager.sync(force: true)
        try await waitFor("second failed resend") { LiveActivityTransport.count == 4 }
        SharedNotificationManager.token = String(repeating: "b", count: 64)
        try await waitFor("retry with current device token") { LiveActivityTransport.count == 5 }
        let current = try JSONSerialization.jsonObject(with: LiveActivityTransport.saved!) as! [String: Any]
        precondition(current["token"] as? String == SharedNotificationManager.token)
        precondition(current["activityToken"] is NSNull, "retry must not invent a running activity")

        // Re-registration while a request is in flight preserves the forced resend.
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.hold = true }
        manager.sync(force: true)
        try await waitFor("held token upload") { LiveActivityTransport.lock.withLock { LiveActivityTransport.held != nil } }
        manager.sync(force: true)
        precondition(LiveActivityTransport.count == 1, "uploads must remain serialized")
        let reply = LiveActivityTransport.lock.withLock {
            LiveActivityTransport.hold = false
            let reply = LiveActivityTransport.held
            LiveActivityTransport.held = nil
            return reply
        }
        reply?()
        try await waitFor("queued forced resend") { LiveActivityTransport.count == 2 }

        // Validation errors and an unregistered device need another external
        // event, not a repeating request with the same rejected payload.
        for status in [404, 422] {
            LiveActivityTransport.reset()
            LiveActivityTransport.lock.withLock { LiveActivityTransport.status = status }
            manager.sync(force: true)
            try await waitFor("rejected token upload") { LiveActivityTransport.count == 1 }
            try await Task.sleep(for: .milliseconds(1200))
            precondition(LiveActivityTransport.count == 1, "HTTP \(status) must not retry automatically")
            LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 200 }
            manager.sync()
            try await waitFor("failed uploads must not remain cached") { LiveActivityTransport.count == 2 }
        }

        // Bound repeated server failures; foreground entry resumes recovery.
        manager.start()
        try await Task.sleep(for: .milliseconds(100))
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 503 }
        manager.sync(force: true)
        try await waitFor("three delayed retries", seconds: 9) { LiveActivityTransport.count == 4 }
        try await Task.sleep(for: .milliseconds(8200))
        precondition(LiveActivityTransport.count == 4, "retry attempts must be bounded")
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 200 }
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await waitFor("foreground must retry pending tokens") { LiveActivityTransport.count == 5 }

        // A changed token gets its own retries after the old payload exhausted them.
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 503 }
        manager.sync(force: true)
        try await waitFor("exhaust retries before token change", seconds: 9) { LiveActivityTransport.count == 4 }
        SharedNotificationManager.token = String(repeating: "c", count: 64)
        LiveActivityTransport.lock.withLock {
            LiveActivityTransport.status = 200
            LiveActivityTransport.failNext = true
        }
        manager.sync()
        try await waitFor("changed token's failed upload") { LiveActivityTransport.count == 5 }
        try await waitFor("changed token must retry after the old budget ran out") { LiveActivityTransport.count == 6 }
        let recovered = try JSONSerialization.jsonObject(with: LiveActivityTransport.saved!) as! [String: Any]
        precondition(recovered["token"] as? String == SharedNotificationManager.token)

        precondition(LiveActivityTransport.storm.isEmpty, "storm proximity mode off: nothing about it is sent")

        try await storm(manager, defaults!)

        // Disabling notifications cancels the pending retry.
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 503 }
        manager.sync(force: true)
        try await waitFor("pending retry before disabling") { LiveActivityTransport.count == 1 }
        SharedNotificationManager.enabled = false
        manager.settingChanged()
        try await Task.sleep(for: .milliseconds(1200))
        precondition(LiveActivityTransport.count == 1, "disabled notifications must not keep retrying")
        print("Live Activity token recovery, serialization and retry checks passed, the storm activity's too")
    }

    /// The storm activity's tokens: only while its mode is on, by the rain's
    /// rules, and `enabled: false` once when it goes off.
    @MainActor static func storm(_ manager: LiveActivityManager, _ defaults: UserDefaults) async throws {
        let device = SharedNotificationManager.token
        func body(_ enabled: Bool, start: Any = NSNull()) -> NSDictionary {
            ["token": device, "enabled": enabled, "startToken": start, "activityToken": NSNull()]
        }
        func expect(_ count: Int, _ message: String) async throws {
            try await waitFor(message) { LiveActivityTransport.storm.count >= count }
            try await Task.sleep(for: .milliseconds(100))
            precondition(LiveActivityTransport.storm.count == count, "\(message): \(LiveActivityTransport.storm)")
        }

        // Its own manager, allowed whatever this simulator says of Live Activities.
        let storm = StormActivityManager { true }
        LiveActivityTransport.reset()
        storm.startToken = "ab12"
        storm.sync(force: true)
        try await expect(0, "the mode is off: not even a registration sends anything")
        defaults.set(true, forKey: StormApproachRules.enabledKey)
        storm.settingChanged()
        try await expect(1, "turning the mode on sends its tokens")
        precondition(LiveActivityTransport.storm[0] == body(true, start: "ab12"), "\(LiveActivityTransport.storm)")
        storm.sync()
        let relaunched = StormActivityManager { true }
        relaunched.startToken = "ab12"
        relaunched.sync()
        try await expect(1, "unchanged tokens are not sent again")
        LiveActivityTransport.lock.withLock { LiveActivityTransport.failNext = true }
        storm.sync(force: true)
        try await expect(3, "a lost forced resend is retried")
        precondition(LiveActivityTransport.storm[2] == LiveActivityTransport.storm[0])

        // Launched by the push that started an activity, before APNs has
        // answered: the token stored at an earlier launch names the phone.
        LiveActivityTransport.reset()
        SharedNotificationManager.delivered = false
        relaunched.startToken = nil
        defaults.set(device, forKey: "pushToken")
        relaunched.applicationBecameActive()
        try await expect(0, "no start token yet: null would wipe the backend's")
        // The rain's go by the same rule; its activities cannot be allowed here.
        precondition(!ActivityTokenSync.maySend(enabled: true, startToken: nil) && ActivityTokenSync.maySend(enabled: false, startToken: nil)
                     && ActivityTokenSync.maySend(enabled: true, startToken: "ab12"))
        defaults.removeObject(forKey: "pushToken")
        relaunched.startToken = "cd34"
        relaunched.sync()
        try await expect(0, "never registered: nothing to name the phone by")
        defaults.set(device, forKey: "pushToken")
        relaunched.sync()
        try await expect(1, "the stored token is as good")
        precondition(LiveActivityTransport.storm[0] == body(true, start: "cd34"), "\(LiveActivityTransport.storm)")
        SharedNotificationManager.delivered = true
        defaults.removeObject(forKey: "pushToken")

        // The app opened: unchanged tokens go out again only while an
        // activity runs, whose end may have been missed. None can run here.
        relaunched.applicationBecameActive()
        try await expect(1, "no activity runs: nothing to ask about")
        let tokens = ActivityTokenSync(path: "v3/mobile/storm_activity", syncedKey: "stormActivitySynced",
                                       body: { _ in body(true, start: "cd34") as? [String: Any] })
        tokens.resume()
        try await expect(1, "already accepted")
        tokens.resume(force: true)
        try await expect(2, "one runs: sent again")

        // Refused: not asked again until something else happens.
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 404 }
        storm.sync(force: true)
        try await Task.sleep(for: .milliseconds(1300))
        try await expect(1, "HTTP 404 must not retry automatically")
        LiveActivityTransport.lock.withLock { LiveActivityTransport.status = 200 }
        storm.sync()
        try await expect(2, "nor stay cached")

        // Off: said once, through a lost request, then nothing.
        LiveActivityTransport.reset()
        LiveActivityTransport.lock.withLock { LiveActivityTransport.failNext = true }
        defaults.set(false, forKey: StormApproachRules.enabledKey)
        storm.settingChanged()
        try await expect(2, "turning the mode off is told")
        precondition(LiveActivityTransport.storm[1] == body(false), "\(LiveActivityTransport.storm)")
        storm.sync(force: true)
        storm.applicationBecameActive()
        StormActivityManager { true }.sync(force: true)
        try await expect(2, "once")

        // Live Activities off while the mode is on: told as the rain's are.
        defaults.set(true, forKey: StormApproachRules.enabledKey)
        let forbidden = StormActivityManager { false }
        forbidden.startToken = "ab12"
        forbidden.sync(force: true)
        try await expect(3, "not allowed")
        precondition(LiveActivityTransport.storm[2] == body(false), "no start token then")

        // The rain's manager passes on a registration and the switches.
        LiveActivityTransport.reset()
        manager.sync(force: true)
        try await expect(1, "a registration sends the storm's tokens with the rain's")
        try await waitFor("the rain's tokens too") { LiveActivityTransport.count == 2 }

        // Another deployment hears nothing of it: the mode is not offered there.
        LiveActivityTransport.reset()
        MeteocoolEnvironment.select(.app)
        try await waitFor("the rain's tokens move") { LiveActivityTransport.count >= 1 }
        try await expect(0, "the storm's do not")
        MeteocoolEnvironment.select(.staging)
        try await expect(1, "and back, they are sent again")
        defaults.removeObject(forKey: StormApproachRules.enabledKey)
        manager.stormModeChanged()
        try await Task.sleep(for: .milliseconds(200))
        LiveActivityTransport.reset()
    }
}
