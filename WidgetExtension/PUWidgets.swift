import SwiftUI
import WidgetKit

@main
struct PUWidgets: WidgetBundle {
    var body: some Widget {
        InfoWidget()
        MusicWidget()
        VideoWidget()
        TorrentWidget()
        DocsWidget()
    }
}
