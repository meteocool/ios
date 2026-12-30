import SwiftUI
import WidgetKit

@main
enum RainActivityBundle {
    @MainActor static func main() {
        if #available(iOS 26, *) {
            RainWidgets<Pushed<RainForecastWidget>, Pushed<RainClockWidget>, Pushed<RainPlacesWidget>>.main()
        } else {
            RainWidgets<RainForecastWidget, RainClockWidget, RainPlacesWidget>.main()
        }
    }
}

@available(iOS 26, *)
private struct Pushed<Base: Widget>: Widget {
    var body: some WidgetConfiguration { Base().body.pushHandler(WidgetPushSync.self) }
}

private struct RainWidgets<Forecast: Widget, Clock: Widget, Places: Widget>: WidgetBundle {
    var body: some Widget {
        RainActivityWidget()
        StormActivityWidget()
        Forecast()
        RadarMapWidget()
        Clock()
        Places()
    }
}
