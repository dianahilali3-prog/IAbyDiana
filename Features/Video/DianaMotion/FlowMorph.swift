import Foundation
import CoreImage
import Vision

/// Transition par morphing : le flux optique (Vision) entre la dernière image d'une scène et la première
/// de la suivante sert à déformer progressivement l'une vers l'autre, au lieu d'un simple fondu.
/// Calcul en basse résolution (384 px) sur le processeur, puis agrandi. Si Vision échoue, fondu classique.
final class FlowMorph: @unchecked Sendable {
    private let side: Int
    private let a: [UInt8], b: [UInt8]
    private let fx: [Float], fy: [Float]   // déplacement (en pixels) de A vers B
    let outputSize: CGSize

    /// nil si le flux optique n'est pas disponible (le moteur fera un fondu).
    init?(from first: CIImage, to second: CIImage, outputSize: CGSize, side: Int = 384) {
        self.side = side
        self.outputSize = outputSize
        let scale = CGAffineTransform(scaleX: CGFloat(side) / outputSize.width, y: CGFloat(side) / outputSize.height)
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let ca = sharedCIContext.createCGImage(first.transformed(by: scale), from: rect),
              let cb = sharedCIContext.createCGImage(second.transformed(by: scale), from: rect) else { return nil }
        a = Self.rgba(first.transformed(by: scale), side: side)
        b = Self.rgba(second.transformed(by: scale), side: side)

        let request = VNGenerateOpticalFlowRequest(targetedCGImage: cb, options: [:])
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        do {
            try VNImageRequestHandler(cgImage: ca, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let flow = request.results?.first?.pixelBuffer else { return nil }
        let fw = CVPixelBufferGetWidth(flow), fh = CVPixelBufferGetHeight(flow)
        CVPixelBufferLockBaseAddress(flow, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(flow, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(flow), fw > 0, fh > 0 else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(flow)
        var fx = [Float](repeating: 0, count: side * side), fy = [Float](repeating: 0, count: side * side)
        let sx = Float(side) / Float(fw), sy = Float(side) / Float(fh)
        for y in 0..<side {
            let srcY = min(fh - 1, y * fh / side)
            let row = base.advanced(by: srcY * rowBytes).assumingMemoryBound(to: Float.self)
            for x in 0..<side {
                let srcX = min(fw - 1, x * fw / side)
                fx[y * side + x] = row[2 * srcX] * sx
                fy[y * side + x] = row[2 * srcX + 1] * sy
            }
        }
        self.fx = fx; self.fy = fy
    }

    /// Image intermédiaire, alpha ∈ [0, 1] (0 = première scène, 1 = seconde).
    func frame(alpha: Double) -> CIImage? {
        let n = side, al = Float(alpha)
        var out = [UInt8](repeating: 255, count: n * n * 4)
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                for y in 0..<n {
                    for x in 0..<n {
                        let i = y * n + x
                        // A avance de alpha·flux, B recule de (1-alpha)·flux ; puis mélange pondéré.
                        let ax = Float(x) - al * fx[i], ay = Float(y) - al * fy[i]
                        let bx = Float(x) + (1 - al) * fx[i], by = Float(y) + (1 - al) * fy[i]
                        for c in 0..<3 {
                            let va = Self.sample(pa, n, ax, ay, c), vb = Self.sample(pb, n, bx, by, c)
                            out[i * 4 + c] = UInt8(max(0, min(255, (1 - al) * va + al * vb)))
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let up = CIImage(cgImage: cg).applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: outputSize.width / CGFloat(n), kCIInputAspectRatioKey: (outputSize.height / outputSize.width)])
        return up.cropped(to: CGRect(origin: .zero, size: outputSize))
    }

    /// Lecture bilinéaire d'un canal (coordonnées en pixels, ligne 0 en haut).
    private static func sample(_ p: UnsafeBufferPointer<UInt8>, _ n: Int, _ x: Float, _ y: Float, _ c: Int) -> Float {
        let cx = min(Float(n - 1), max(0, x)), cy = min(Float(n - 1), max(0, y))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(n - 1, x0 + 1), y1 = min(n - 1, y0 + 1)
        let tx = cx - Float(x0), ty = cy - Float(y0)
        let v00 = Float(p[(y0 * n + x0) * 4 + c]), v10 = Float(p[(y0 * n + x1) * 4 + c])
        let v01 = Float(p[(y1 * n + x0) * 4 + c]), v11 = Float(p[(y1 * n + x1) * 4 + c])
        return (v00 * (1 - tx) + v10 * tx) * (1 - ty) + (v01 * (1 - tx) + v11 * tx) * ty
    }

    private static func rgba(_ image: CIImage, side: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: side * side * 4)
        sharedCIContext.render(image, toBitmap: &data, rowBytes: side * 4,
                               bounds: CGRect(x: 0, y: 0, width: side, height: side),
                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return data
    }
}
