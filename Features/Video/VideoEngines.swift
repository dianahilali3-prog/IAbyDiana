import Foundation
import AVFoundation
import CoreImage
import UIKit

struct VideoRequest: Sendable {
    var prompt: String          // une ligne = une scène
    var style: VisualStyle
    var seconds: Double         // 2 … 15
    var startImage: CGImage?
}

enum VideoEngineKind: String, CaseIterable, Identifiable {
    case diana = "Diana Motion"
    case sora = "Sora (iPhone)"
    case animated = "Animée"
    case server = "PC/Mac"
    var id: String { rawValue }

    var explanation: String {
        switch self {
        case .diana:
            "Mon moteur vidéo : 2 à 15 s, 100 % sur l'iPhone, illimité. Image IA par scène, sujet qui respire et bouge, décor vivant, caméra en profondeur, pluie/neige/étincelles selon ton texte, transitions par morphing. Il s'améliore avec tes 👍/👎."
        case .sora:
            "Vraie vidéo générée par IA à partir de ton texte, 100 % sur l'iPhone et illimitée (On-device Sora). Clips de ~2 s en 256×256 agrandis, enchaînés pour faire des vidéos plus longues. Lent : compte plusieurs minutes par clip."
        case .animated:
            "Rapide, 100 % local. Une image IA par scène, animée par des mouvements de caméra et des fondus (les personnages ne bougent pas). Accepte une image de départ."
        case .server:
            "Vraie vidéo IA (Wan 2.2) générée sur votre ordinateur, sur le même Wi-Fi. Illimité, mais demande une carte graphique NVIDIA (~24 Go recommandés) ou un Mac puissant (lent)."
        }
    }
}

// MARK: - Moteur local : images IA + mouvements de caméra

struct AnimatedVideoEngine: Sendable {
    let images: ImageGenerating
    var outputSize = CGSize(width: 1024, height: 1024)
    var fps: Int32 = 30

    func generate(_ req: VideoRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        // Scènes : chaque ligne non vide du prompt ; sinon une scène toutes les ~4 s (graines différentes).
        let lines = req.prompt.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let shotCount: Int
        if lines.count > 1 { shotCount = lines.count }
        else if req.startImage != nil && lines.isEmpty { shotCount = 1 }
        else { shotCount = max(1, Int((req.seconds / 4).rounded())) }

        var keyframes: [CGImage] = []
        if let start = req.startImage { keyframes.append(start) }
        var i = 0
        while keyframes.count < shotCount {
            try Task.checkCancellation()
            let prompt = lines.isEmpty ? "" : lines[min(keyframes.count, lines.count - 1)]
            keyframes.append(try await images.generate(prompt: prompt, style: req.style, seed: UInt64(1000 + i * 7919)))
            i += 1
            progress(Double(keyframes.count) / Double(shotCount) * 0.6)
        }
        let url = try await KenBurnsRenderer.render(keyframes: keyframes, totalSeconds: req.seconds, size: outputSize, fps: fps) { progress(0.6 + $0 * 0.4) }
        return url
    }
}

enum KenBurnsRenderer {
    enum Motion: CaseIterable { case zoomIn, panRight, zoomOut, panLeft, panUp }

    /// Rend une vidéo MP4 (H.264) à partir d'images clés, avec mouvement de caméra et fondus enchaînés.
    static func render(keyframes: [CGImage], totalSeconds: Double, size: CGSize, fps: Int32,
                       crossfade: Double = 0.8,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard !keyframes.isEmpty else { throw DianaError.writerFailed("aucune image") }
        // Images agrandies une fois (Lanczos) pour que les zooms restent nets.
        let side = max(size.width, size.height) * 1.3
        let shots: [CIImage] = keyframes.map { cg in
            let img = CIImage(cgImage: cg).aspectFill(CGSize(width: cg.width, height: cg.width))
            let scale = side / img.extent.width
            let f = CIFilter(name: "CILanczosScaleTransform", parameters: [kCIInputImageKey: img, kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            return (f?.outputImage ?? img).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        }

        let output = WorkDir.newFile("mp4", prefix: "video")
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "démarrage") }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, Int(totalSeconds * Double(fps)))
        let shotDuration = totalSeconds / Double(shots.count)

        for f in 0..<totalFrames {
            try Task.checkCancellation()
            let t = Double(f) / Double(fps)
            let index = min(shots.count - 1, Int(t / shotDuration))
            let local = (t - Double(index) * shotDuration) / shotDuration
            var frame = view(of: shots[index], motion: Motion.allCases[index % Motion.allCases.count], u: local, side: side, out: size)
            // Fondu vers la scène suivante pendant les dernières `crossfade` secondes.
            let remaining = Double(index + 1) * shotDuration - t
            if index + 1 < shots.count, remaining < crossfade {
                let next = view(of: shots[index + 1], motion: Motion.allCases[(index + 1) % Motion.allCases.count], u: 0, side: side, out: size)
                let mix = CIFilter(name: "CIDissolveTransition", parameters: [
                    kCIInputImageKey: frame, kCIInputTargetImageKey: next, kCIInputTimeKey: 1 - remaining / crossfade])
                frame = mix?.outputImage ?? frame
            }

            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw DianaError.writerFailed("pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { throw DianaError.writerFailed("pixel buffer") }
            sharedCIContext.render(frame.cropped(to: CGRect(origin: .zero, size: size)), to: pb)
            if !adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps)) {
                throw DianaError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
            if f % 15 == 0 { progress(Double(f) / Double(totalFrames)) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(totalFrames), timescale: fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "finalisation") }
        progress(1)
        return output
    }

    /// Fenêtre visible dans l'image agrandie, selon le mouvement et l'avancement u ∈ [0, 1].
    private static func view(of image: CIImage, motion: Motion, u: Double, side: CGFloat, out: CGSize) -> CIImage {
        let e = CGFloat(u * u * (3 - 2 * u))                 // accélération/décélération douce
        let zoom: CGFloat
        var cx = side / 2, cy = side / 2
        switch motion {
        case .zoomIn: zoom = 1 + 0.25 * e
        case .zoomOut: zoom = 1.25 - 0.25 * e
        case .panRight, .panLeft, .panUp: zoom = 1.2
        }
        let window = side / zoom                         // côté de la fenêtre visible dans l'image agrandie
        let margin = (side - window) / 2
        switch motion {
        case .panRight: cx = side / 2 - margin + 2 * margin * e
        case .panLeft: cx = side / 2 + margin - 2 * margin * e
        case .panUp: cy = side / 2 - margin + 2 * margin * e
        default: break
        }
        let scale = out.width / window
        return image
            .transformed(by: CGAffineTransform(translationX: -(cx - window / 2), y: -(cy - window / 2)))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale * out.height / out.width))
    }
}

// MARK: - Moteur serveur : Wan 2.2 (diffusers) sur l'ordinateur

struct ServerVideoEngine: Sendable {
    let client: LocalServerClient
    let editor: VideoEditor
    /// Wan 2.2 TI2V-5B : 121 frames à 24 fps ≈ 5 s par segment.
    let segmentSeconds = 5.0

    func generate(_ req: VideoRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let count = max(1, Int((req.seconds / segmentSeconds).rounded(.up)))
        var conditioning = req.startImage
        var segments: [URL] = []
        for i in 0..<count {
            try Task.checkCancellation()
            var files: [String: URL] = [:]
            if let conditioning, let data = UIImage(cgImage: conditioning).jpegData(compressionQuality: 0.92) {
                let f = WorkDir.temp("jpg"); try data.write(to: f); files["image"] = f
            }
            progress(Double(i) / Double(count) * 0.95)
            let seg = try await client.postMultipart("video/generate",
                                                     fields: ["prompt": req.style.promptPrefix + req.prompt],
                                                     files: files, resultExt: "mp4")
            segments.append(seg)
            // La dernière image d'un segment sert de départ au suivant (cohérence entre segments).
            if i + 1 < count { conditioning = try await lastFrame(of: seg) }
        }
        let out = try await editor.concatenate(segments)
        progress(1)
        return out
    }
}
