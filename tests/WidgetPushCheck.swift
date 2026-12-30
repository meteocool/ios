import Foundation

@available(iOS 26, *)
enum WidgetPushCheck {
    @MainActor static func check(origin: URL) async -> [String] {
        let suite = "WidgetPushCheck-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WidgetPushProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var failures: [String] = []
        let token = String(repeating: "a", count: 64)
        let widget = String(repeating: "b", count: 64)
        let now = Date()
        let fixed = WidgetPushPoint(lat: 48.1345, lon: -11.567, threshold: 14)
        let here = WidgetPushPoint(lat: 48.563, lon: 11.567, threshold: 20, current: true)
        let state = WidgetPushProtocol.state
        var permissionReads = 0
        func apply(_ points: [WidgetPushPoint], after seconds: Double = 0, rotated: Bool = false, current: Bool = true,
                   revokeInFlight: Bool = false, device: String? = nil) async {
            let before = state.requests.count
            await WidgetPushSync.apply(defaults: defaults, session: session, origin: origin, token: device ?? token,
                                       widgetToken: rotated ? String(repeating: "c", count: 64) : widget,
                                       points: points, now: now.addingTimeInterval(seconds), permission: {
                                           permissionReads += 1
                                           return !revokeInFlight || state.requests.count == before
                                       }) { current }
        }
        let expected = [WidgetPushPoint(lat: 48.13, lon: -11.57, threshold: 14),
                        WidgetPushPoint(lat: 48.56, lon: 11.57, threshold: 20)]
        await apply([fixed], current: false)
        await apply([])
        await apply([here, fixed, fixed])
        await apply([fixed, here])
        await apply([here, fixed], after: 21599)
        await apply([.missingCurrent(threshold: 20), fixed], after: 21599)
        let first = state.requests.first
        if permissionReads != 2 { failures.append("Recheck permission only after a registration PUT") }
        if state.requests.count != 2 || first?.points != expected || first?.app != WidgetPushAdapter.app
            || first?.token != token || first?.widgetToken != widget {
            failures.append("Retry failed widget PUTs, coalesce successful ones and preserve a temporarily missing current fix")
        }
        await apply([here, fixed], after: 21600)
        await apply([fixed, .missingCurrent(threshold: 20)], after: 43200)
        await apply([fixed], after: 43201, rotated: true)
        await apply([], after: 43202)
        await apply([], after: 43203)
        let sent = state.requests
        if sent.map(\.points) != [expected, expected, expected, [expected[0]], [expected[0]], []]
            || sent.last?.widgetToken != String(repeating: "c", count: 64) || defaults.data(forKey: "widgetPushReceipt") != nil {
            failures.append("Renew six-hour subscriptions, replace changed points and remove the last widget exactly once")
        }
        state.loseNextResponse()
        await apply([fixed])
        await apply([])
        if state.requests.count != sent.count + 2 || state.requests.last?.points != [] {
            failures.append("Remove an initial registration even if the server response was lost")
        }
        await apply([fixed])
        state.loseNextResponse()
        await apply([here])
        await apply([fixed])
        state.loseNextResponse()
        await apply([])
        await apply([fixed])
        if state.requests.suffix(5).map(\.points) != [[expected[0]], [expected[1]], [expected[0]], [], [expected[0]]] {
            failures.append("Restore a previous configuration after an unconfirmed replacement or deletion")
        }
        state.loseNextResponse()
        await apply([here], rotated: true)
        let beforeRemoval = state.requests.count
        await apply([])
        let removals = state.requests.dropFirst(beforeRemoval)
        if removals.contains(where: { !$0.points.isEmpty }) || Set(removals.map(\.widgetToken)) != [widget, String(repeating: "c", count: 64)] {
            failures.append("Remove both possible widget tokens after an unconfirmed rotation")
        }
        for lost in [false, true] {
            let before = state.requests.count
            if lost { state.loseNextResponse() }
            await apply([fixed], revokeInFlight: true)
            if state.requests.dropFirst(before).map(\.points) != [[expected[0]], []] {
                failures.append("Revoking notification permission during a PUT must undo even an unconfirmed registration")
            }
            await apply([])
        }
        await apply([fixed])
        let beforeReset = state.requests.count
        defaults.set(UUID().uuidString, forKey: "widgetPushGeneration")
        await apply([fixed])
        await apply([fixed])
        defaults.set(UUID().uuidString, forKey: "widgetPushGeneration")
        await apply([], device: String(repeating: "d", count: 64))
        let reset = state.requests.dropFirst(beforeReset)
        if reset.map(\.points) != [[expected[0]], []] || reset.last?.token != token {
            failures.append("Host unregister invalidates freshness but keeps the prior device token for cleanup")
        }
        await apply([fixed])
        state.loseNextResponse()
        await apply([here])
        await apply([.missingCurrent(threshold: 20)])
        if state.requests.last?.points != [] {
            failures.append("A missing fix after an unconfirmed switch to current-only must remove the old fixed place")
        }
        let many = (0...23).reversed().map { WidgetPushPoint(lat: Double($0), lon: 0, threshold: 14) }
        if WidgetPushPoint.canonical(many + [.missingCurrent(threshold: 14)]).map(\.lat) != (0..<20).map(Double.init) {
            failures.append("Cap canonical widget subscriptions deterministically")
        }
        return failures
    }
}

@available(iOS 26, *)
private final class WidgetPushProtocol: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [WidgetPushSync.Registration] = []
        var requests: [WidgetPushSync.Registration] { lock.withLock { values } }
        private var loseResponse = false
        func loseNextResponse() { lock.withLock { loseResponse = true } }
        func add(_ registration: WidgetPushSync.Registration) -> Int? {
            lock.withLock {
                values.append(registration)
                defer { loseResponse = false }
                return loseResponse ? nil : (values.count == 1 ? 503 : 200)
            }
        }
    }

    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(contentsOf: buffer.prefix(read))
            }
        }
        guard request.httpMethod == "PUT", request.url?.path == "/v3/mobile/widgets",
              let registration = try? JSONDecoder().decode(WidgetPushSync.Registration.self, from: data) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let code = Self.state.add(registration) else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
