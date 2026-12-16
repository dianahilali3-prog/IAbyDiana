import Foundation
import AVFoundation
import CoreImage

/// Diana Motion : moteur vidéo de l'app, conçu pour des vidéos de 2 à 15 s, 100 % sur l'iPhone et illimité.
///
/// Étapes : plan des scènes → une image IA par scène (Mobile-O ou Image Playground, ou ta photo de départ)
/// → sujet détouré, décor animé, caméra en profondeur, particules, lumière → transitions par morphing
/// → vidéo H.264 1024×1024 à 30 i/s. Les réglages s'améliorent avec tes 👍/👎 (MotionLearner).
struct DianaMotionEngine: Sendable {
    let images: ImageGenerating
    var size = CGSize(width: 1024, height: 1024)
    var fps: Int32 = 30
    var learner: MotionLearner = .shared

    func generate(_ req: VideoRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let params = learner.sample()
        let seedBase = UInt64.random(in: 1...1_000_000)
        let plans = MotionPlanner.plan(prompt: req.prompt, seconds: req.seconds, seedBase: seedBase)

        // 1. Images clés (≈ 50 % du temps).
        var scenes: [SceneAnimator] = []
        for (i, plan) in plans.enumerated() {
            try Task.checkCancellation()
            let image: CGImage
            if i == 0, let start = req.startImage {
                image = start
            } else {
                image = try await images.generate(prompt: plan.prompt, style: req.style, seed: plan.seed)
            }
            scenes.append(SceneAnimator(image: image, plan: plan, size: size, params: params))
            progress(0.5 * Double(i + 1) / Double(plans.count))
        }

        // 2. Rendu image par image.
        let url = try await render(scenes: scenes, params: params) { progress(0.5 + 0.5 * $0) }
        learner.register(params, for: url)
        return url
    }

    func render(scenes: [SceneAnimator], params: MotionParams,
                progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard !scenes.isEmpty else { throw DianaError.writerFailed("aucune scène") }
        let output = WorkDir.newFile("mp4", prefix: "diana")
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "démarrage") }
        writer.startSession(atSourceTime: .zero)

        // Début de chaque scène sur la timeline.
        var starts: [Double] = []
        var t0 = 0.0
        for s in scenes { starts.append(t0); t0 += s.plan.duration }
        let total = t0
        let transition = min(0.4 + 1.2 * params.transition, (scenes.map(\.plan.duration).min() ?? 2) * 0.45)
        var morphs: [Int: FlowMorph?] = [:]

        let totalFrames = max(1, Int(total * Double(fps)))
        for f in 0..<totalFrames {
            try Task.checkCancellation()
            let t = Double(f) / Double(fps)
            let index = starts.lastIndex { $0 <= t } ?? 0
            let local = t - starts[index]
            var frame = scenes[index].frame(at: local)

            // Transition vers la scène suivante pendant les dernières `transition` secondes.
            let remaining = scenes[index].plan.duration - local
            if index + 1 < scenes.count, remaining < transition {
                let alpha = 1 - remaining / transition
                let eased = alpha * alpha * (3 - 2 * alpha)
                let next = scenes[index + 1].frame(at: 0)
                if morphs[index] == nil {
                    let endA = scenes[index].frame(at: scenes[index].plan.duration)
                    morphs[index] = .some(FlowMorph(from: endA, to: next, outputSize: size))
                }
                let morphed = (morphs[index] ?? nil)?.frame(alpha: eased)
                let target = morphed ?? next
                let mix = CIFilter(name: "CIDissolveTransition", parameters: [
                    kCIInputImageKey: frame, kCIInputTargetImageKey: target, kCIInputTimeKey: eased])
                frame = mix?.outputImage ?? frame
            }

            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw DianaError.writerFailed("pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { throw DianaError.writerFailed("pixel buffer") }
            autoreleasepool {
                sharedCIContext.render(frame.cropped(to: CGRect(origin: .zero, size: size)), to: pb)
            }
            if !adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps)) {
                throw DianaError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
            if f % 10 == 0 { progress(Double(f) / Double(totalFrames)) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(totalFrames), timescale: fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "finalisation") }
        progress(1)
        return output
    }
}
