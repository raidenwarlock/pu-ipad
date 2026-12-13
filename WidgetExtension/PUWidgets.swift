import SwiftUI
import WidgetKit

@main
struct PUWidgets: WidgetBundle {
    var body: some Widget {
        LauncherWidget()
        DashboardWidget()
        BatteryWidget()
        MusicWidget()
        TorrentsWidget()
    }
}
