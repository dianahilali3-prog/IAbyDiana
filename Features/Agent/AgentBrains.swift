import Foundation
import FoundationModels

/// Ce que l'agent affiche dans le chat en plus du texte.
enum AgentEvent: Sendable {
    case status(String)
    case sources([WebSearchResult])
    case images([ImageResult])
}

protocol AgentBrain: Sendable {
    var name: String { get }
    func reply(to message: String, events: @escaping @Sendable (AgentEvent) -> Void) async throws -> String
}

enum AgentFactory {
    /// 1. Apple Intelligence (modèle on-device d'iOS 26, appel d'outils natif) ;
    /// 2. sinon le petit LLM local de Mobile-O (si téléchargé) ;
    /// 3. sinon un agent sans LLM qui renvoie les résultats de recherche bruts — fonctionne toujours.
    @MainActor
    static func make() -> AgentBrain {
        if case .available = SystemLanguageModel.default.availability { return AppleAgent() }
        if MobileOService.shared.modelsReady { return LocalLLMAgent() }
        return SearchOnlyAgent()
    }

    @MainActor
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence est désactivé (Réglages iOS › Apple Intelligence et Siri)."
        case .unavailable(.modelNotReady): return "Le modèle d'Apple est en cours de téléchargement par iOS."
        case .unavailable(.deviceNotEligible): return "Cet appareil ne prend pas en charge Apple Intelligence."
        case .unavailable: return "Apple Intelligence n'est pas disponible."
        }
    }
}

/// Routage simple par mots-clés, utilisé par les agents sans appel d'outils natif.
enum IntentRouter {
    static func wantsImages(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["image", "photo", "illustration", "صورة", "صور"].contains { t.contains($0) }
    }
}

// MARK: - 1. Apple Intelligence + outils

struct WebSearchTool: Tool {
    let name = "searchWeb"
    let description = "Cherche des informations récentes ou factuelles sur le web. Renvoie titres, URL et extraits."
    let events: @Sendable (AgentEvent) -> Void

    @Generable
    struct Arguments {
        @Guide(description: "Requête de recherche courte")
        var query: String
    }

    func call(arguments: Arguments) async throws -> String {
        events(.status("Recherche : \(arguments.query)…"))
        let results = try await WebTools.search(arguments.query)
        events(.sources(results))
        if results.isEmpty { return "Aucun résultat." }
        return results.enumerated()
            .map { "[\($0.offset + 1)] \($0.element.title) — \($0.element.url)\n\($0.element.snippet)" }
            .joined(separator: "\n\n")
    }
}

struct ImageSearchTool: Tool {
    let name = "findImages"
    let description = "Trouve des images libres de droits (Wikimedia Commons) que l'utilisatrice peut télécharger comme référence."
    let events: @Sendable (AgentEvent) -> Void

    @Generable
    struct Arguments {
        @Guide(description: "Sujet de l'image, de préférence en anglais")
        var subject: String
    }

    func call(arguments: Arguments) async throws -> String {
        events(.status("Recherche d'images : \(arguments.subject)…"))
        let images = try await WebTools.searchImages(arguments.subject)
        events(.images(images))
        return images.isEmpty ? "Aucune image trouvée." : "\(images.count) images sont affichées à l'utilisatrice, qui peut toucher « Télécharger »."
    }
}

/// Relais d'événements : la session (et ses outils) est créée une fois, les événements vont au message en cours.
final class EventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var sink: (@Sendable (AgentEvent) -> Void)?
    func set(_ s: @escaping @Sendable (AgentEvent) -> Void) { lock.lock(); sink = s; lock.unlock() }
    func send(_ e: AgentEvent) { lock.lock(); let s = sink; lock.unlock(); s?(e) }
}

final class AppleAgent: AgentBrain, @unchecked Sendable {
    let name = "Apple Intelligence (sur l'iPhone)"
    private let relay = EventRelay()
    private lazy var session: LanguageModelSession = {
        let relay = self.relay
        let forward: @Sendable (AgentEvent) -> Void = { relay.send($0) }
        return LanguageModelSession(
            tools: [WebSearchTool(events: forward), ImageSearchTool(events: forward)],
            instructions: """
            Tu es l'assistante créative de l'app « IA by Diana ». Réponds dans la langue de l'utilisatrice, \
            avec chaleur et concision. Utilise searchWeb pour toute information factuelle ou récente et cite \
            les sources par leur numéro [n]. Utilise findImages quand on te demande une image. \
            Ne cherche jamais d'images d'une personne privée identifiable.
            """)
    }()

    func reply(to message: String, events: @escaping @Sendable (AgentEvent) -> Void) async throws -> String {
        relay.set(events)
        return try await session.respond(to: message).content
    }
}

// MARK: - 2. LLM local Mobile-O (Qwen2 0.5B) — qualité basique

struct LocalLLMAgent: AgentBrain {
    let name = "LLM local Mobile-O (basique, hors ligne)"

    func reply(to message: String, events: @escaping @Sendable (AgentEvent) -> Void) async throws -> String {
        var context = ""
        if IntentRouter.wantsImages(message) {
            events(.status("Recherche d'images…"))
            let imgs = (try? await WebTools.searchImages(message)) ?? []
            events(.images(imgs))
            context += "\(imgs.count) images ont été trouvées et affichées.\n"
        } else {
            events(.status("Recherche web…"))
            let results = (try? await WebTools.search(message)) ?? []
            events(.sources(results))
            context += results.prefix(4).enumerated().map { "[\($0.offset + 1)] \($0.element.title) : \($0.element.snippet)" }.joined(separator: "\n")
        }
        events(.status("Le modèle local rédige…"))
        let prompt = context.isEmpty ? message
            : "Informations trouvées :\n\(context)\n\nRéponds brièvement en français à : \(message)"
        return try await MobileOService.shared.chat(prompt)
    }
}

// MARK: - 3. Sans LLM : recherche brute (toujours disponible avec Internet)

struct SearchOnlyAgent: AgentBrain {
    let name = "Recherche simple (aucun modèle de langage disponible)"

    func reply(to message: String, events: @escaping @Sendable (AgentEvent) -> Void) async throws -> String {
        if IntentRouter.wantsImages(message) {
            events(.status("Recherche d'images…"))
            let imgs = try await WebTools.searchImages(message)
            events(.images(imgs))
            return imgs.isEmpty ? "Je n'ai trouvé aucune image." : "Voici des images libres de droits :"
        }
        events(.status("Recherche web…"))
        let results = try await WebTools.search(message)
        events(.sources(results))
        guard let first = results.first else { return "Aucun résultat trouvé." }
        return "**\(first.title)**\n\(first.snippet)"
    }
}
