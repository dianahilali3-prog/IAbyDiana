import Foundation
import CoreGraphics
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers

/// Point d'accès unique au moteur Mobile-O (code d'origine dans Vendor/MobileO, non modifié).
///
/// Reprend exactement la séquence de chargement de l'app Mobile-O officielle (ContentView.loadModels) :
/// 1. FastVLM (Qwen2 0.5B + encodeur vision CoreML) chargé via MLX → sert de encodeur de texte ET de chat ;
/// 2. MobileOModel (transformer de diffusion SANA + VAE CoreML) partage ce FastVLM.
///
/// Mémoire : l'ensemble occupe environ 2–3 Go. On le décharge avant les tâches lourdes d'un autre type.
@MainActor
@Observable
final class MobileOService {
    static let shared = MobileOService()

    let downloads = ModelDownloadManager()
    private(set) var status = ""
    private(set) var isLoaded = false
    private var loadingTask: Task<Void, Error>?

    private var container: ModelContainer?
    private var generationModel: MobileOModel?
    private var chatModel: TextChatModel?

    private init() { downloads.checkModelsReady() }

    var modelsReady: Bool { downloads.modelsReady }

    enum ServiceError: LocalizedError {
        case notDownloaded, loadFailed(String), generationFailed(String)
        var errorDescription: String? {
            switch self {
            case .notDownloaded: "Les modèles Mobile-O ne sont pas encore téléchargés (Réglages › Modèles, ~3,6 Go)."
            case .loadFailed(let m): "Chargement de Mobile-O impossible : \(m)"
            case .generationFailed(let m): "La génération a échoué : \(m)"
            }
        }
    }

    /// Charge les modèles une seule fois (les appels concurrents attendent le même chargement).
    func ensureLoaded() async throws {
        downloads.checkModelsReady()
        guard downloads.modelsReady else { throw ServiceError.notDownloaded }
        if isLoaded { return }
        if let loadingTask { return try await loadingTask.value }
        let task = Task { try await self.load() }
        loadingTask = task
        defer { loadingTask = nil }
        try await task.value
    }

    private func load() async throws {
        status = "Chargement de Mobile-O…"
        let modelDirectory = downloads.modelsDirectory
        let llmDirectory = modelDirectory.appendingPathComponent("llm")

        let preprocDest = llmDirectory.appendingPathComponent("preprocessor_config.json")
        if !FileManager.default.fileExists(atPath: preprocDest.path),
           let bundled = Bundle.main.url(forResource: "preprocessor_config", withExtension: "json") {
            try? FileManager.default.copyItem(at: bundled, to: preprocDest)
        }

        FastVLM.customModelDirectory = llmDirectory
        FastVLM.register(modelFactory: VLMModelFactory.shared)
        let container = try await VLMModelFactory.shared.loadContainer(configuration: ModelConfiguration(directory: llmDirectory))

        // On renvoie les valeurs plutôt que de muter des variables capturées (closure @Sendable).
        let (loadedVLM, loadedTokenizer): (FastVLM?, Tokenizer?) = await container.perform { context in
            (context.model as? FastVLM, context.tokenizer)
        }
        guard let fastVLM = loadedVLM, let tokenizer = loadedTokenizer else {
            status = ""
            throw ServiceError.loadFailed("FastVLM introuvable dans le conteneur")
        }
        await Task.detached(priority: .userInitiated) { fastVLM.warmup() }.value

        let generation = MobileOModel(sharedFastVLM: fastVLM, sharedTokenizer: tokenizer, modelDirectory: modelDirectory)
        await generation.load()
        // MobileOModel signale ses erreurs via `modelInfo` (il ne lève pas d'exception).
        if generation.modelInfo.hasPrefix("Error") {
            status = ""
            throw ServiceError.loadFailed(generation.modelInfo)
        }
        let chat = TextChatModel(container: container)
        await chat.load()

        self.container = container
        self.generationModel = generation
        self.chatModel = chat
        isLoaded = true
        status = "Mobile-O prêt"
    }

    /// Texte → image 512×512.
    /// - steps : 20 par défaut (valeur de l'app officielle). 10–15 = plus rapide, un peu moins net.
    func generate(prompt: String, steps: Int = 20, guidance: Float = 1.3, seed: UInt64? = nil) async throws -> CGImage {
        try await ensureLoaded()
        guard let model = generationModel else { throw ServiceError.notDownloaded }
        let params = MobileOGenerator.GenerationParameters(prompt: prompt, numSteps: steps, guidanceScale: guidance,
                                                           enableCFG: true, seed: seed)
        guard let image = await model.generate(params), let cg = image.cgImage else {
            throw ServiceError.generationFailed(model.modelInfo.isEmpty ? "résultat vide" : model.modelInfo)
        }
        return cg
    }

    /// Chat texte avec le petit LLM local (Qwen2 0.5B de FastVLM). Qualité basique, mais 100 % hors ligne.
    func chat(_ prompt: String) async throws -> String {
        try await ensureLoaded()
        guard let chatModel else { throw ServiceError.notDownloaded }
        let answer = await chatModel.chat(messages: [["role": "user", "content": prompt]])
        if answer.isEmpty { throw ServiceError.generationFailed(chatModel.modelInfo) }
        return answer
    }

    /// Libère la mémoire (avant un face swap ou un export long, par exemple).
    func unload() {
        generationModel?.releaseModels()
        chatModel?.releaseModels()
        generationModel = nil; chatModel = nil; container = nil
        isLoaded = false
        status = ""
        MLX.GPU.clearCache()
    }
}
