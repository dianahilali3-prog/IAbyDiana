import Foundation
import CoreImage

struct TransformOptions: Sendable {
    var referenceFace: CGImage?
    var backgroundImage: CIImage?
    var backgroundPrompt: String?          // décor généré par IA (Mobile-O / Image Playground), sur l'iPhone
    var voice: VoiceOption?
    var cloneReference: URL?               // clonage vocal (serveur)
    var consentConfirmed = false
}

/// Orchestration de l'onglet Transformation.
/// Ordre : transcription sur l'audio ORIGINAL → visage → décor (le détourage voit le nouveau visage) → nouvelle piste audio.
struct TransformPipeline: Sendable {
    let editor: VideoEditor
    let images: ImageGenerating
    let server: LocalServerClient?
    let watermark: Bool

    func run(video: URL, options o: TransformOptions,
             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let touchesIdentity = o.referenceFace != nil || o.voice != nil
        if touchesIdentity && !o.consentConfirmed { throw DianaError.consentMissing }

        let hasBackground = o.backgroundImage != nil || o.backgroundPrompt != nil
        var steps = 0
        if o.voice != nil { steps += 2 }
        if o.referenceFace != nil { steps += 1 }
        if hasBackground { steps += 1 }
        let total = Double(max(steps, 1))
        var done = 0
        func stage(_ index: Int) -> @Sendable (Double) -> Void { { p in progress((Double(index) + p) / total) } }

        // 1. Voix : transcription puis synthèse
        var newAudio: URL?
        if let voice = o.voice {
            let audio = try await editor.extractAudio(from: video)
            let transcript = try await WhisperTranscriber.shared.transcribe(audio: audio)
            done += 1; stage(done)(0)
            if voice.engine == .clone {
                guard let server, let ref = o.cloneReference else { throw DianaError.serverUnavailable }
                newAudio = try await ServerVoiceClone(client: server, referenceAudio: ref)
                    .synthesize(text: transcript.text, language: voice.language)
            } else {
                newAudio = try await VoiceCatalog.synthesize(text: transcript.text, voice: voice)
            }
            await WhisperTranscriber.shared.unload()
            done += 1; stage(done)(0)
            await AuditLog.shared.record("voice.transform", ["engine": voice.engine.rawValue, "lang": transcript.language])
        }

        var current = video

        // 2. Visage (le filigrane n'est incrusté qu'à la dernière étape vidéo)
        if let face = o.referenceFace {
            let engine = FaceSwapFactory.make()
            let markFace = watermark && !hasBackground
            do {
                current = try await engine.swapVideo(input: current, sourceFace: face, watermark: markFace, progress: stage(done))
            } catch {
                // Un modèle IA importé qui échoue ne bloque pas : on retombe sur le moteur géométrique.
                guard !(engine is GeometricFaceSwap) else { throw error }
                current = try await GeometricFaceSwap().swapVideo(input: current, sourceFace: face, watermark: markFace, progress: stage(done))
            }
            done += 1
        }

        // 3. Décor
        if hasBackground {
            var background = o.backgroundImage
            if background == nil, let prompt = o.backgroundPrompt {
                let generated = try await images.generate(prompt: "background scenery, no people, " + prompt,
                                                          style: .realiste, seed: nil)
                background = CIImage(cgImage: generated)
            }
            if let background {
                current = try await MattingEngine().composite(video: current, background: .image(background),
                                                              watermark: watermark, progress: stage(done))
            }
            done += 1
        }

        // 4. Nouvelle piste audio
        if let newAudio { current = try await editor.replaceAudio(video: current, audio: newAudio) }
        progress(1)
        return current
    }
}
