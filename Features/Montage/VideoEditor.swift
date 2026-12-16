import AVFoundation
import CoreImage

/// Un clip sur la timeline : fichier source + intervalle conservé.
struct Clip: Identifiable {
    let id = UUID()
    var url: URL
    var start: CMTime = .zero
    var end: CMTime?           // nil = jusqu'à la fin
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Montage 100 % AVFoundation : coupe, concaténation, voix off, export avec filigrane + métadonnées IA.
final class VideoEditor: @unchecked Sendable {

    struct Composition {
        let composition: AVMutableComposition
        let videoComposition: AVMutableVideoComposition
        let audioMix: AVMutableAudioMix?
    }

    /// Concatène les clips (avec leurs coupes) sur une piste vidéo + une piste audio.
    /// Gère les orientations différentes via des instructions de calque par segment.
    func build(clips: [Clip], voiceOver: URL? = nil, originalVolume: Float = 1, voiceVolume: Float = 1) async throws -> Composition {
        let comp = AVMutableComposition()
        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw DianaError.writerFailed("composition") }

        var cursor = CMTime.zero
        var renderSize = CGSize.zero
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)

        for clip in clips {
            let asset = AVURLAsset(url: clip.url)
            let duration = try await asset.load(.duration)
            let end = min(clip.end ?? duration, duration)
            let range = CMTimeRange(start: clip.start, end: end)
            guard range.duration > .zero else { continue }

            if let src = try await asset.loadTracks(withMediaType: .video).first {
                try vTrack.insertTimeRange(range, of: src, at: cursor)
                let (size, t) = try await src.load(.naturalSize, .preferredTransform)
                let upright = size.applying(t)
                let s = CGSize(width: abs(upright.width), height: abs(upright.height))
                if renderSize == .zero { renderSize = s }
                // Ajuste chaque clip au format du premier (aspect fit, centré).
                let scale = min(renderSize.width / s.width, renderSize.height / s.height)
                let tx = (renderSize.width - s.width * scale) / 2
                let ty = (renderSize.height - s.height * scale) / 2
                let fixed = t.concatenating(.init(scaleX: scale, y: scale)).concatenating(.init(translationX: tx, y: ty))
                layer.setTransform(fixed, at: cursor)
            }
            if let src = try await asset.loadTracks(withMediaType: .audio).first {
                try aTrack.insertTimeRange(range, of: src, at: cursor)
            }
            cursor = cursor + range.duration
        }
        guard cursor > .zero else { throw DianaError.noVideoTrack }
        // Une piste vide fait échouer l'export (AVFoundation -11838) : on retire la piste audio si aucun clip n'a de son.
        let hasOriginalAudio = !aTrack.segments.isEmpty
        if !hasOriginalAudio { comp.removeTrack(aTrack) }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let vc = AVMutableVideoComposition()
        vc.instructions = [instruction]
        vc.renderSize = CGSize(width: renderSize.width.rounded(.down), height: renderSize.height.rounded(.down))
        vc.frameDuration = CMTime(value: 1, timescale: 30)

        var mix: AVMutableAudioMix?
        if let voiceOver {
            let voiceAsset = AVURLAsset(url: voiceOver)
            if let src = try await voiceAsset.loadTracks(withMediaType: .audio).first,
               let voTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let voiceDuration = try await voiceAsset.load(.duration)
                let d = min(voiceDuration, cursor)
                try voTrack.insertTimeRange(CMTimeRange(start: .zero, duration: d), of: src, at: .zero)
                let p2 = AVMutableAudioMixInputParameters(track: voTrack); p2.setVolume(voiceVolume, at: .zero)
                var params = [p2]
                if hasOriginalAudio {
                    let p1 = AVMutableAudioMixInputParameters(track: aTrack); p1.setVolume(originalVolume, at: .zero)
                    params.append(p1)
                }
                let m = AVMutableAudioMix(); m.inputParameters = params; mix = m
            }
        }
        return Composition(composition: comp, videoComposition: vc, audioMix: mix)
    }

    /// Export MP4 haute qualité. Filigrane visible optionnel ; métadonnées IA toujours présentes.
    func export(_ c: Composition, watermark: Bool, kind: String = "montage", model: String = "—",
                to output: URL = WorkDir.newFile("mp4")) async throws -> URL {
        let metadata = Provenance.metadata(kind: kind, model: model)
        if watermark {
            // Filigrane appliqué image par image (même moteur que le face swap) plutôt qu'avec
            // AVVideoCompositionCoreAnimationTool, peu fiable hors appareil (simulateur, tests).
            let plain = WorkDir.temp("mp4")
            defer { try? FileManager.default.removeItem(at: plain) }
            try await Self.runExport(asset: c.composition, to: plain, videoComposition: c.videoComposition,
                                     audioMix: c.audioMix, metadata: metadata)
            try? FileManager.default.removeItem(at: output)
            try await VideoFrameProcessor.process(input: plain, output: output, metadata: metadata) { frame, _ in
                Provenance.applyWatermark(frame)
            }
        } else {
            try await Self.runExport(asset: c.composition, to: output, videoComposition: c.videoComposition,
                                     audioMix: c.audioMix, metadata: metadata)
        }
        await AuditLog.shared.record("export", ["file": output.lastPathComponent, "kind": kind, "watermark": "\(watermark)"])
        return output
    }

    /// Raccourcis utilisés par les autres onglets.
    func concatenate(_ urls: [URL], watermark: Bool) async throws -> URL {
        try await export(build(clips: urls.map { Clip(url: $0) }), watermark: watermark, kind: "génération vidéo")
    }

    /// Remplace la piste audio d'une vidéo (voix transformée).
    func replaceAudio(video: URL, audio: URL) async throws -> URL {
        let comp = AVMutableComposition()
        let v = AVURLAsset(url: video), a = AVURLAsset(url: audio)
        let vd = try await v.load(.duration)
        guard let srcV = try await v.loadTracks(withMediaType: .video).first,
              let tv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw DianaError.noVideoTrack }
        try tv.insertTimeRange(CMTimeRange(start: .zero, duration: vd), of: srcV, at: .zero)
        tv.preferredTransform = try await srcV.load(.preferredTransform)
        if let srcA = try await a.loadTracks(withMediaType: .audio).first,
           let ta = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await a.load(.duration)
            let ad = min(audioDuration, vd)
            try ta.insertTimeRange(CMTimeRange(start: .zero, duration: ad), of: srcA, at: .zero)
        }
        let out = WorkDir.newFile("mp4", prefix: "voix")
        try await Self.runExport(asset: comp, to: out, videoComposition: nil, audioMix: nil,
                                 metadata: Provenance.metadata(kind: "voix transformée", model: "TTS"))
        return out
    }

    /// Export MP4. Si l'export échoue avec toutes les métadonnées, on réessaie avec les seules clés
    /// standard (« common ») : certaines clés QuickTime peuvent être refusées dans un conteneur MP4.
    private static func runExport(asset: AVAsset, to output: URL, videoComposition: AVVideoComposition?,
                                  audioMix: AVAudioMix?, metadata: [AVMetadataItem]) async throws {
        func attempt(_ items: [AVMetadataItem]) async throws {
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
            else { throw DianaError.writerFailed("export") }
            session.videoComposition = videoComposition
            session.audioMix = audioMix
            session.metadata = items
            session.shouldOptimizeForNetworkUse = true
            try? FileManager.default.removeItem(at: output)
            try await session.export(to: output, as: .mp4)
        }
        do {
            try await attempt(metadata)
        } catch {
            try await attempt(metadata.filter { $0.keySpace == .common })
        }
    }

    /// Extrait l'audio en M4A (pour Whisper).
    func extractAudio(from video: URL) async throws -> URL {
        let asset = AVURLAsset(url: video)
        guard let s = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
        else { throw DianaError.writerFailed("audio") }
        let out = WorkDir.temp("m4a")
        try await s.export(to: out, as: .m4a)
        return out
    }
}
