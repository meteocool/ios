import SwiftUI
import WidgetKit

/// The widget extension: the rain and the storm Live Activity, and the home
/// and lock screen widgets (`Widgets/`).
@main
struct RainActivityBundle: WidgetBundle {
    var body: some Widget {
        RainActivityWidget()
        StormActivityWidget()
        RainForecastWidget()
        RadarMapWidget()
        RainClockWidget()
        RainPlacesWidget()
    }
}
