import Foundation
import UserNotifications
import WidgetKit

struct WidgetPushPoint: Hashable, Codable {
    let lat: Double
    let lon: Double
    let threshold: Double
    var current = false
    var missing = false

    static func missingCurrent(threshold: Double) -> Self {
        Self(lat: 0, lon: 0, threshold: threshold, current: true, missing: true)
    }

    private enum CodingKeys: CodingKey { case lat, lon, threshold }

    static func canonical(_ points: [Self]) -> [Self] {
        let rounded = points.compactMap { point -> Self? in
            guard !point.missing, (-90...90).contains(point.lat), (-180...180).contains(point.lon),
                  RainForecast.thresholds.contains(point.threshold) else { return nil }
            return Self(lat: (point.lat * 100).rounded() / 100, lon: (point.lon * 100).rounded() / 100,
                        threshold: point.threshold)
        }
        let sorted = Set(rounded).sorted { ($0.lat, $0.lon, $0.threshold) < ($1.lat, $1.lon, $1.threshold) }
        return Array(sorted.prefix(20))
    }
}

@available(iOS 26, *)
struct WidgetPushSync: WidgetPushHandler {
    struct Registration: Codable, Equatable {
        let app: String
        let token: String
        let widgetToken: String
        let points: [WidgetPushPoint]
    }

    private static let key = "widgetPushReceipt"

    private struct Receipt: Codable {
        let origin: URL
        let registration: Registration
        let fixed: [WidgetPushPoint]
        let generation: String?
        var sent: Date?
        var previousTokens: Set<String> = []

        var possibleTokens: Set<String> { previousTokens.union([registration.widgetToken]) }

        func recent(at now: Date) -> Bool {
            guard let sent else { return false }
            return (0.0..<(6 * 3600)).contains(now.timeIntervalSince(sent))
        }
    }

    private struct Update {
        var info: WidgetPushInfo?
        var widgets: [WidgetInfo]?
    }

    @MainActor private static var pending: Update?
    @MainActor private static var running = false

    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        Task { @MainActor in await Self.enqueue(Update(info: pushInfo, widgets: widgets)) }
    }

    static func refresh() {
        Task { @MainActor in await enqueue(Update()) }
    }

    @MainActor private static func enqueue(_ update: Update) async {
        if pending == nil || update.info != nil { pending = update }
        guard !running else { return }
        running = true
        defer { running = false }
        while let next = pending {
            pending = nil
            await sync(next)
        }
    }

    private static func latest() async -> Update {
        let info = await WidgetCenter.shared.currentPushInfo
        let widgets = try? await WidgetCenter.shared.currentConfigurations()
        return Update(info: info, widgets: widgets)
    }

    private static func permissionGranted() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return [.authorized, .provisional, .ephemeral].contains(status)
    }

    @MainActor private static func sync(_ update: Update) async {
        guard let defaults = WidgetPushAdapter.defaults else { return }
        let token = WidgetPushAdapter.token
        let origin = WidgetPushAdapter.apiBaseURL
        guard (token != nil && origin != nil && WidgetPushAdapter.enabled) || defaults.data(forKey: key) != nil else { return }
        let allowed = await permissionGranted() && WidgetPushAdapter.enabled
        var points: [WidgetPushPoint] = []
        var target = update
        if allowed, token != nil, origin != nil {
            if target.widgets == nil { target = await latest() }
            guard let widgets = target.widgets, let selected = WidgetPushAdapter.points(for: widgets) else { return }
            points = selected
        }
        guard pending?.info == nil else { return }
        let widgetToken = target.info?.token.map { String(format: "%02x", $0) }.joined()
        await apply(defaults: defaults, session: WidgetPushAdapter.session, origin: origin, token: token,
                    widgetToken: widgetToken, points: points, now: Date(), permission: permissionGranted) {
            WidgetPushAdapter.token == token && WidgetPushAdapter.apiBaseURL == origin
                && (!allowed || WidgetPushAdapter.enabled)
        }
    }

    @MainActor static func apply(defaults: UserDefaults, session: URLSession, origin: URL?, token: String?,
                                 widgetToken: String?, points: [WidgetPushPoint], now: Date,
                                 permission: @MainActor () async -> Bool, isCurrent: () -> Bool) async {
        var saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Receipt.self, from: $0) }
        let generation = defaults.string(forKey: "widgetPushGeneration")
        if saved?.generation != generation { saved?.sent = nil }
        let canonical = WidgetPushPoint.canonical(points)
        let fixed = WidgetPushPoint.canonical(points.filter { !$0.current })
        guard isCurrent() else { return }
        if let prior = saved {
            let previous = prior.registration
            let sameDevice = prior.origin == origin && previous.token == token
            if sameDevice, prior.sent != nil, points.contains(where: \.missing), fixed == prior.fixed,
               fixed.isEmpty || (widgetToken == previous.widgetToken && prior.recent(at: now)) { return }
            if !sameDevice || canonical.isEmpty {
                guard await remove(prior, defaults: defaults, session: session) else { return }
                saved = nil
            }
        }
        guard !canonical.isEmpty, let origin, WidgetPushAdapter.trusted(origin),
              let token, valid(token, max: 192), let widgetToken, valid(widgetToken, max: 512), isCurrent() else { return }
        let registration = Registration(app: WidgetPushAdapter.app, token: token, widgetToken: widgetToken, points: canonical)
        if let saved, saved.origin == origin, saved.registration == registration,
           saved.recent(at: now) { return }
        var receipt = Receipt(origin: origin, registration: registration, fixed: fixed, generation: generation,
                              previousTokens: saved?.possibleTokens ?? [])
        // A timeout can follow a successful write. Keep every possible removal token until a PUT is confirmed.
        defaults.set(try? JSONEncoder().encode(receipt), forKey: key)
        let confirmed = await send(registration, to: origin, session: session)
        if confirmed { receipt.previousTokens = [] }
        let permitted = await permission()
        if !permitted || !isCurrent() {
            _ = await remove(receipt, defaults: defaults, session: session)
        } else if confirmed {
            receipt.sent = now
            defaults.set(try? JSONEncoder().encode(receipt), forKey: key)
        }
    }

    @MainActor private static func remove(_ receipt: Receipt, defaults: UserDefaults, session: URLSession) async -> Bool {
        guard WidgetPushAdapter.trusted(receipt.origin) else { return false }
        var pending = receipt
        pending.sent = nil
        defaults.set(try? JSONEncoder().encode(pending), forKey: key)
        var removed = true
        for token in receipt.possibleTokens {
            let removal = Registration(app: WidgetPushAdapter.app, token: receipt.registration.token, widgetToken: token, points: [])
            if !(await send(removal, to: receipt.origin, session: session)) { removed = false }
        }
        if removed { defaults.removeObject(forKey: key) }
        return removed
    }

    private static func valid(_ token: String, max: Int) -> Bool {
        (64...max).contains(token.utf8.count) && token.utf8.count.isMultiple(of: 2) && token.allSatisfy(\.isHexDigit)
    }

    private static func send(_ registration: Registration, to origin: URL, session: URLSession) async -> Bool {
        guard let body = try? JSONEncoder().encode(registration) else { return false }
        var request = URLRequest(url: origin.appendingPathComponent("v3/mobile/widgets"), timeoutInterval: 8)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
