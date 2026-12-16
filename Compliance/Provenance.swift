import AVFoundation
import CoreImage
import UIKit

/// Marquage des contenus générés par IA.
///
/// 1. Filigrane visible « IA by Diana · Généré par IA » (incrusté dans les pixels).
/// 2. Métadonnées lisibles par machine dans le conteneur MP4 (description, logiciel, mots-clés).
/// 3. C2PA : manifeste signé. Pas d'API Apple native ; voir README (SDK c2pa de la Content Authenticity
///    Initiative, à intégrer + certificat de signature). `C2PASigner` est le point d'extension.
enum Provenance {
    static let label = "Généré par IA · IA by Diana"

    /// Métadonnées à joindre à tout export (AVAssetExportSession.metadata ou AVAssetWriter.metadata).
    static func metadata(kind: String, model: String) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem(); m.identifier = id; m.value = value as NSString
            m.extendedLanguageTag = "und"; return m
        }
        return [
            item(.commonIdentifierDescription, "\(label). Type : \(kind). Modèle : \(model). Contenu synthétique ou modifié par IA."),
            item(.commonIdentifierSoftware, "IA by Diana (iOS)"),
            item(.quickTimeMetadataKeywords, "AI-generated;synthetic;digital-source-type:trainedAlgorithmicMedia"),
            item(.commonIdentifierCreationDate, ISO8601DateFormatter().string(from: .now)),
        ]
    }

    /// Badge du filigrane (pastille rose translucide + texte), dimensionné pour une vidéo de hauteur `videoHeight`.
    static func badge(videoHeight: CGFloat) -> UIImage {
        let fontSize = max(14, videoHeight * 0.028)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.9),
        ]
        let text = NSAttributedString(string: "✨ " + label, attributes: attrs)
        let textSize = text.size()
        let pad = fontSize * 0.6
        let box = CGSize(width: ceil(textSize.width + pad * 2), height: ceil(textSize.height + pad))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: box, format: format).image { _ in
            UIColor(red: 1, green: 0.41, blue: 0.71, alpha: 0.45).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: box), cornerRadius: box.height / 2).fill()
            text.draw(at: CGPoint(x: pad, y: pad / 2))
        }
    }

    /// Filigrane CoreImage positionné en bas à droite (repère CoreImage : origine en bas à gauche).
    static func watermarkImage(for size: CGSize) -> CIImage {
        let b = badge(videoHeight: size.height)
        let ci = CIImage(image: b) ?? CIImage.empty()
        let margin = size.height * 0.03
        return ci.transformed(by: .init(translationX: size.width - b.size.width - margin, y: margin))
    }

    /// Filigrane pour AVVideoComposition (compatible avec les instructions de calque du montage).
    static func animationTool(renderSize: CGSize) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer(), video = CALayer(), mark = CALayer()
        parent.frame = CGRect(origin: .zero, size: renderSize)
        video.frame = parent.frame
        let b = badge(videoHeight: renderSize.height)
        let margin = renderSize.height * 0.03
        mark.contents = b.cgImage
        // Dans l'outil d'animation, l'origine est en bas à gauche : y = marge → bas de l'image.
        mark.frame = CGRect(x: renderSize.width - b.size.width - margin, y: margin, width: b.size.width, height: b.size.height)
        parent.addSublayer(video); parent.addSublayer(mark)
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
    }

    static func applyWatermark(_ image: CIImage) -> CIImage {
        watermarkImage(for: image.extent.size).composited(over: image)
    }
}

/// Point d'extension pour la signature C2PA (manifeste « c2pa.actions » + « c2pa.ai_generative_training »…).
protocol C2PASigner {
    func sign(fileAt url: URL, claim: [String: Any]) async throws -> URL
}
