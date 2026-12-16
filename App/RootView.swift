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
        .safeAreaInset(edge: .top) { SetupBanner() }
        .task { AutoSetup.shared.start() }
    }
}

/// Bandeau discret pendant la préparation automatique (premier lancement).
struct SetupBanner: View {
    private let setup = AutoSetup.shared

    var body: some View {
        if let message = setup.message {
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.caption.weight(.semibold))
                ProgressView(value: setup.progress).tint(Theme.accent)
                Text("Une seule fois. Garde l'app ouverte et le Wi-Fi activé.").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        } else if !setup.failures.isEmpty {
            HStack {
                Text("Préparation incomplète : \(setup.failures.joined(separator: " · "))")
                    .font(.caption2).lineLimit(3)
                Spacer()
                Button("Réessayer") { AutoSetup.shared.start() }.font(.caption.weight(.semibold))
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
        }
    }
}
