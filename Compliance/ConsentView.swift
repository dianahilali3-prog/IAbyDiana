import SwiftUI

/// Consentement explicite, demandé À CHAQUE transformation impliquant un visage ou une voix
/// (et pas seulement au premier lancement : la personne concernée peut changer d'une vidéo à l'autre).
struct ConsentSheet: View {
    let involvesFace: Bool
    let involvesVoice: Bool
    var onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isMeOrConsented = false
    @State private var noDeception = false
    @State private var understandsLabel = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Vous allez modifier \(subject) dans une vidéo. Les contenus truqués d'une personne réelle sans son accord peuvent être illégaux (atteinte à l'image, à la vie privée, usurpation d'identité).")
                        .font(.callout)
                }
                Section("Je confirme que") {
                    Toggle("Il s'agit de moi, ou la personne concernée m'a donné son accord explicite", isOn: $isMeOrConsented)
                    Toggle("Je n'utiliserai pas ce contenu pour tromper, harceler, frauder ou diffamer", isOn: $noDeception)
                    Toggle("Je comprends que la vidéo sera marquée comme générée par IA", isOn: $understandsLabel)
                }
                Section {
                    Button("Confirmer et continuer") {
                        Task { await AuditLog.shared.record("consent", ["face": "\(involvesFace)", "voice": "\(involvesVoice)"]) }
                        onConfirm(); dismiss()
                    }
                    .buttonStyle(PinkButtonStyle())
                    .disabled(!(isMeOrConsented && noDeception && understandsLabel))
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Consentement")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
            .girlyBackground()
        }
    }

    private var subject: String {
        switch (involvesFace, involvesVoice) {
        case (true, true): "le visage et la voix d'une personne"
        case (true, false): "le visage d'une personne"
        default: "la voix d'une personne"
        }
    }
}
