import Foundation
import CoreML
import CoreImage
import FoundationModels
import Hub
import Tokenizers

// MARK: - Vraie vidéo générative sur l'iPhone : On-device Sora (Open-Sora 1.2 converti en CoreML)
//
// Chaque clip : 51 images en 256×256 (~2 s à 24 i/s), agrandies ×3 pour l'affichage.
// Les vidéos plus longues enchaînent plusieurs clips (une ligne de prompt = un clip, sinon un clip par ~2 s).
// Lent : plusieurs minutes par clip (le modèle fait ~11 Go et est chargé morceau par morceau).

enum SoraModels {
    static var directory: URL { ModelStore.url(for: "sora") }

    static var isInstalled: Bool {
        let fm = FileManager.default
        return ["stdit3_part1", "stdit3_part2", "stdit3_ST_27", "t5block-layer23", "t5embed-tokens",
                "t5final-layer-norm", "vae_temporal_part1", "vae_spatial_part4"].allSatisfy {
            fm.fileExists(atPath: directory.appending(path: "\($0).mlmodelc").path)
        } && fm.fileExists(atPath: directory.appending(path: "tokenizer.json").path)
    }
}

/// Télécharge les modèles publiés par GitHub Actions (release « sora-v1 ») et reconstruit les dossiers
/// .mlmodelc grâce à sora-manifest.json. Reprend là où il s'est arrêté (fichier par fichier).
enum SoraDownloader {
    static let base = URL(string: "https://github.com/dianahilali3-prog/IAbyDiana/releases/download/sora-v1/")!

    private struct Entry: Decodable { let asset: String; let path: String; let size: Int64 }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.int64Value
    }

    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        guard !SoraModels.isInstalled else { return }
        let (data, response) = try await URLSession.shared.data(from: base.appending(path: "sora-manifest.json"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DianaError.serverError((response as? HTTPURLResponse)?.statusCode ?? 0, "modèles vidéo pas encore publiés")
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        let total = max(1, entries.reduce(Int64(0)) { $0 + $1.size })

        let staging = ModelStore.url(for: "sora-download")
        let free = (try? staging.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let already = entries.reduce(Int64(0)) { $0 + (fileSize(staging.appending(path: $1.path)) ?? 0) }
        if free > 0 && free < total - already + 1_000_000_000 {
            throw DianaError.unsupported("Espace insuffisant : il faut \((total - already) / 1_000_000_000 + 1) Go libres sur l'iPhone pour les modèles vidéo.")
        }

        var done: Int64 = 0
        for entry in entries {
            let dest = staging.appending(path: entry.path)
            if fileSize(dest) != entry.size {
                try? fm.removeItem(at: dest)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (tmp, resp) = try await URLSession.shared.download(from: base.appending(path: entry.asset))
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    try? fm.removeItem(at: tmp)
                    throw DianaError.serverError((resp as? HTTPURLResponse)?.statusCode ?? 0, "téléchargement de \(entry.asset)")
                }
                try fm.moveItem(at: tmp, to: dest)
            }
            done += entry.size
            progress(Double(done) / Double(total))
        }
        try? fm.removeItem(at: SoraModels.directory)
        try fm.moveItem(at: staging, to: SoraModels.directory)
    }
}

/// Génère un clip (tableau d'images) à partir d'un texte. Une seule génération à la fois.
actor SoraGenerator {
    static let shared = SoraGenerator()

    func clip(prompt: String, seed: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> [CGImage] {
        guard SoraModels.isInstalled else { throw DianaError.modelNotInstalled("modèles vidéo (téléchargement en cours ou à relancer)") }
        let dir = SoraModels.directory

        // 1. Texte → T5 (24 blocs chargés un par un)
        let tokenizer = try PreTrainedTokenizer(tokenizerConfig: Config(t5FileURL: dir.appending(path: "tokenizer_config.json")),
                                                tokenizerData: Config(t5FileURL: dir.appending(path: "tokenizer.json")))
        let gpu = MLModelConfiguration()
        gpu.computeUnits = .cpuAndGPU
        let t5 = TextEncoding(
            tokenizer: tokenizer,
            DivT5s: (0...23).map { ManagedMLModel(modelURL: dir.appending(path: "t5block-layer\($0).mlmodelc"), config: gpu) },
            embed: ManagedMLModel(modelURL: dir.appending(path: "t5embed-tokens.mlmodelc"), config: gpu),
            finalNorm: ManagedMLModel(modelURL: dir.appending(path: "t5final-layer-norm.mlmodelc"), config: gpu))
        let ids = try t5.tokenize(prompt)
        let encoding = try t5.encode(ids: ids)
        progress(0.08)

        // 2. Diffusion (STDiT, 28 blocs), réglages d'On-device Sora : 30 pas, saut linéaire (LPL) à partir du 15e.
        let stdit = STDiT(
            part1: ManagedMLModel(modelURL: dir.appending(path: "stdit3_part1.mlmodelc"), config: gpu),
            spatialAndTemporals: (0...27).map { ManagedMLModel(modelURL: dir.appending(path: "stdit3_ST_\($0).mlmodelc"), config: gpu) },
            STDiTTDTMBLocks: [],
            part2: ManagedMLModel(modelURL: dir.appending(path: "stdit3_part2.mlmodelc"), config: gpu))
        let latentSize = (20, 32, 32)
        let side = 256.0
        let z = await MLTensor(randomNormal: [1, 4, latentSize.0, latentSize.1, latentSize.2], seed: UInt64(seed), scalarType: Float32.self)
            .shapedArray(of: Float32.self)
        let mask = await MLTensor(ones: [latentSize.0], scalarType: Float32.self).shapedArray(of: Float32.self)
        let padH = latentSize.1 % 2 == 0 ? 0 : 2 - latentSize.1 % 2
        let padW = latentSize.2 % 2 == 0 ? 0 : 2 - latentSize.2 % 2
        let attnSize = latentSize.0 * (latentSize.1 + padH) * (latentSize.2 + padW) / 4
        let args: [String: MLShapedArray<Float32>] = [
            "y": encoding.encoderHiddenStates, "mask": encoding.masks,
            "fps": MLShapedArray(arrayLiteral: 24), "width": MLShapedArray(arrayLiteral: Float32(side)),
            "height": MLShapedArray(arrayLiteral: Float32(side)),
            "padH": MLShapedArray(arrayLiteral: Float32(padH)), "padW": MLShapedArray(arrayLiteral: Float32(padW)),
        ]
        let input = RFLOWInput(model: stdit, modelArgs: args, z: z, mask: mask, additionalArgs: [:], resolution: side * side)
        let rflow = RFLOW(numSamplingsteps: 30, cfgScale: 7.0, seed: UInt64(seed), idsCount: ids.count + 1, attnSize: attnSize,
                          mergeStep: 0, numLpltarget: 15, isLPL: true, isTDTM: false, isCI: true, isDL: false)
        let latents = try await rflow.sample(rflowInput: input, yNull: encoding.yNull) { step, total in
            progress(0.08 + 0.72 * Double(step + 1) / Double(max(total, 1)))
        }.shapedArray(of: Float32.self)

        // 3. Décodage VAE → images
        let video = try await SoraVAEDecoder(directory: dir).decode(latentVars: latents) { progress(0.8 + 0.18 * $0) }
        return Self.images(from: video, upscale: 3)
    }

    /// MLMultiArray [1, 3, F, H, W] dans [-1, 1] → images RGB, agrandies (Lanczos).
    static func images(from array: MLMultiArray, upscale: CGFloat) -> [CGImage] {
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        guard shape.count == 5, shape[1] == 3 else { return [] }
        let (frames, h, w) = (shape[2], shape[3], shape[4])
        let src = array.dataPointer.assumingMemoryBound(to: Float32.self)
        var result: [CGImage] = []
        for f in 0..<frames {
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    for c in 0..<3 {
                        let v = src[c * strides[1] + f * strides[2] + y * strides[3] + x * strides[4]]
                        bytes[(y * w + x) * 4 + c] = UInt8(max(0, min(255, (v + 1) * 127.5)))
                    }
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { continue }
            let big = CIImage(cgImage: cg).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: upscale])
            result.append(sharedCIContext.createCGImage(big, from: CGRect(x: 0, y: 0, width: CGFloat(w) * upscale, height: CGFloat(h) * upscale)) ?? cg)
        }
        return result
    }
}

/// Moteur de l'onglet Vidéo : enchaîne les clips et assemble la vidéo finale.
struct SoraVideoEngine: Sendable {
    let editor: VideoEditor

    func generate(_ req: VideoRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let lines = req.prompt.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw DianaError.unsupported("Écris une description de la vidéo (le mode génératif part du texte).") }
        let clipCount = lines.count > 1 ? lines.count : max(1, Int((req.seconds / 2.1).rounded()))
        var clips: [URL] = []
        for i in 0..<clipCount {
            try Task.checkCancellation()
            let scene = lines[min(i, lines.count - 1)]
            let prompt = await Self.englishPrompt(req.style.promptPrefix + scene) + " aesthetic score: 6.5."
            let frames = try await SoraGenerator.shared.clip(prompt: prompt, seed: 42 + i * 7919) { p in
                progress((Double(i) + p) / Double(clipCount))
            }
            let url = WorkDir.newFile("mp4", prefix: "clip")
            try await FrameSequenceWriter.write(frames: frames, fps: 24, to: url)
            clips.append(url)
        }
        progress(1)
        return clips.count == 1 ? clips[0] : try await editor.concatenate(clips)
    }

    /// Le modèle comprend surtout l'anglais : traduction par Apple Intelligence si disponible.
    static func englishPrompt(_ text: String) async -> String {
        guard case .available = SystemLanguageModel.default.availability else { return text }
        let session = LanguageModelSession(instructions: "Translate the user's video description into one short English prompt for a text-to-video model. Keep every visual detail. Reply with the prompt only.")
        guard let reply = try? await session.respond(to: text).content, !reply.isEmpty else { return text }
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
