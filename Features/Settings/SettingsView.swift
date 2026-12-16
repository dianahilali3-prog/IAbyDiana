import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("serverToken") private var serverToken = ""
    @AppStorage("useServer") private var useServer = false
    @AppStorage("visibleWatermark") private var visibleWatermark = true
    @State private var serverOK: Bool?
    @State private var auditCount = 0

    var body: some View {
        Form {
            Section("Modèles") {
                NavigationLink("Gérer les modèles sur l'iPhone") { ModelsView() }
                Text("Mémoire disponible pour l'app : \(MemoryGuard.available / 1_048_576) Mo").font(.caption)
            }
            Section {
                Toggle("Utiliser le serveur local", isOn: $useServer)
                TextField("http://192.168.1.20:8188", text: $serverURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Jeton (DIANA_TOKEN du serveur)", text: $serverToken)
                Button("Tester la connexion") {
                    Task { serverOK = await env.serverClient?.health() ?? false }
                }
                if let serverOK {
                    Label(serverOK ? "Connecté" : "Injoignable", systemImage: serverOK ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(serverOK ? .green : .red)
                }
            } header: { Text("Serveur local (optionnel)") } footer: {
                Text("Vidéo générative (Wan 2.2) et clonage vocal (Chatterbox) sur votre ordinateur, même Wi-Fi. L'app fonctionne sans.")
            }
            Section("Transparence IA") {
                Toggle("Filigrane visible sur les exports", isOn: $visibleWatermark)
                Text("Les métadonnées « généré par IA » sont toujours écrites dans les fichiers, filigrane ou non.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Journal d'audit local : \(auditCount) entrées").font(.caption)
            }
            Section("Licences") {
                Text("Moteur d'image Mobile-O : CC BY-NC-SA 4.0 (usage non commercial). WhisperKit / TTSKit : MIT. Images de l'agent : Wikimedia Commons (licence affichée sur chaque image).")
                    .font(.caption)
            }
        }
        .navigationTitle("Réglages")
        .girlyBackground()
        .task { auditCount = await AuditLog.shared.entries().count }
    }
}

/// Téléchargement et état des modèles locaux.
struct ModelsView: View {
    private var mobileO: MobileOService { .shared }
    @State private var importing = false
    @State private var swapInstalled = ModelStore.isInstalled("faceswap")
    @State private var importError: String?

    var body: some View {
        Form {
            Section {
                let dl = mobileO.downloads
                if dl.modelsReady {
                    Label("Installé", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    if mobileO.isLoaded { Button("Libérer la mémoire") { mobileO.unload() } }
                } else {
                    switch dl.state {
                    case .idle, .paused:
                        Button(dl.state == .paused ? "Reprendre le téléchargement" : "Télécharger (~3,6 Go, Wi-Fi conseillé)") { dl.startDownload() }
                    case .downloading:
                        ProgressView(value: dl.overallProgress) { Text(dl.currentFileName).font(.caption) }
                        Button("Pause") { dl.pause() }
                    case .compiling:
                        ProgressView { Text("Préparation des modèles… \(dl.compilationProgress)").font(.caption) }
                    case .completed:
                        Label("Installé", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    case .failed(let msg):
                        Text(msg).foregroundStyle(.red).font(.caption)
                        Button("Réessayer") { dl.retry() }
                    }
                }
            } header: { Text("Images · Mobile-O") } footer: {
                Text("Génération d'images locale et illimitée, tous styles. Sert aussi de LLM de secours pour l'agent.")
            }
            Section {
                Text("Téléchargés automatiquement à la première utilisation (~1 Go chacun).").font(.caption)
            } header: { Text("Voix · Whisper + Qwen3-TTS") }
            Section {
                Label(swapInstalled ? "Modèle IA inswapper installé" : "Moteur géométrique (aucun modèle installé)",
                      systemImage: "face.smiling")
                Button("Importer le dossier faceswap") { importing = true }
                if swapInstalled {
                    Button("Supprimer le modèle importé", role: .destructive) {
                        try? FileManager.default.removeItem(at: ModelStore.url(for: "faceswap"))
                        swapInstalled = false
                    }
                }
                if let importError { Text(importError).foregroundStyle(.red).font(.caption) }
            } header: { Text("Face swap") } footer: {
                Text("Télécharge faceswap.zip (produit par GitHub Actions ou par tools/convert_faceswap.py), touche-le dans Fichiers pour le décompresser, puis importe le dossier faceswap ici.")
            }
        }
        .navigationTitle("Modèles")
        .girlyBackground()
        .onAppear { mobileO.downloads.checkModelsReady() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            guard url.startAccessingSecurityScopedResource() else { importError = "Accès au dossier refusé."; return }
            defer { url.stopAccessingSecurityScopedResource() }
            guard FileManager.default.fileExists(atPath: url.appending(path: "config.json").path) else {
                importError = "Ce dossier ne contient pas de config.json."; return
            }
            let dest = ModelStore.url(for: "faceswap")
            try? FileManager.default.removeItem(at: dest)
            do { try FileManager.default.copyItem(at: url, to: dest); importError = nil; swapInstalled = true }
            catch { importError = error.localizedDescription }
        }
    }
}
