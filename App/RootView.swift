import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Vidéo", systemImage: "film.stack") { NavigationStack { VideoView() } }
            Tab("Images", systemImage: "photo.on.rectangle.angled") { NavigationStack { ImagesView() } }
            Tab("Transfo", systemImage: "wand.and.stars") { NavigationStack { TransformView() } }
            Tab("Montage", systemImage: "scissors") { NavigationStack { MontageView() } }
            Tab("Agent", systemImage: "sparkles.rectangle.stack") { NavigationStack { AgentView() } }
            Tab("Réglages", systemImage: "gearshape") { NavigationStack { SettingsView() } }
        }
    }
}
