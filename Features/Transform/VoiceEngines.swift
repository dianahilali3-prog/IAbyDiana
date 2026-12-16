import Foundation
import AVFoundation
import WhisperKit
import TTSKit

struct Transcript: Sendable {
    var text: String
    var language: String    // code ISO : "fr", "ar", "en"…
}

// MARK: - Transcription : WhisperKit (Argmax, MIT), CoreML on-device

/// Le modèle Whisper est choisi automatiquement par WhisperKit selon l'appareil
/// (`model: nil` → modèle recommandé pour l'iPhone), puis téléchargé une fois depuis Hugging Face.
actor WhisperTranscriber {
    static let shared = WhisperTranscriber()
    private var pipe: WhisperKit?

    func transcribe(audio: URL) async throws -> Transcript {
        if pipe == nil { pipe = try await WhisperKit(WhisperKitConfig(model: nil, verbose: false)) }
        guard let pipe else { throw DianaError.modelNotInstalled("Whisper") }
        let options = DecodingOptions(task: .transcribe, language: nil, detectLanguage: true)
        let results = try await pipe.transcribe(audioPath: audio.path, decodeOptions: options)
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw DianaError.unsupported("Aucune parole détectée dans la vidéo.") }
        return Transcript(text: text, language: results.first?.language ?? "fr")
    }

    func unload() { pipe = nil }

    /// Télécharge le modèle (premier lancement), puis libère la mémoire.
    func prepare() async throws {
        if pipe == nil { _ = try await WhisperKit(WhisperKitConfig(model: nil, verbose: false)) }
    }
}

// MARK: - Synthèse vocale

struct VoiceOption: Identifiable, Hashable, Sendable {
    enum Engine: String, Sendable { case qwen, system, clone }
    let id: String
    let label: String
    let language: String      // code ISO 2 lettres
    let engine: Engine
}

enum VoiceCatalog {
    /// Langues de Qwen3-TTS (TTSKit) → code ISO.
    static let qwenLanguages: [String: Qwen3Language] = [
        "fr": .french, "en": .english, "es": .spanish, "de": .german, "it": .italian, "pt": .portuguese,
    ]

    /// Voix proposées pour une langue : Qwen3-TTS (neuronale) si la langue est prise en charge,
    /// sinon voix système iOS (dont l'arabe).
    static func voices(for language: String) -> [VoiceOption] {
        var list: [VoiceOption] = []
        if qwenLanguages[language] != nil {
            list += Qwen3Speaker.allCases.map {
                VoiceOption(id: $0.rawValue, label: "IA · \($0.rawValue.capitalized)", language: language, engine: .qwen)
            }
        }
        list += AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
            .map { VoiceOption(id: $0.identifier, label: "iOS · \($0.name)", language: language, engine: .system) }
        return list
    }

    static func synthesize(text: String, voice: VoiceOption) async throws -> URL {
        switch voice.engine {
        case .qwen: try await QwenTTS.shared.synthesize(text: text, voice: voice)
        case .system: try await SystemTTS.synthesize(text: text, voice: voice)
        case .clone: throw DianaError.unsupported("Le clonage vocal passe par le serveur local.")
        }
    }
}

/// Qwen3-TTS 0.6B via TTSKit (CoreML, ~1 Go téléchargé au premier usage). Pas d'arabe, pas de clonage sur iPhone.
actor QwenTTS {
    static let shared = QwenTTS()
    private var tts: TTSKit?

    func synthesize(text: String, voice: VoiceOption) async throws -> URL {
        if tts == nil { tts = try await TTSKit(TTSKitConfig(model: .qwen3TTS_0_6b)) }
        guard let tts else { throw DianaError.modelNotInstalled("Qwen3-TTS") }
        let language = VoiceCatalog.qwenLanguages[voice.language] ?? .french
        let result = try await tts.generate(text: text, voice: voice.id, language: language.rawValue)
        return try writeWAV(samples: result.audio, sampleRate: result.sampleRate)
    }

    func unload() { tts = nil }

    /// Télécharge le modèle (premier lancement), puis libère la mémoire.
    func prepare() async throws {
        if tts == nil { _ = try await TTSKit(TTSKitConfig(model: .qwen3TTS_0_6b)) }
    }
}

/// Voix système iOS : hors ligne, immédiate, couvre l'arabe. Qualité inférieure aux voix neuronales.
enum SystemTTS {
    static func synthesize(text: String, voice: VoiceOption) async throws -> URL {
        let out = WorkDir.temp("caf")
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id) ?? AVSpeechSynthesisVoice(language: voice.language)
        let synth = AVSpeechSynthesizer()
        let state = SynthState()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            synth.write(utterance) { buffer in
                guard !state.done, let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {                       // tampon vide = fin de synthèse
                    state.done = true; cont.resume(); return
                }
                do {
                    if state.file == nil { state.file = try AVAudioFile(forWriting: out, settings: pcm.format.settings) }
                    try state.file?.write(from: pcm)
                } catch {
                    state.done = true; cont.resume(throwing: error)
                }
            }
        }
        withExtendedLifetime(synth) {}
        guard state.file != nil else { throw DianaError.unsupported("La voix système n'a produit aucun son.") }
        return out
    }

    /// Les tampons arrivent l'un après l'autre sur la même file : accès séquentiel.
    private final class SynthState: @unchecked Sendable {
        var file: AVAudioFile?
        var done = false
    }
}

/// Clonage vocal (Chatterbox Multilingual, MIT) exécuté sur le serveur local.
/// Aucun portage iOS de Chatterbox n'existe à ce jour : le serveur est indispensable pour cette option.
struct ServerVoiceClone: Sendable {
    let client: LocalServerClient
    let referenceAudio: URL

    func synthesize(text: String, language: String) async throws -> URL {
        try await client.postMultipart("tts/clone", fields: ["text": text, "language": language],
                                       files: ["reference": referenceAudio], resultExt: "wav")
    }
}

/// Écrit des échantillons PCM mono float en WAV.
func writeWAV(samples: [Float], sampleRate: Int) throws -> URL {
    let url = WorkDir.temp("wav")
    guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
          let channel = buffer.floatChannelData?[0]
    else { throw DianaError.writerFailed("audio") }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    try file.write(from: buffer)
    return url
}
