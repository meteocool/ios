import CoreLocation
import Foundation
import WidgetKit

@available(iOS 26, *)
@MainActor enum WidgetPushAdapter {
    static var defaults: UserDefaults? { WidgetStore.defaults }
    static let app = "meteocool"
    static var token: String? { defaults?.string(forKey: "pushToken") }
    static var enabled: Bool { defaults?.bool(forKey: "pushNotification") == true }
    static var apiBaseURL: URL? { NetworkHelper.simulatorTestAPI ?? MeteocoolEnvironment.stored(in: defaults).apiBaseURL }
    static var session: URLSession { .meteocool }

    static func trusted(_ origin: URL) -> Bool {
        MeteocoolEnvironment.allCases.contains { $0.apiBaseURL == origin } || origin == NetworkHelper.simulatorTestAPI
    }

    static func points(for widgets: [WidgetInfo]) -> [WidgetPushPoint]? {
        var selected: [(WidgetPlace, Double)] = []
        for widget in widgets {
            if let intent = widget.widgetConfigurationIntent(of: RainForecastConfiguration.self) {
                selected.append((intent.place ?? .current, intent.intensity.threshold))
            } else if let intent = widget.widgetConfigurationIntent(of: RainClockConfiguration.self) {
                selected.append((intent.place ?? .current, intent.intensity.threshold))
            } else if let intent = widget.widgetConfigurationIntent(of: RainPlacesConfiguration.self) {
                selected += intent.selected(for: widget.family).map { ($0, intent.intensity.threshold) }
            }
        }
        let manager = selected.contains { $0.0.isCurrent } ? CLLocationManager() : nil
        let authorized = manager?.isAuthorizedForWidgetUpdates == true
        return points(for: selected, authorized: authorized, current: authorized ? manager?.location : nil)
    }

    static func points(for selected: [(WidgetPlace, Double)], authorized: Bool, current: CLLocation?) -> [WidgetPushPoint] {
        selected.compactMap { place, threshold in
            if let coordinate = place.coordinate {
                return WidgetPushPoint(lat: coordinate.latitude, lon: coordinate.longitude, threshold: threshold)
            }
            guard authorized else { return nil }
            guard let current, current.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(current.coordinate),
                  abs(current.timestamp.timeIntervalSinceNow) < 300 else { return .missingCurrent(threshold: threshold) }
            return WidgetPushPoint(lat: current.coordinate.latitude, lon: current.coordinate.longitude, threshold: threshold, current: true)
        }
    }
}
