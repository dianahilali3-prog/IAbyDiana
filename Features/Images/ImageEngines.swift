import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UIKit
import ImagePlayground

enum VisualStyle: String, CaseIterable, Identifiable, Codable {
    case realiste = "Réaliste", cinematique = "Cinématique", pedagogique = "Pédagogique",
         dessin = "Dessin", anime = "Animé", manga = "Manga", cartoon3D = "3D cartoon"
    var id: String { rawValue }

    /// Préfixe ajouté au prompt (les modèles comprennent mieux l'anglais pour les styles).
    var promptPrefix: String {
        switch self {
        case .realiste: "photorealistic photo, natural lighting, highly detailed, "
        case .cinematique: "cinematic film still, anamorphic lens, shallow depth of field, dramatic lighting, "
        case .pedagogique: "clean educational illustration, simple background, clear shapes, "
        case .dessin: "hand-drawn pencil sketch with soft watercolor, "
        case .anime: "anime style illustration, cel shading, vibrant colors, "
        case .manga: "black and white manga panel, ink lines, screentone, "
        case .cartoon3D: "3D animated movie style render, soft lighting, cute expressive character, "
        }
    }

    /// Style Image Playground le plus proche (Apple ne propose que trois styles).
    var playgroundStyle: ImagePlaygroundStyle {
        switch self {
        case .dessin, .manga, .pedagogique: .sketch
        case .anime, .cartoon3D: .animation
        case .realiste, .cinematique: .illustration
        }
    }
}

enum ImageEngineKind: String, CaseIterable, Identifiable {
    case mobileO = "Mobile-O"
    case playground = "Image Playground"
    var id: String { rawValue }

    var explanation: String {
        switch self {
        case .mobileO: "Tous les styles, réaliste inclus. ~3,6 Go à télécharger une fois. 512×512."
        case .playground: "Moteur d'Apple, déjà sur l'iPhone. Styles limités (animation, illustration, croquis), pas de photoréalisme."
        }
    }
}

protocol ImageGenerating: Sendable {
    func generate(prompt: String, style: VisualStyle, seed: UInt64?) async throws -> CGImage
}

/// Mobile-O : local, illimité, tous styles.
struct MobileOImageEngine: ImageGenerating {
    var steps = 20
    func generate(prompt: String, style: VisualStyle, seed: UInt64?) async throws -> CGImage {
        try await MobileOService.shared.generate(prompt: style.promptPrefix + prompt, steps: steps, seed: seed)
    }
}

/// Image Playground (Apple, iOS 18.4+) : local, illimité, aucun téléchargement si Apple Intelligence est activé.
/// Sert aussi à « modifier une image » : l'image est passée comme concept + l'instruction en texte.
/// Limite Apple : refuse certains contenus (personnes réelles identifiables, etc.).
struct PlaygroundImageEngine: ImageGenerating {
    func generate(prompt: String, style: VisualStyle, seed: UInt64?) async throws -> CGImage {
        try await run(concepts: [.text(prompt)], style: style.playgroundStyle)
    }

    func edit(image: CGImage, instruction: String, style: VisualStyle) async throws -> CGImage {
        try await run(concepts: [.image(image), .text(instruction)], style: style.playgroundStyle)
    }

    private func run(concepts: [ImagePlaygroundConcept], style: ImagePlaygroundStyle) async throws -> CGImage {
        let creator = try await ImageCreator()
        for try await created in creator.images(for: concepts, style: style, limit: 1) {
            return created.cgImage
        }
        throw DianaError.unsupported("Image Playground n'a renvoyé aucune image.")
    }
}

/// Enregistre une image générée (PNG) avec mention IA dans les métadonnées et filigrane optionnel.
func saveGenerated(_ image: CGImage, style: VisualStyle?, watermark: Bool) throws -> URL {
    var ci = CIImage(cgImage: image)
    if watermark { ci = Provenance.applyWatermark(ci) }
    guard let cg = sharedCIContext.createCGImage(ci, from: ci.extent) else { throw DianaError.writerFailed("image") }
    let url = WorkDir.newFile("png", prefix: "image")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw DianaError.writerFailed("png") }
    let props: [CFString: Any] = [
        kCGImagePropertyPNGDictionary: [
            kCGImagePropertyPNGDescription: Provenance.label + (style.map { " · style \($0.rawValue)" } ?? ""),
            kCGImagePropertyPNGSoftware: "IA by Diana (iOS)",
        ]
    ]
    CGImageDestinationAddImage(dest, cg, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw DianaError.writerFailed("png") }
    return url
}
