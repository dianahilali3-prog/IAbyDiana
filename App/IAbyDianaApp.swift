import SwiftUI

@main
struct IAbyDianaApp: App {
    @StateObject private var env = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(env)
                .environmentObject(env.jobQueue)
                .tint(Theme.accent)
        }
    }
}

/// Dépendances partagées. Les réglages sont lus directement dans UserDefaults
/// (les vues qui les modifient utilisent @AppStorage avec les mêmes clés).
@MainActor
final class AppEnvironment: ObservableObject {
    let jobQueue = JobQueue()
    let editor = VideoEditor()

    private var defaults: UserDefaults { .standard }

    var visibleWatermark: Bool { defaults.object(forKey: "visibleWatermark") as? Bool ?? true }

    /// Client du serveur local, ou nil s'il est désactivé / mal configuré.
    var serverClient: LocalServerClient? {
        guard defaults.bool(forKey: "useServer"),
              let raw = defaults.string(forKey: "serverURL"), !raw.isEmpty,
              let url = URL(string: raw), url.scheme == "http" || url.scheme == "https"
        else { return nil }
        return LocalServerClient(baseURL: url, token: defaults.string(forKey: "serverToken") ?? "")
    }
}
