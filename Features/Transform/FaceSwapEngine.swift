import Foundation
import CoreML
import CoreImage
import CoreImage.CIFilterBuiltins

protocol FaceSwapping: Sendable {
    var name: String { get }
    func swapVideo(input: URL, sourceFace: CGImage, watermark: Bool,
                   progress: (@Sendable (Double) -> Void)?) async throws -> URL
}

enum FaceSwapFactory {
    /// Modèle IA si l'utilisatrice en a importé un (Réglages › Modèles), sinon moteur géométrique.
    static func make() -> FaceSwapping {
        (try? InswapperFaceSwap.loadInstalled()) ?? GeometricFaceSwap()
    }
}

// MARK: - Moteur géométrique (sans modèle, toujours disponible)

/// Face swap « classique » : le visage de référence est aligné sur le visage de la vidéo (5 points),
/// sa couleur est ajustée à l'éclairage de la scène, puis il est fondu dans un masque adouci.
/// La bouche d'origine est conservée, pour que les lèvres restent synchronisées avec la voix.
///
/// Limites (assumées, c'est le mode « dégradé ») : fonctionne bien de face ; de profil ou tête très
/// inclinée, le résultat se déforme. Les yeux du visage de référence ne clignent pas.
struct GeometricFaceSwap: FaceSwapping {
    let name = "Géométrique (sans modèle)"

    func swapVideo(input: URL, sourceFace: CGImage, watermark: Bool,
                   progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        let source = CIImage(cgImage: sourceFace)
        guard let src = try FaceGeometry.largest(in: source) else { throw DianaError.noFaceFound }
        let output = WorkDir.newFile("mp4", prefix: "faceswap")
        let smoother = PointSmoother()

        try await VideoFrameProcessor.process(input: input, output: output, progress: progress) { frame, _ in
            var out = frame
            if let target = try FaceGeometry.largest(in: frame) {
                let five = smoother.smooth(target.five)
                out = blend(source: source, src: src, into: frame, target: target, targetFive: five)
            } else {
                smoother.reset()
            }
            return watermark ? Provenance.applyWatermark(out) : out
        }
        await AuditLog.shared.record("faceswap.video", ["engine": name, "file": output.lastPathComponent])
        return output
    }

    private func blend(source: CIImage, src: FaceGeometry.Landmarks, into frame: CIImage,
                       target: FaceGeometry.Landmarks, targetFive: [CGPoint]) -> CIImage {
        let t = FaceGeometry.similarity(from: src.five, to: targetFive)
        var warped = source.transformed(by: t)

        // Ajustement de couleur : gain par canal pour égaliser la teinte moyenne des deux visages.
        let srcBox = src.box.applying(t)
        if let a = FaceGeometry.averageColor(of: warped, in: srcBox.insetBy(dx: srcBox.width * 0.2, dy: srcBox.height * 0.2)),
           let b = FaceGeometry.averageColor(of: frame, in: target.box.insetBy(dx: target.box.width * 0.2, dy: target.box.height * 0.2)) {
            func gain(_ x: CGFloat, _ y: CGFloat) -> CGFloat { min(1.6, max(0.6, (y + 0.01) / (x + 0.01))) }
            let m = CIFilter.colorMatrix()
            m.inputImage = warped
            m.rVector = CIVector(x: gain(a.r, b.r), y: 0, z: 0, w: 0)
            m.gVector = CIVector(x: 0, y: gain(a.g, b.g), z: 0, w: 0)
            m.bVector = CIVector(x: 0, y: 0, z: gain(a.b, b.b), w: 0)
            warped = m.outputImage ?? warped
        }

        // Masque : enveloppe du visage cible, adoucie ; on retire la bouche d'origine.
        let size = frame.extent.size
        let feather = Double(target.box.width) * 0.06
        var mask = FaceGeometry.polygonMask(target.hull, canvas: size).applyingGaussianBlur(sigma: feather)
        let mouth = FaceGeometry.polygonMask(target.lips, canvas: size).applyingGaussianBlur(sigma: feather * 0.5)
        let sub = CIFilter.subtractBlendMode(); sub.inputImage = mouth; sub.backgroundImage = mask
        mask = (sub.outputImage ?? mask).cropped(to: frame.extent)

        let blend = CIFilter.blendWithMask()
        blend.inputImage = warped.cropped(to: frame.extent)
        blend.backgroundImage = frame
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: frame.extent) ?? frame
    }
}

/// Lissage temporel des points du visage (réduit les tremblements d'une frame à l'autre).
final class PointSmoother: @unchecked Sendable {
    private var previous: [CGPoint]?
    private let alpha: CGFloat = 0.6
    func smooth(_ pts: [CGPoint]) -> [CGPoint] {
        guard let prev = previous, prev.count == pts.count else { previous = pts; return pts }
        let out = zip(prev, pts).map { CGPoint(x: $0.x + alpha * ($1.x - $0.x), y: $0.y + alpha * ($1.y - $0.y)) }
        previous = out
        return out
    }
    func reset() { previous = nil }
}

// MARK: - Moteur IA (optionnel) : famille « inswapper » convertie en CoreML

/// Configuration produite par tools/convert_faceswap.py (Models/faceswap/config.json).
struct FaceSwapConfig: Codable {
    var swapper = "swapper.mlpackage"
    var encoder = "source_encoder.mlpackage"
    var size = 128
    var targetInput = "target"
    var sourceInput = "source"
    var output = "output"
    var encoderInput = "image"
    var encoderOutput = "latent"
}

/// Face swap par réseau de neurones (inswapper_128 + ArcFace convertis en CoreML par tools/convert_faceswap.py).
/// Conversion vérifiée contre le modèle ONNX d'origine ; exécution CoreML sur iPhone pas encore testée.
/// En cas d'erreur de chargement, l'app bascule automatiquement sur le moteur géométrique.
final class InswapperFaceSwap: FaceSwapping, @unchecked Sendable {
    let name = "IA (inswapper 128)"
    private let config: FaceSwapConfig
    private let swapper: MLModel
    private let encoder: MLModel

    static func loadInstalled() throws -> InswapperFaceSwap {
        let dir = ModelStore.url(for: "faceswap")
        guard let data = try? Data(contentsOf: dir.appending(path: "config.json")),
              let cfg = try? JSONDecoder().decode(FaceSwapConfig.self, from: data)
        else { throw DianaError.modelNotInstalled("faceswap") }
        return try InswapperFaceSwap(config: cfg)
    }

    init(config: FaceSwapConfig) throws {
        self.config = config
        self.swapper = try ModelStore.loadCoreML("faceswap/" + config.swapper)
        self.encoder = try ModelStore.loadCoreML("faceswap/" + config.encoder, units: .cpuAndNeuralEngine)
    }

    func swapVideo(input: URL, sourceFace: CGImage, watermark: Bool,
                   progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        let latent = try identity(of: CIImage(cgImage: sourceFace))
        let output = WorkDir.newFile("mp4", prefix: "faceswap")
        try await VideoFrameProcessor.process(input: input, output: output, progress: progress) { [self] frame, _ in
            var out = frame
            // Visage principal uniquement (comme le moteur géométrique).
            if let face = try FaceGeometry.largest(in: frame) {
                out = try swap(face: face, in: out, original: frame, latent: latent)
            }
            return watermark ? Provenance.applyWatermark(out) : out
        }
        await AuditLog.shared.record("faceswap.video", ["engine": name, "file": output.lastPathComponent])
        return output
    }

    private func identity(of image: CIImage) throws -> MLMultiArray {
        guard let face = try FaceGeometry.largest(in: image) else { throw DianaError.noFaceFound }
        let aligned = image.transformed(by: FaceGeometry.similarity(from: face.five, to: FaceGeometry.arcfaceTemplate(size: 112)))
            .cropped(to: CGRect(x: 0, y: 0, width: 112, height: 112))
        let input = try multiArray(from: aligned, size: 112, mean: 127.5, scale: 1 / 127.5)
        let out = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [config.encoderInput: input]))
        guard let latent = out.featureValue(for: config.encoderOutput)?.multiArrayValue else { throw DianaError.noFaceFound }
        return latent
    }

    private func swap(face: FaceGeometry.Landmarks, in canvas: CIImage, original: CIImage, latent: MLMultiArray) throws -> CIImage {
        let S = config.size
        let toCrop = FaceGeometry.similarity(from: face.five, to: FaceGeometry.arcfaceTemplate(size: S))
        let crop = original.transformed(by: toCrop).cropped(to: CGRect(x: 0, y: 0, width: S, height: S))
        let target = try multiArray(from: crop, size: S, mean: 0, scale: 1 / 255)
        let out = try swapper.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            config.targetInput: target, config.sourceInput: latent
        ]))
        guard let arr = out.featureValue(for: config.output)?.multiArrayValue,
              let swapped = image(from: arr, size: S) else { return canvas }
        let back = toCrop.inverted()
        let inset = CGFloat(S) * 0.1
        var mask = CIImage(color: .white).cropped(to: CGRect(x: inset, y: inset, width: CGFloat(S) - 2 * inset, height: CGFloat(S) - 2 * inset))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: S, height: S)))
            .applyingGaussianBlur(sigma: Double(S) * 0.06)
            .cropped(to: CGRect(x: 0, y: 0, width: S, height: S))
            .transformed(by: back)
        let mouth = FaceGeometry.polygonMask(face.lips, canvas: original.extent.size).applyingGaussianBlur(sigma: 4)
        let sub = CIFilter.subtractBlendMode(); sub.inputImage = mouth; sub.backgroundImage = mask
        mask = (sub.outputImage ?? mask).cropped(to: original.extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = swapped.transformed(by: back); blend.backgroundImage = canvas; blend.maskImage = mask
        return blend.outputImage?.cropped(to: original.extent) ?? canvas
    }

    /// CIImage S×S → MLMultiArray [1,3,S,S] RGB, (p - mean) * scale.
    private func multiArray(from image: CIImage, size: Int, mean: Float, scale: Float) throws -> MLMultiArray {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &pb)
        guard let pb else { throw DianaError.writerFailed("pixel buffer") }
        sharedCIContext.render(image, to: pb, bounds: CGRect(x: 0, y: 0, width: size, height: size), colorSpace: CGColorSpaceCreateDeviceRGB())
        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: size), NSNumber(value: size)], dataType: .float32)
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(pb) else { throw DianaError.writerFailed("pixel buffer") }
        let base = raw.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(pb)
        let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
        let plane = size * size
        for y in 0..<size {
            for x in 0..<size {
                let p = base + y * row + x * 4
                let i = y * size + x
                ptr[i] = (Float(p[2]) - mean) * scale
                ptr[plane + i] = (Float(p[1]) - mean) * scale
                ptr[2 * plane + i] = (Float(p[0]) - mean) * scale
            }
        }
        return arr
    }

    /// MLMultiArray [1,3,S,S] (0…1, RGB) → CIImage.
    private func image(from arr: MLMultiArray, size: Int) -> CIImage? {
        let plane = size * size
        guard arr.count >= 3 * plane else { return nil }
        var bytes = [UInt8](repeating: 255, count: plane * 4)
        let f32 = arr.dataType == .float32 ? arr.dataPointer.assumingMemoryBound(to: Float.self) : nil
        let f16 = arr.dataType == .float16 ? arr.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        func v(_ i: Int) -> UInt8 {
            let x = f32?[i] ?? f16.map { Float($0[i]) } ?? arr[i].floatValue
            return UInt8(max(0, min(255, x * 255)))
        }
        for i in 0..<plane {
            bytes[i * 4] = v(i); bytes[i * 4 + 1] = v(plane + i); bytes[i * 4 + 2] = v(2 * plane + i)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return CIImage(cgImage: cg)
    }
}
