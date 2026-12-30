import AppIntents
import WidgetKit

struct RadarMapConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Radar Map"
    static let description = IntentDescription("The rain radar around a place, and when rain comes next.")

    @Parameter(title: "Location")
    var place: WidgetPlace?

    @Parameter(title: "Map Area", default: .regional)
    var area: MapZoom

    @Parameter(title: "Forecast", default: .headline)
    var overlay: MapOverlay

    @Parameter(title: "Intensity", default: .app)
    var intensity: IntensityChoice

    @Parameter(title: "Locations Below Map", description: "Up to four locations on extra-large widgets.",
               size: .init(min: 0, max: 4))
    var places: [WidgetPlace]?

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .oneOf, [.systemSmall, .systemMedium, .systemLarge]) {
            When(\.$overlay, .equalTo, .none) {
                Summary {
                    \.$place
                    \.$area
                    \.$overlay
                }
            } otherwise: {
                Summary {
                    \.$place
                    \.$area
                    \.$overlay
                    \.$intensity
                }
            }
        } otherwise: {
            Summary {
                \.$place
                \.$area
                \.$overlay
                \.$intensity
                \.$places
            }
        }
    }
}

struct RainForecastConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Rain Forecast"
    static let description = IntentDescription("The rain chart from the map, for one place.")

    @Parameter(title: "Location")
    var place: WidgetPlace?

    @Parameter(title: "Time Range", default: .nextTwoHours)
    var range: ForecastRange

    @Parameter(title: "Intensity", default: .app)
    var intensity: IntensityChoice

    @Parameter(title: "Show Radar Map", description: "On the medium and large widget.", default: true)
    var showMap: Bool
}

struct RainClockConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Rain Clock"
    static let description = IntentDescription("The next one or two hours on a dial, coloured where it will rain.")

    @Parameter(title: "Location")
    var place: WidgetPlace?

    @Parameter(title: "Dial", default: .hour)
    var span: DialSpan

    @Parameter(title: "Intensity", default: .app)
    var intensity: IntensityChoice
}

struct RainPlacesConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Places"
    static let description = IntentDescription("The rain at several places at once.")

    @Parameter(title: "Places", size: [.systemMedium: 3, .systemLarge: 6])
    var places: [WidgetPlace]?

    static func limit(for family: WidgetFamily) -> Int { family == .systemLarge ? 6 : 3 }

    func selected(for family: WidgetFamily) -> [WidgetPlace] {
        guard let places, !places.isEmpty else { return [.current] }
        return Array(places.prefix(Self.limit(for: family)))
    }

    @Parameter(title: "Time Range", default: .nextHour)
    var range: ForecastRange

    @Parameter(title: "Intensity", default: .app)
    var intensity: IntensityChoice
}

/// The refresh button on the larger widgets. WidgetKit reloads a widget's
/// timeline after its button's intent; this makes that reload ask the API
/// again rather than reuse what it fetched a moment ago.
struct RefreshRainIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Rain"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        WidgetStore.defaults?.set(Date().timeIntervalSince1970, forKey: "widgetRefreshRequested")
        return .result()
    }
}
