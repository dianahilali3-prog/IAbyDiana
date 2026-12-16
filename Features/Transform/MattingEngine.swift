import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Remplacement de décor 100 % on-device : segmentation de personne (Vision) + compositing (CoreImage).
final class MattingEngine: @unchecked Sendable {

    enum Background {
        case image(CIImage)
    }

    /// - quality: `.balanced` est un bon compromis vidéo ; `.accurate` est nettement plus lent.
    func composite(video: URL, background: Background, quality: VNGeneratePersonSegmentationRequest.QualityLevel = .balanced,
                   watermark: Bool, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let output = WorkDir.newFile("mp4", prefix: "decor")
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = quality
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        var previousMask: CIImage?
        guard case .image(let backgroundImage) = background else { throw DianaError.unsupported("fond") }
        var scaledBackground: CIImage?

        try await VideoFrameProcessor.process(input: video, output: output, progress: progress) { frame, _ in
            let extent = frame.extent
            let handler = VNImageRequestHandler(ciImage: frame, options: [:])
            try handler.perform([request])
            guard let maskPB = request.results?.first?.pixelBuffer else { return frame }

            var mask = CIImage(cvPixelBuffer: maskPB)
            mask = mask.transformed(by: .init(scaleX: extent.width / mask.extent.width, y: extent.height / mask.extent.height))
            // Lissage temporel : réduit le scintillement des contours d'une frame à l'autre.
            if let prev = previousMask {
                let blend = CIFilter.dissolveTransition()
                blend.inputImage = prev; blend.targetImage = mask; blend.time = 0.65
                mask = blend.outputImage ?? mask
            }
            previousMask = mask
            let softMask = mask.applyingGaussianBlur(sigma: 1.5).cropped(to: extent)

            // Le fond est redimensionné une seule fois (même taille pour toutes les frames).
            if scaledBackground == nil { scaledBackground = backgroundImage.aspectFill(extent.size) }
            let bg = scaledBackground ?? frame
            let blend = CIFilter.blendWithMask()
            blend.inputImage = frame; blend.backgroundImage = bg; blend.maskImage = softMask
            var out = blend.outputImage ?? frame
            if watermark { out = Provenance.applyWatermark(out) }
            return out
        }
        return output
    }
}

extension CIImage {
    /// Redimensionne en « remplissage » puis recadre au centre.
    func aspectFill(_ size: CGSize) -> CIImage {
        let s = max(size.width / extent.width, size.height / extent.height)
        let scaled = transformed(by: .init(scaleX: s, y: s))
        let dx = (scaled.extent.width - size.width) / 2, dy = (scaled.extent.height - size.height) / 2
        return scaled.transformed(by: .init(translationX: -scaled.extent.minX - dx, y: -scaled.extent.minY - dy))
            .cropped(to: CGRect(origin: .zero, size: size))
    }
}
