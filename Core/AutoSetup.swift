import Foundation
import Observation
import UIKit

/// Préparation automatique au premier lancement : télécharge tout ce dont l'app a besoin, sans aucune action.
/// 1. Moteur d'images Mobile-O (~3,6 Go)  2. Face swap IA (~430 Mo)  3. Transcription + voix (WhisperKit, Qwen3-TTS)
/// 4. Vidéo IA On-device Sora (~11 Go).
/// Chaque étape déjà faite est sautée ; une étape qui échoue n'empêche pas les suivantes, et tout est
/// retenté au lancement suivant (ou avec le bouton « Réessayer »).
@MainActor
@Observable
final class AutoSetup {
    static let shared = AutoSetup()

    private(set) var message: String?
    private(set) var progress: Double = 0
    private(set) var failures: [String] = []
    private var running = false

    func start() {
        // Pas de téléchargement pendant les tests automatiques (CI).
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !running else { return }
        running = true
        failures = []
        Task { await run() }
    }

    private func run() async {
        UIApplication.shared.isIdleTimerDisabled = true   // l'écran reste allumé pendant les téléchargements
        defer { UIApplication.shared.isIdleTimerDisabled = false; running = false; message = nil }

        await prepareMobileO()

        if !SoraModels.isInstalled {
            message = "Téléchargement des modèles vidéo (~11 Go)…"; progress = 0
            do {
                try await SoraDownloader.install { p in
                    Task { @MainActor in
                        guard AutoSetup.shared.running else { return }
                        AutoSetup.shared.progress = p
                        AutoSetup.shared.message = "Téléchargement des modèles vidéo… \(Int(p * 100)) %"
                    }
                }
            } catch {
                failures.append("Vidéo IA : \(error.localizedDescription)")
            }
        }

        if !ModelStore.isInstalled("faceswap") {
            message = "Préparation du face swap…"; progress = 0
            do {
                try await FaceSwapDownloader.install { p in
                    Task { @MainActor in if AutoSetup.shared.running { AutoSetup.shared.progress = p } }
                }
            } catch {
                failures.append("Face swap : \(error.localizedDescription)")
            }
        }

        if !UserDefaults.standard.bool(forKey: "voicesReady") {
            message = "Préparation des voix…"; progress = 0
            do {
                try await WhisperTranscriber.shared.prepare()
                progress = 0.5
                try await QwenTTS.shared.prepare()
                UserDefaults.standard.set(true, forKey: "voicesReady")
            } catch {
                failures.append("Voix : \(error.localizedDescription)")
            }
        }

    }

    private func prepareMobileO() async {
        let downloads = MobileOService.shared.downloads
        downloads.checkModelsReady()
        guard !downloads.modelsReady else { return }
        if downloads.state != .downloading && downloads.state != .compiling { downloads.startDownload() }
        while true {
            switch downloads.state {
            case .completed:
                downloads.checkModelsReady()
                return
            case .failed(let reason):
                failures.append("Images : \(reason)")
                return
            case .compiling:
                message = "Installation du moteur d'images…"
            default:
                message = "Téléchargement du moteur d'images… \(Int(downloads.overallProgress * 100)) %"
            }
            progress = downloads.overallProgress
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// Télécharge le modèle de face swap publié par GitHub Actions (release « faceswap-v1 » du dépôt).
/// Les fichiers sont reconstitués dans un dossier temporaire, puis déplacés d'un coup : le modèle
/// n'apparaît « installé » qu'une fois complet. Un fichier déjà téléchargé n'est pas retéléchargé.
enum FaceSwapDownloader {
    static let base = URL(string: "https://github.com/dianahilali3-prog/IAbyDiana/releases/download/faceswap-v1/")!
    static let files: [(asset: String, path: String)] = {
        var list = [("config.json", "config.json")]
        for model in ["swapper", "source_encoder"] {
            list += [
                ("\(model)-Manifest.json", "\(model).mlpackage/Manifest.json"),
                ("\(model)-model.mlmodel", "\(model).mlpackage/Data/com.apple.CoreML/model.mlmodel"),
                ("\(model)-weight.bin", "\(model).mlpackage/Data/com.apple.CoreML/weights/weight.bin"),
            ]
        }
        return list
    }()

    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let final = ModelStore.url(for: "faceswap")
        let staging = ModelStore.url(for: "faceswap-download")
        for (index, file) in files.enumerated() {
            let dest = staging.appending(path: file.path)
            if !fm.fileExists(atPath: dest.path) {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (tmp, response) = try await URLSession.shared.download(from: base.appending(path: file.asset))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    try? fm.removeItem(at: tmp)
                    throw DianaError.serverError(status, "modèle de face swap pas encore disponible (\(file.asset))")
                }
                try fm.moveItem(at: tmp, to: dest)
            }
            progress(Double(index + 1) / Double(files.count))
        }
        try? fm.removeItem(at: final)
        try fm.moveItem(at: staging, to: final)
    }
}
