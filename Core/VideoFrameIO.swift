import AVFoundation
import CoreImage
import ImageIO

/// Contexte CoreImage partagé (GPU/Metal). En créer un par frame est très coûteux.
let sharedCIContext = CIContext(options: [.cacheIntermediates: false])

/// Traitement frame par frame d'une vidéo : AVAssetReader → transformation CIImage → AVAssetWriter.
/// L'audio est recopié tel quel (passthrough).
///
/// Points vérifiés / pièges évités :
/// - `expectsMediaDataInRealTime = false` en export offline (sinon l'écriture peut caler silencieusement).
/// - Vidéo et audio sont alimentés EN PARALLÈLE via `requestMediaDataWhenReady` : écrire toute la vidéo
///   puis tout l'audio peut bloquer, car l'AVAssetWriter attend d'entrelacer les deux pistes.
/// - Les frames sont redressées selon `preferredTransform` (vidéos portrait iPhone) avant traitement,
///   pour que Vision détecte correctement visages et personnes.
enum VideoFrameProcessor {
    typealias FrameTransform = (_ upright: CIImage, _ time: CMTime) throws -> CIImage

    static func process(input: URL, output: URL,
                        progress: (@Sendable (Double) -> Void)? = nil,
                        metadata: [AVMetadataItem] = [],
                        transform: @escaping FrameTransform) async throws {
        let asset = AVURLAsset(url: input)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else { throw DianaError.noVideoTrack }
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        let (natural, pref, fps) = try await vTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        let orientation = CGImagePropertyOrientation(videoTransform: pref)
        let outSize = orientation.isRotated90 ? CGSize(width: natural.height, height: natural.width) : natural

        // Lecture
        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)
        var aOut: AVAssetReaderTrackOutput?
        var audioHint: CMFormatDescription?
        if let aTrack {
            let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: nil) // passthrough
            reader.add(out); aOut = out
            audioHint = try await aTrack.load(.formatDescriptions).first
        }

        // Écriture
        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.metadata = metadata
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(outSize.width),
            AVVideoHeightKey: Int(outSize.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]
        ])
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(outSize.width),
            kCVPixelBufferHeightKey as String: Int(outSize.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioHint)
            input.expectsMediaDataInRealTime = false
            writer.add(input); aIn = input
        }

        guard reader.startReading() else { throw DianaError.writerFailed(reader.error?.localizedDescription ?? "lecture") }
        guard writer.startWriting() else { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "écriture") }
        writer.startSession(atSourceTime: .zero)

        let extent = CGRect(origin: .zero, size: outSize)
        let totalFrames = max(1, duration * Double(fps))

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var frameIndex = 0.0   // local à la tâche : jamais partagé entre threads
                try await pump(input: vIn, queue: DispatchQueue(label: "diana.video")) {
                    guard let sample = vOut.copyNextSampleBuffer(),
                          let pb = CMSampleBufferGetImageBuffer(sample) else { return false }
                    let t = CMSampleBufferGetPresentationTimeStamp(sample)
                    try autoreleasepool {
                        let upright = CIImage(cvPixelBuffer: pb).oriented(orientation)
                        let normalized = upright.transformed(by: .init(translationX: -upright.extent.minX, y: -upright.extent.minY))
                        let result = try transform(normalized, t).cropped(to: extent)
                        guard let pool = adaptor.pixelBufferPool else { throw DianaError.writerFailed("pool") }
                        var outPB: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
                        guard let outPB else { throw DianaError.writerFailed("pixel buffer") }
                        sharedCIContext.render(result, to: outPB)
                        if !adaptor.append(outPB, withPresentationTime: t) {
                            throw DianaError.writerFailed(writer.error?.localizedDescription ?? "append")
                        }
                    }
                    frameIndex += 1
                    progress?(min(0.99, frameIndex / totalFrames))
                    return true
                }
            }
            if let aIn, let aOut {
                group.addTask {
                    try await pump(input: aIn, queue: DispatchQueue(label: "diana.audio")) {
                        guard let s = aOut.copyNextSampleBuffer() else { return false }
                        if !aIn.append(s) { throw DianaError.writerFailed("audio") }
                        return true
                    }
                }
            }
            try await group.waitForAll()
        }

        if reader.status == .failed { throw DianaError.writerFailed(reader.error?.localizedDescription ?? "lecture") }
        await writer.finishWriting()
        if writer.status != .completed { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "finalisation") }
        progress?(1)
    }

    /// Alimente une entrée tant qu'elle est prête ; `next` renvoie false en fin de flux.
    private static func pump(input: AVAssetWriterInput, queue: DispatchQueue,
                             next: @escaping () throws -> Bool) async throws {
        let state = PumpState()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            input.requestMediaDataWhenReady(on: queue) {
                // Toujours appelé sur `queue` (série) : pas d'accès concurrent à `state`.
                guard !state.finished else { return }
                do {
                    while input.isReadyForMoreMediaData {
                        if try !next() {
                            state.finished = true; input.markAsFinished(); cont.resume(); return
                        }
                    }
                } catch {
                    state.finished = true; input.markAsFinished(); cont.resume(throwing: error)
                }
            }
        }
    }
}

/// Drapeau partagé avec le bloc `requestMediaDataWhenReady` (exécuté sur une file série).
private final class PumpState: @unchecked Sendable { var finished = false }

/// Écrit une séquence d'images générées (sortie d'un modèle vidéo) en MP4.
enum FrameSequenceWriter {
    static func write(frames: [CGImage], fps: Int32, to output: URL) async throws {
        guard let first = frames.first else { throw DianaError.writerFailed("aucune frame") }
        let w = first.width, h = first.height
        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h
        ])
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for (i, frame) in frames.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw DianaError.writerFailed("pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { throw DianaError.writerFailed("pixel buffer") }
            sharedCIContext.render(CIImage(cgImage: frame), to: pb)
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames.count), timescale: fps))
        await writer.finishWriting()
        if writer.status != .completed { throw DianaError.writerFailed(writer.error?.localizedDescription ?? "?") }
    }
}

extension CGImagePropertyOrientation {
    init(videoTransform t: CGAffineTransform) {
        switch (t.a, t.b, t.c, t.d) {
        case (0, 1, -1, 0): self = .right
        case (0, -1, 1, 0): self = .left
        case (-1, 0, 0, -1): self = .down
        default: self = .up
        }
    }
    var isRotated90: Bool { self == .left || self == .right }
}

/// Dernière frame d'une vidéo (pour enchaîner les segments de génération).
func lastFrame(of url: URL) async throws -> CGImage {
    let asset = AVURLAsset(url: url)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    let d = try await asset.load(.duration)
    let t = CMTimeSubtract(d, CMTime(value: 1, timescale: 30))
    return try await gen.image(at: t).image
}
